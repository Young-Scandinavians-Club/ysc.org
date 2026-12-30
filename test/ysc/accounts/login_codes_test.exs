defmodule Ysc.Accounts.LoginCodesTest do
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures

  alias Ysc.Accounts
  alias Ysc.Accounts.LoginCodes
  alias Ysc.VerificationCode

  setup do
    user = user_fixture()

    # Keep code emails in the queue instead of delivering them inline, so tests
    # can read the code (same switch as Oban.Testing.with_testing_mode/2).
    Process.put(:oban_testing, :manual)

    {:ok, user: user, attempt_id: LoginCodes.generate_attempt_id()}
  end

  defp record(attempt_id),
    do: Repo.get_by(VerificationCode, code_type: "login:#{attempt_id}")

  # A well-formed code that is neither the real one nor the non-prod bypass.
  defp wrong_code(code), do: if(code == "111111", do: "222222", else: "111111")

  defp sent_codes(user) do
    [worker: YscWeb.Workers.EmailNotifier]
    |> all_enqueued()
    |> Enum.filter(
      &(&1.args["template"] == "login_code" and
          &1.args["recipient"] == user.email)
    )
    |> Enum.map(& &1.args["params"]["login_code"])
  end

  describe "request/2" do
    test "emails the member a code that signs them in once", %{
      user: user,
      attempt_id: attempt_id
    } do
      assert :ok = LoginCodes.request(user.email, attempt_id)
      assert [code] = sent_codes(user)

      assert {:ok, signed_in} = LoginCodes.verify(attempt_id, code)
      assert signed_in.id == user.id
      assert {:error, :expired} = LoginCodes.verify(attempt_id, code)
    end

    test "re-sends the same code and keeps the wrong-guess count", %{
      user: user,
      attempt_id: attempt_id
    } do
      LoginCodes.request(user.email, attempt_id)
      %{code: code} = record(attempt_id)
      LoginCodes.verify(attempt_id, wrong_code(code))

      LoginCodes.request(user.email, attempt_id)

      assert %{code: ^code, failed_attempts: 1} = record(attempt_id)
      assert sent_codes(user) == [code, code]
    end

    test "stores a code but emails nobody for an unknown address", %{
      attempt_id: attempt_id
    } do
      assert :ok = LoginCodes.request("nobody@example.com", attempt_id)

      assert %{user_id: "none"} = record(attempt_id)
      refute_enqueued(worker: YscWeb.Workers.EmailNotifier)
    end

    test "stops sending, and makes codes unusable, past the hourly cap", %{
      user: user
    } do
      for _ <- 1..10 do
        LoginCodes.request(user.email, LoginCodes.generate_attempt_id())
      end

      attempt_id = LoginCodes.generate_attempt_id()
      assert :ok = LoginCodes.request(user.email, attempt_id)

      assert length(sent_codes(user)) == 10
      assert %{user_id: "none", code: code} = record(attempt_id)
      assert {:error, :invalid_code} = LoginCodes.verify(attempt_id, code)
    end
  end

  describe "verify/2" do
    test "cancels the code on the last allowed wrong guess", %{
      user: user,
      attempt_id: attempt_id
    } do
      LoginCodes.request(user.email, attempt_id)
      %{code: code} = record(attempt_id)
      wrong = wrong_code(code)

      for _ <- 2..LoginCodes.max_failed_attempts() do
        assert {:error, :invalid_code} = LoginCodes.verify(attempt_id, wrong)
      end

      assert {:error, :too_many_attempts} = LoginCodes.verify(attempt_id, wrong)
      assert {:error, :expired} = LoginCodes.verify(attempt_id, code)
    end

    test "a new code after cancellation starts with a fresh count", %{
      user: user,
      attempt_id: attempt_id
    } do
      LoginCodes.request(user.email, attempt_id)
      wrong = wrong_code(record(attempt_id).code)
      for _ <- 1..5, do: LoginCodes.verify(attempt_id, wrong)

      LoginCodes.request(user.email, attempt_id)

      assert %{failed_attempts: 0, code: code} = record(attempt_id)
      assert {:ok, _user} = LoginCodes.verify(attempt_id, code)
    end

    test "answers the same way for unknown addresses, even for the right code",
         %{attempt_id: attempt_id} do
      LoginCodes.request("nobody@example.com", attempt_id)
      %{code: code} = record(attempt_id)

      for guess <- [code, "000000", code, code] do
        assert {:error, :invalid_code} = LoginCodes.verify(attempt_id, guess)
      end

      assert {:error, :too_many_attempts} = LoginCodes.verify(attempt_id, code)
      assert {:error, :expired} = LoginCodes.verify(attempt_id, code)
    end

    test "rejects an expired code", %{user: user, attempt_id: attempt_id} do
      LoginCodes.request(user.email, attempt_id)
      record = record(attempt_id)

      record
      |> Ecto.Changeset.change(
        expires_at: DateTime.add(DateTime.utc_now(:second), -1)
      )
      |> Repo.update!()

      assert {:error, :expired} = LoginCodes.verify(attempt_id, record.code)
    end

    test "a code stops working once the member's email changes", %{
      user: user,
      attempt_id: attempt_id
    } do
      LoginCodes.request(user.email, attempt_id)
      %{code: code} = record(attempt_id)

      {:ok, _user} = Accounts.update_verified_email(user, unique_user_email())

      assert {:error, :invalid_code} = LoginCodes.verify(attempt_id, code)
    end

    test "another attempt for the same member cannot use or cancel the code", %{
      user: user,
      attempt_id: attempt_id
    } do
      other = LoginCodes.generate_attempt_id()
      LoginCodes.request(user.email, attempt_id)
      LoginCodes.request(user.email, other)
      %{code: code} = record(attempt_id)
      wrong = wrong_code(record(other).code)
      for _ <- 1..5, do: LoginCodes.verify(other, wrong)

      assert {:ok, _user} = LoginCodes.verify(attempt_id, code)
    end
  end
end
