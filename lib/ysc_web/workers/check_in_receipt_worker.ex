defmodule YscWeb.Workers.CheckInReceiptWorker do
  @moduledoc """
  Emails a signer a copy of what they signed on the property kiosk
  (Cal. Civ. Code § 1633.12: a signer must be able to retain a copy).

  The email contains the signer's name, role, signing time, the waiver version +
  SHA-256, and the full text that was displayed. It is sent only to the
  `receipt_email` the signer typed on the kiosk, and only when they provided one.
  """
  require Ysc.Logging

  # One receipt per signature, even if racing requests both enqueue it.
  use Oban.Worker,
    queue: :mailers,
    max_attempts: 5,
    unique: [keys: [:signature_id], period: :infinity]

  import Swoosh.Email, except: [new: 0, new: 1]

  alias Ysc.Bookings.CheckInSignature
  alias Ysc.Repo

  @doc """
  Whether kiosk waiver comms are switched on. Off by default; set
  `CHECK_IN_WAIVER_COMMS_ENABLED=true` (see `config/runtime.exs`) once the kiosk is released.
  """
  def enabled? do
    Application.get_env(:ysc, :check_in_waiver_comms_enabled, false) == true
  end

  @doc """
  Enqueue receipts for every signature in `signatures` that has a `receipt_email`.
  Does nothing while waiver comms are disabled (see `enabled?/0`).
  """
  def enqueue_for(signatures) when is_list(signatures) do
    if enabled?(), do: do_enqueue_for(signatures), else: :ok
  end

  defp do_enqueue_for(signatures) do
    signatures
    |> Enum.filter(&(is_binary(&1.receipt_email) and &1.receipt_email != ""))
    |> Enum.each(fn signature ->
      case %{"signature_id" => to_string(signature.id)}
           |> new()
           |> Oban.insert() do
        {:ok, _job} ->
          :ok

        {:error, reason} ->
          # Never fail the check-in because a receipt could not be queued.
          Ysc.Logging.warning("Could not enqueue check-in receipt",
            signature_id: signature.id,
            reason: inspect(reason)
          )
      end
    end)

    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"signature_id" => signature_id}}) do
    if enabled?() do
      send_receipt(signature_id)
    else
      # Queued before the switch was turned off: cancel rather than send.
      {:cancel, :check_in_waiver_comms_disabled}
    end
  end

  def perform(_job), do: :ok

  defp send_receipt(signature_id) do
    case Repo.get(CheckInSignature, signature_id) do
      nil ->
        :ok

      %CheckInSignature{receipt_email: email} when email in [nil, ""] ->
        :ok

      signature ->
        signature =
          Repo.preload(signature, [:waiver_version, check_in: :bookings])

        deliver(signature)
    end
  end

  defp deliver(%CheckInSignature{} = signature) do
    email =
      Swoosh.Email.new()
      |> to(signature.receipt_email)
      |> from({Ysc.EmailConfig.from_name(), Ysc.EmailConfig.from_email()})
      |> subject("Your YSC cabin sign-in receipt")
      |> text_body(body(signature))

    case Ysc.Mailer.deliver(email) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc false
  def body(%CheckInSignature{} = signature) do
    bookings =
      signature.check_in.bookings
      |> Enum.map_join(", ", & &1.reference_id)

    minors =
      case signature.minors do
        [] ->
          ""

        minors ->
          "Signed on behalf of minor(s): " <>
            Enum.map_join(
              minors,
              ", ",
              &"#{&1["first_name"]} #{&1["last_name"]}"
            ) <>
            "\n"
      end

    """
    This is your copy of the sign-in you completed on the cabin kiosk.

    Name: #{signature.full_name}
    Role: #{role_label(signature.role)}
    #{minors}Booking: #{bookings}
    Signed (UTC): #{DateTime.to_iso8601(signature.signed_at)}
    Waiver version: #{signature.waiver_version.version}
    Waiver SHA-256: #{signature.waiver_version.sha256}

    ---------------------------------------------------------------
    TEXT YOU AGREED TO
    ---------------------------------------------------------------

    #{signature.waiver_version.body}

    ---------------------------------------------------------------
    Keep this email for your records. Questions? Reply to the club.
    """
  end

  defp role_label("member"), do: "Member"
  defp role_label("adult_guest"), do: "Adult guest"
  defp role_label("parent_guardian"), do: "Parent / legal guardian"
  defp role_label(other), do: other
end
