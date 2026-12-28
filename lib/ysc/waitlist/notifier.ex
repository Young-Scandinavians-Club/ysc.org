defmodule Ysc.Waitlist.Notifier do
  @moduledoc """
  Emails about the waitlist. They all use the `waitlist_update` template with
  different content; see `YscWeb.Emails.WaitlistUpdate` for the wording.

  Jobs are inserted in the caller's transaction, so an email is only sent if
  the change it describes was saved.
  """

  import Ecto.Query

  alias Ysc.Accounts.User
  alias Ysc.Events.Event
  alias Ysc.Repo
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Offer
  alias YscWeb.Emails.Notifier
  alias YscWeb.Emails.WaitlistUpdate

  def joined(%Entry{} = entry, position) do
    entry = Repo.preload(entry, [:user, :ticket_tier])

    send_update(entry.user, event(entry.event_id), :joined, entry.id, %{
      tier_name: entry.ticket_tier.name,
      quantity: entry.quantity,
      accept_fewer: entry.accept_fewer,
      position: position
    })
  end

  def offer_available(%Offer{} = offer) do
    offer = Repo.preload(offer, [:user, :ticket_tier])

    send_update(
      offer.user,
      event(offer.event_id),
      :offer_available,
      offer.id,
      %{
        tier_name: offer.ticket_tier.name,
        quantity: offer.quantity,
        total: Ysc.Waitlist.Offers.total(offer),
        expires_at: offer.expires_at
      }
    )
  end

  def passed_over(%Entry{} = entry) do
    entry = Repo.preload(entry, [:user, :ticket_tier])

    send_update(entry.user, event(entry.event_id), :passed_over, entry.id, %{
      tier_name: entry.ticket_tier.name,
      quantity: Entry.needed(entry)
    })
  end

  @doc "`why` is `\"expired\"`, `\"cancelled\"` or `\"closed\"`."
  def offer_ended(%Offer{} = offer, why) do
    offer = Repo.preload(offer, [:user, :ticket_tier])
    event = event(offer.event_id)

    why = if why == "closed" and event.state == :cancelled, do: "event_cancelled", else: why

    send_update(offer.user, event, :offer_ended, offer.id, %{
      tier_name: offer.ticket_tier.name,
      quantity: offer.quantity,
      why: why
    })
  end

  def ticket_sold(event, ticket, listing, returned_discount) do
    send_update(ticket.user, event(event.id), :ticket_sold, listing.id, %{
      tier_name: ticket.ticket_tier.name,
      reference_id: ticket.reference_id,
      refund_amount: listing.refund_amount,
      fee_withheld: listing.fee_withheld,
      discount: returned_discount
    })
  end

  @doc "Tells the guest named on a sold ticket, unless that is the owner."
  def ticket_no_longer_valid(event, ticket) do
    guest = ticket.registration
    email = guest && guest.email

    if is_binary(email) and email != "" and
         String.downcase(email) != String.downcase(ticket.user.email) do
      send_update(
        %{id: nil, email: email, first_name: guest.first_name},
        event(event.id),
        :ticket_no_longer_valid,
        ticket.id,
        %{
          tier_name: ticket.ticket_tier.name,
          owner_name:
            "#{ticket.user.first_name} #{ticket.user.last_name}"
            |> String.trim()
        }
      )
    else
      :ok
    end
  end

  @doc "One email per owner, however many of their tickets were left."
  def tickets_not_sold(event, listings) do
    listings
    |> Repo.preload([:user, :ticket_tier])
    |> Enum.group_by(& &1.user_id)
    |> Enum.each(fn {_user_id, [first | _] = owned} ->
      send_update(first.user, event(event.id), :ticket_not_sold, first.id, %{
        tier_name: first.ticket_tier.name,
        quantity: length(owned)
      })
    end)
  end

  defp event(event_id) do
    Repo.one!(
      from(e in Event,
        where: e.id == ^event_id,
        select:
          struct(e, [
            :id,
            :title,
            :state,
            :start_date,
            :start_time,
            :location_name
          ])
      )
    )
  end

  defp send_update(recipient, event, kind, key, details) do
    data = WaitlistUpdate.prepare_email_data(kind, recipient, event, details)

    Notifier.schedule_email(
      recipient.email,
      "waitlist_#{kind}_#{key}",
      WaitlistUpdate.get_subject(data),
      WaitlistUpdate.get_template_name(),
      data,
      "",
      user_id(recipient)
    )

    :ok
  end

  defp user_id(%User{id: id}), do: id
  defp user_id(_guest), do: nil
end
