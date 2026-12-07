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

  alias Ysc.Bookings.{CheckInSignature, WaiverComms}
  alias Ysc.Repo

  @doc """
  Adds a step to `multi` that queues a receipt job for every signature (returned
  by `signatures_fun.(changes)`) that has a `receipt_email`.

  The jobs are inserted in the **same transaction** as the signatures, so a
  committed signature always has its receipt job (and a failed insert rolls the
  signature back). The `signature_id` uniqueness above keeps a replay from
  queueing a second email.
  """
  def enqueue_step(%Ecto.Multi{} = multi, name, signatures_fun)
      when is_function(signatures_fun, 1) do
    Ecto.Multi.run(multi, name, fn _repo, changes ->
      insert_jobs(signatures_fun.(changes))
    end)
  end

  @doc """
  Inserts receipt jobs for `signatures`. Call inside the transaction that
  stored them; returns `{:ok, jobs}` or `{:error, reason}`.

  Queues nothing (`{:ok, []}`) while waiver comms are disabled
  (see `Ysc.Bookings.WaiverComms`).
  """
  def insert_jobs(signatures) when is_list(signatures) do
    if WaiverComms.enabled?(), do: do_insert_jobs(signatures), else: {:ok, []}
  end

  defp do_insert_jobs(signatures) do
    signatures
    |> Enum.filter(&(is_binary(&1.receipt_email) and &1.receipt_email != ""))
    |> Enum.reduce_while({:ok, []}, fn signature, {:ok, jobs} ->
      case %{"signature_id" => to_string(signature.id)}
           |> new()
           |> Oban.insert() do
        {:ok, job} ->
          {:cont, {:ok, [job | jobs]}}

        {:error, reason} ->
          Ysc.Logging.warning("Could not enqueue check-in receipt",
            signature_id: signature.id,
            reason: inspect(reason)
          )

          {:halt, {:error, reason}}
      end
    end)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"signature_id" => signature_id}}) do
    if WaiverComms.enabled?() do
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
          Repo.preload(signature, [
            :waiver_version,
            :booking,
            check_in: :bookings
          ])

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
      signature
      |> signature_bookings()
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
    #{intro(signature)}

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

  # Kiosk signatures hang off a check-in; pre-arrival ones off the booking.
  defp signature_bookings(%CheckInSignature{check_in: %{bookings: bookings}})
       when is_list(bookings),
       do: bookings

  defp signature_bookings(%CheckInSignature{booking: %{} = booking}),
    do: [booking]

  defp signature_bookings(_), do: []

  defp intro(%CheckInSignature{source: "pre_arrival"}),
    do:
      "This is your copy of the waiver you signed on your phone before your stay."

  defp intro(_),
    do: "This is your copy of the sign-in you completed on the cabin kiosk."

  defp role_label("member"), do: "Member"
  defp role_label("adult_guest"), do: "Adult guest"
  defp role_label("parent_guardian"), do: "Parent / legal guardian"
  defp role_label(other), do: other
end
