defmodule Ysc.Waitlist.Offers do
  @moduledoc """
  Creating and ending offers. Every function that writes runs inside a
  transaction that holds the event lock (`Ysc.Waitlist.Allocator.lock_event/1`).
  """

  import Ecto.Query

  alias Ysc.Accounts.User
  alias Ysc.Repo
  alias Ysc.Waitlist.Allocator
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Notifier
  alias Ysc.Waitlist.Offer
  alias Ysc.Waitlist.OfferSeat

  @doc "The member's open offers for an event, oldest first."
  def list_open(user_id, event_id) do
    user_id |> open_query(event_id) |> Repo.all()
  end

  defp open_query(user_id, event_id) do
    from(o in Offer,
      where: o.user_id == ^user_id and o.event_id == ^event_id,
      where: o.status == "open",
      order_by: [asc: o.inserted_at],
      preload: [:ticket_tier, :entry, seats: ^active_seats_query()]
    )
  end

  defp active_seats_query do
    from(s in OfferSeat, where: s.active, order_by: [asc: s.id])
  end

  @doc "Total price of an offer before the member's own discount."
  def total(%Offer{seats: seats}) do
    Enum.reduce(seats, Money.new(0, :USD), &Money.add!(&2, &1.price))
  end

  @doc """
  Holds seats for a member and emails them. `listings` come first; the
  remaining `quantity - length(listings)` seats are the club's, at `club_price`.
  """
  def create!(%Entry{} = entry, quantity, listings, club_price, expires_at) do
    offer =
      Repo.insert!(%Offer{
        entry_id: entry.id,
        event_id: entry.event_id,
        ticket_tier_id: entry.ticket_tier_id,
        user_id: entry.user_id,
        quantity: quantity,
        expires_at: expires_at
      })

    seats =
      Enum.map(listings, &{&1.id, &1.full_price}) ++
        List.duplicate({nil, club_price}, quantity - length(listings))

    seats =
      Enum.map(seats, fn {listing_id, price} ->
        Repo.insert!(%OfferSeat{
          offer_id: offer.id,
          listing_id: listing_id,
          price: price
        })
      end)

    offer = %{offer | seats: seats}
    Notifier.offer_available(offer)
    offer
  end

  @doc """
  Ends an open offer, frees its seats and emails the member unless they ended it
  themselves. `status` is one of the ended statuses of `Ysc.Waitlist.Offer`.

  A member whose offer ran out leaves the line.
  """
  def finish!(%Offer{} = offer, status) do
    {count, _} =
      from(o in Offer, where: o.id == ^offer.id and o.status == "open")
      |> Repo.update_all(
        set: [
          status: status,
          ended_at: now(),
          updated_at: now(),
          checkout_order_id: nil
        ]
      )

    if count == 1 do
      release_seats(offer.id)

      if status == "expired" do
        from(e in Entry,
          where: e.id == ^offer.entry_id and e.status == "waiting"
        )
        |> Repo.update_all(set: [status: "expired", updated_at: now()])
      end

      if status in ["expired", "cancelled", "closed"],
        do: Notifier.offer_ended(offer, status)
    end

    :ok
  end

  @doc "Lets an ended offer's listed tickets go into a new offer."
  def release_seats(offer_id) do
    from(s in OfferSeat, where: s.offer_id == ^offer_id and s.active)
    |> Repo.update_all(set: [active: false, updated_at: now()])

    :ok
  end

  @doc """
  The member says no. With `keep_place?` they stay in line and are only offered
  tickets that turn up later; otherwise they leave the line.
  """
  def decline(%User{} = user, offer_id, keep_place?) do
    with %Offer{user_id: user_id} = offer when user_id == user.id <-
           Repo.get(Offer, offer_id) || {:error, :not_found} do
      result =
        Repo.transaction(fn ->
          Allocator.lock_event(offer.event_id)
          offer = Repo.get!(Offer, offer.id)

          cond do
            offer.status != "open" -> Repo.rollback(:offer_ended)
            Offer.in_checkout?(offer) -> Repo.rollback(:in_checkout)
            true -> finish!(offer, "declined")
          end

          decline_entry(offer.entry_id, keep_place?)
        end)

      with {:ok, _} <- result do
        Allocator.run(offer.event_id)
        :ok
      end
    else
      %Offer{} -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp decline_entry(entry_id, keep_place?) do
    changes =
      if keep_place?,
        do: [declined_at: DateTime.utc_now()],
        else: [status: "left"]

    Entry |> Repo.get!(entry_id) |> Ecto.Changeset.change(changes) |> Repo.update!()
  end

  @doc "Ends an offer for an admin. The member is told and keeps their place."
  def end_as_admin(offer_id) do
    case Repo.get(Offer, offer_id) do
      nil ->
        {:error, :not_found}

      offer ->
        result =
          Repo.transaction(fn ->
            Allocator.lock_event(offer.event_id)
            offer = Repo.get!(Offer, offer.id)

            cond do
              offer.status != "open" -> Repo.rollback(:offer_ended)
              Offer.in_checkout?(offer) -> Repo.rollback(:in_checkout)
              true -> finish!(offer, "cancelled")
            end

            # Without this the next run would hand the same tickets straight
            # back to them.
            decline_entry(offer.entry_id, true)
          end)

        with {:ok, _} <- result do
          Allocator.run(offer.event_id)
          :ok
        end
    end
  end

  @doc "Locks and returns the listings behind an offer's active seats."
  def lock_seats(offer_id) do
    from(s in OfferSeat,
      left_join: l in Listing,
      on: l.id == s.listing_id,
      where: s.offer_id == ^offer_id and s.active,
      order_by: [asc: s.id],
      select: {s, l}
    )
    |> Repo.all()
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc false
  def ci_query_explain_query do
    open_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      Ysc.Ci.QueryExplain.Fixtures.ulid()
    )
  end
end
