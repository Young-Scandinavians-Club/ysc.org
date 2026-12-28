defmodule Ysc.Waitlist.Admin do
  @moduledoc """
  What the event's Waitlist tab shows, and the actions on it.
  """

  import Ecto.Query

  alias Ysc.Accounts.User
  alias Ysc.Events.Event
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketTier
  alias Ysc.Repo
  alias Ysc.Waitlist.Allocator
  alias Ysc.Waitlist.Entry
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.Offer

  @user_fields [:id, :first_name, :last_name, :email]

  @doc """
  Everything about an event's waitlist:

    * `:line` - `[%{entry: entry, position: n}]`, in order, per tier
    * `:listings` - tickets on offer
    * `:offers` - open offers
    * `:sales` - tickets sold, newest first, with their refund status
  """
  def overview(event_id) do
    %{
      line: line(event_id),
      listings: event_id |> listings_query("listed") |> Repo.all(),
      offers: offers(event_id),
      sales: event_id |> listings_query("sold") |> Repo.all()
    }
  end

  defp line(event_id) do
    event_id
    |> line_query()
    |> Repo.all()
    |> Enum.group_by(& &1.ticket_tier_id)
    |> Enum.sort_by(fn {_tier_id, [entry | _]} -> entry.ticket_tier.name end)
    |> Enum.flat_map(fn {_tier_id, entries} ->
      entries
      |> Enum.with_index(1)
      |> Enum.map(fn {entry, position} ->
        %{entry: entry, position: position}
      end)
    end)
  end

  defp line_query(event_id) do
    from(e in Entry,
      where: e.event_id == ^event_id and e.status == "waiting",
      order_by: [asc: e.joined_at, asc: e.id],
      preload: [user: ^users(), ticket_tier: ^tiers()]
    )
  end

  defp listings_query(event_id, status) do
    tickets =
      from(t in Ticket,
        select: struct(t, [:id, :reference_id, :user_id, :ticket_order_id]),
        preload: [user: ^users()]
      )

    from(l in Listing,
      where: l.event_id == ^event_id and l.status == ^status,
      order_by: [desc: l.ended_at, asc: l.listed_at],
      preload: [
        user: ^users(),
        ticket_tier: ^tiers(),
        ticket: ^tickets,
        new_ticket: ^tickets
      ]
    )
  end

  defp offers(event_id) do
    from(o in Offer,
      where: o.event_id == ^event_id and o.status == "open",
      order_by: [asc: o.expires_at],
      preload: [user: ^users(), ticket_tier: ^tiers()]
    )
    |> Repo.all()
  end

  defp users, do: from(u in User, select: struct(u, ^@user_fields))
  defp tiers, do: from(tt in TicketTier, select: struct(tt, [:id, :name]))

  @doc "Whether the event has a waitlist tab: it is on, or was used before."
  def visible?(%Event{waitlist_enabled: true}), do: true

  def visible?(%Event{id: event_id}) do
    from(tt in TicketTier,
      where: tt.event_id == ^event_id and not is_nil(tt.waitlist_opened_at)
    )
    |> Repo.exists?()
  end

  @doc "Takes a member out of line, ending their open offer if they have one."
  def remove_entry(entry_id) do
    case Repo.get(Entry, entry_id) do
      nil ->
        {:error, :not_found}

      entry ->
        result =
          Repo.transaction(fn ->
            Allocator.lock_event(entry.event_id)
            entry = Repo.get!(Entry, entry.id)
            if entry.status != "waiting", do: Repo.rollback(:not_waiting)

            offer = Repo.get_by(Offer, entry_id: entry.id, status: "open")

            if offer && Offer.in_checkout?(offer),
              do: Repo.rollback(:in_checkout)

            if offer, do: Ysc.Waitlist.Offers.finish!(offer, "cancelled")
            entry |> Entry.status_changeset("removed") |> Repo.update!()
          end)

        with {:ok, _entry} <- result do
          Allocator.run(entry.event_id)
          :ok
        end
    end
  end

  @doc false
  def ci_query_explain_query do
    line_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end
end
