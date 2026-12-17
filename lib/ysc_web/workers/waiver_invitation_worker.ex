defmodule YscWeb.Workers.WaiverInvitationWorker do
  @moduledoc """
  Delivers one pre-arrival waiver invitation by email and/or SMS.

  The signing token is minted **here, at send time**, and handed straight to the
  mailer / SMS client. Job args carry only the invitation id, and the message is
  deliberately not routed through the generic email/SMS notifiers (which persist
  rendered messages), so the live link never lands in the job table, the message
  log or the member's browser.

  The new token is only *staged* (`WaiverInvitations.stage_token/2`); it replaces
  the link the guest already has once a channel has actually delivered it
  (`WaiverInvitations.mark_sent/3`). A send that fails everywhere therefore
  leaves the previous link working.

  Before each channel the invitation is re-read: a revoked, signed or edited
  invitation is not sent to, and an SMS is never sent to a number whose holder
  has replied STOP. A channel that fails does not fail the job as long as
  another channel got through (the member can re-send); the job retries only
  when a send failed and nothing was delivered.
  """
  require Ysc.Logging

  use Oban.Worker,
    queue: :mailers,
    max_attempts: 5,
    unique: [
      period: 60,
      fields: [:worker, :args],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  import Swoosh.Email, except: [new: 0, new: 1]

  alias Ysc.Bookings.{WaiverComms, WaiverInvitation, WaiverInvitations}
  alias YscWeb.Emails.WaiverInvitation, as: InvitationEmail
  alias YscWeb.Sms.WaiverInvitation, as: InvitationSms

  @doc "Queues delivery of `invitation`."
  def enqueue(%WaiverInvitation{id: id}) do
    %{"invitation_id" => to_string(id)} |> new() |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"invitation_id" => id}}) do
    if WaiverComms.enabled?() do
      deliver(id)
    else
      # Queued before waiver comms were switched off: cancel rather than send.
      {:cancel, :waiver_comms_disabled}
    end
  end

  def perform(_job), do: :ok

  defp deliver(id) do
    with %WaiverInvitation{} = invitation <- WaiverInvitations.get(id),
         {:ok, token, invitation} <- WaiverInvitations.stage_token(invitation) do
      invitation = WaiverInvitations.preload_for_delivery(invitation)
      url = YscWeb.Endpoint.url() <> "/waivers/sign/" <> token

      results =
        [
          {:email, invitation.email, &deliver_email(invitation, url, &1)},
          {:sms, invitation.phone, &deliver_sms(invitation, url, &1)}
        ]
        |> Enum.filter(fn {_channel, address, _fun} ->
          address not in [nil, ""]
        end)
        |> Enum.map(fn {channel, address, fun} ->
          {channel, deliver_if_current(invitation, channel, address, fun)}
        end)

      delivered = for {channel, :ok} <- results, do: channel
      failed = for {channel, {:error, _}} <- results, do: channel

      cond do
        delivered != [] ->
          WaiverInvitations.mark_sent(invitation, delivered)
          :ok

        failed != [] ->
          {:error, "waiver invitation not delivered: #{inspect(failed)}"}

        # Everything was skipped (opted out / contact changed): nothing to retry.
        true ->
          :ok
      end
    else
      # Gone, signed, revoked, or the stay is over: nothing to send.
      nil ->
        :ok

      {:error, reason}
      when reason in [:inactive, :booking_ended, :booking_not_confirmed] ->
        :ok
    end
  end

  # Re-reads the invitation right before a send: it may have been revoked or
  # signed, or its contact changed, since this job started (or was queued).
  defp deliver_if_current(invitation, channel, address, fun) do
    case WaiverInvitations.get_delivery_status(invitation.id) do
      %WaiverInvitation{} = fresh ->
        if WaiverInvitation.active?(fresh) and
             current_address(fresh, channel) == address,
           do: fun.(address),
           else: :skipped

      nil ->
        :skipped
    end
  end

  defp current_address(invitation, :email), do: invitation.email
  defp current_address(invitation, :sms), do: invitation.phone

  defp deliver_email(invitation, url, address) do
    booking = invitation.booking

    data =
      InvitationEmail.prepare_email_data(
        invitation,
        booking,
        url,
        invitation.expires_at
      )

    email =
      Swoosh.Email.new()
      |> to(address)
      |> from({Ysc.EmailConfig.from_name(), Ysc.EmailConfig.from_email()})
      |> subject(InvitationEmail.get_subject(booking))
      |> html_body(InvitationEmail.render(data))
      |> text_body(InvitationEmail.text_body(data))

    case Ysc.Mailer.deliver(email) do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Ysc.Logging.warning("Waiver invitation email failed",
          invitation_id: invitation.id,
          reason: inspect(reason)
        )

        {:error, reason}
    end
  end

  defp deliver_sms(invitation, url, address) do
    booking = invitation.booking
    phone = WaiverInvitation.normalize_phone(address)

    body =
      InvitationSms.render(%{
        first_name: invitation.full_name |> String.split(" ", parts: 2) |> hd(),
        inviter_name: booking.user && booking.user.first_name,
        property_name:
          Ysc.Bookings.PropertyDisplay.short_name(booking.property),
        sign_url: url
      })

    cond do
      is_nil(phone) ->
        Ysc.Logging.warning("Waiver invitation SMS failed",
          invitation_id: invitation.id,
          reason: "invalid phone number"
        )

        {:error, :invalid_phone}

      # The message promises STOP opts out: honour it for every number, not
      # only those that belong to an account.
      Ysc.Sms.opted_out?(phone) ->
        Ysc.Logging.info("Waiver invitation SMS skipped: number opted out",
          invitation_id: invitation.id
        )

        :skipped

      true ->
        with {:ok, :allowed} <- Ysc.SmsRateLimit.check_rate_limit(phone),
             {:ok, _} <- Ysc.Flowroute.Client.send_sms(to: phone, body: body) do
          :ok
        else
          other ->
            Ysc.Logging.warning("Waiver invitation SMS failed",
              invitation_id: invitation.id,
              reason: inspect(other)
            )

            {:error, other}
        end
    end
  end
end
