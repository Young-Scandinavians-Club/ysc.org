defmodule Ysc.Accounts.LoginCodes do
  @moduledoc """
  One-time emailed codes for signing in without a password.

  Kept apart from `Ysc.Accounts.VerificationCodes` (which proves an address during
  setup or an email change) because a login code is a credential:

  - Each sign-in attempt has its own code, looked up by a random `attempt_id` held
    by the browser that asked for it. Someone else asking for a code for the same
    member can neither replace nor use up that member's code.
  - A code is cancelled after `max_failed_attempts/0` wrong guesses, and
    `Ysc.LoginCodeRateLimit` caps the codes sent to an account.
  - A code works only while the account still has the address it was sent to, so
    changing the email cancels codes sitting in the old inbox.
  - Unknown emails get a row too, with a code nobody is sent and that never signs
    anyone in. Every step then answers the same way whether or not the account
    exists.
  """

  import Ecto.Query

  alias Ysc.Accounts
  alias Ysc.Accounts.User
  alias Ysc.Accounts.VerificationCodes
  alias Ysc.Ci.QueryExplain.Fixtures
  alias Ysc.LoginCodeRateLimit
  alias Ysc.Repo
  alias Ysc.VerificationCode

  @ttl_seconds 600
  @max_failed_attempts 5
  @no_user "none"

  @doc "How many wrong guesses cancel a code."
  def max_failed_attempts, do: @max_failed_attempts

  @doc "Generates the random id that ties a code to one sign-in attempt."
  def generate_attempt_id do
    Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
  end

  @doc """
  Emails a sign-in code for `email`, if it belongs to an account.

  Calling it again for the same attempt re-sends the current code with a fresh
  expiry and keeps its wrong-guess count. If that code was cancelled or expired, a
  new one is sent.

  Always returns `:ok`, so callers cannot reveal whether the account exists.
  """
  def request(email, attempt_id)
      when is_binary(email) and is_binary(attempt_id) do
    user = deliverable_user(email)
    code = store_code(user, attempt_id)

    if user, do: deliver(user, code)

    :ok
  end

  @doc """
  Checks a code typed for `attempt_id`, using it up when it is right.

  Returns:
  - `{:ok, user}`
  - `{:error, :invalid_code}` when the guess is wrong and more are allowed
  - `{:error, :too_many_attempts}` when this wrong guess cancelled the code
  - `{:error, :expired}` when there is no usable code for the attempt
  """
  def verify(attempt_id, provided_code) when is_binary(attempt_id) do
    provided_code = VerificationCodes.normalize_otp_input(provided_code)

    # The row lock makes concurrent guesses queue up, so parallel requests cannot
    # get more tries than the limit or use one code twice.
    {:ok, result} =
      Repo.transaction(fn ->
        attempt_id
        |> code_query()
        |> lock("FOR UPDATE")
        |> Repo.one()
        |> check_code(provided_code)
      end)

    result
  end

  @doc false
  def ci_query_explain_query, do: code_query(Fixtures.uuid())

  # Over the hourly cap counts as "no account": storing a real code that was never
  # emailed would hand out extra guesses.
  defp deliverable_user(email) do
    with %User{} = user <- Accounts.get_user_by_email(email),
         :ok <- LoginCodeRateLimit.check(user.id) do
      user
    else
      _ -> nil
    end
  end

  defp store_code(user, attempt_id) do
    {user_id, sent_to} =
      if user, do: {user.id, user.email}, else: {@no_user, nil}

    now = DateTime.utc_now(:second)
    expires_at = DateTime.add(now, @ttl_seconds, :second)

    {:ok, code} =
      Repo.transaction(fn ->
        # A row lock cannot hold back a second request while the attempt has no
        # row yet, so requests for one attempt queue on this lock instead.
        Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [
          code_type(attempt_id)
        ])

        existing =
          attempt_id |> code_query() |> lock("FOR UPDATE") |> Repo.one()

        if reusable?(existing, user_id, sent_to, now) do
          existing
          |> Ecto.Changeset.change(expires_at: expires_at)
          |> Repo.update!()
          |> Map.fetch!(:code)
        else
          if existing, do: Repo.delete!(existing)
          insert_code(user_id, sent_to, attempt_id, expires_at)
        end
      end)

    code
  end

  defp insert_code(user_id, sent_to, attempt_id, expires_at) do
    code = VerificationCodes.generate_code()

    %VerificationCode{user_id: user_id, sent_to: sent_to}
    |> VerificationCode.changeset(%{
      code_type: code_type(attempt_id),
      code: code,
      expires_at: expires_at
    })
    |> Repo.insert!()

    code
  end

  defp reusable?(
         %VerificationCode{user_id: user_id, sent_to: sent_to} = record,
         user_id,
         sent_to,
         now
       ),
       do:
         DateTime.after?(record.expires_at, now) and
           record.failed_attempts < @max_failed_attempts

  defp reusable?(_record, _user_id, _sent_to, _now), do: false

  defp check_code(nil, _provided_code), do: {:error, :expired}

  defp check_code(%VerificationCode{} = record, provided_code) do
    cond do
      not DateTime.after?(record.expires_at, DateTime.utc_now()) ->
        {:error, :expired}

      record.failed_attempts >= @max_failed_attempts ->
        {:error, :expired}

      user = matching_user(record, provided_code) ->
        Repo.delete!(record)
        {:ok, user}

      true ->
        count_failed_attempt(record)
    end
  end

  defp matching_user(%VerificationCode{user_id: @no_user}, _code), do: nil

  defp matching_user(%VerificationCode{} = record, provided_code) do
    with true <- code_matches?(record.code, provided_code),
         %User{} = user <- Accounts.get_user(record.user_id),
         true <- user.email == record.sent_to do
      user
    else
      _ -> nil
    end
  end

  defp code_matches?(stored, provided) do
    Plug.Crypto.secure_compare(stored, provided) or
      (Ysc.Env.non_prod?() and provided == "000000")
  end

  # The row stays (until the cleanup job removes it) so the count survives.
  defp count_failed_attempt(record) do
    failed_attempts = record.failed_attempts + 1

    record
    |> Ecto.Changeset.change(failed_attempts: failed_attempts)
    |> Repo.update!()

    if failed_attempts >= @max_failed_attempts,
      do: {:error, :too_many_attempts},
      else: {:error, :invalid_code}
  end

  defp code_query(attempt_id) do
    from c in VerificationCode, where: c.code_type == ^code_type(attempt_id)
  end

  defp code_type(attempt_id), do: "login:#{attempt_id}"

  defp deliver(user, code) do
    YscWeb.Emails.Notifier.schedule_email(
      user.email,
      "login_code_#{user.id}_#{Ecto.UUID.generate()}",
      "Your YSC sign-in code",
      "login_code",
      %{first_name: user.first_name, login_code: code},
      """
      ==============================

      Hi #{Ysc.title_case(user.first_name)},

      Your YSC sign-in code is: #{code}

      This code expires in 10 minutes and works once. Never share it: nobody
      from YSC will ask you for it. If you didn't try to sign in, you can ignore
      this email.

      ==============================
      """,
      user.id
    )
  end
end
