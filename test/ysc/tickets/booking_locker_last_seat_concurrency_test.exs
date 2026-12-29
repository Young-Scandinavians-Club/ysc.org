defmodule Ysc.Tickets.BookingLockerLastSeatConcurrencyTest do
  @moduledoc """
  True-concurrency coverage for the last public tier seat.

  ExUnit's shared SQL sandbox serializes connections and can hide create-time
  oversell. Each buyer Task checks out a **non-sandboxed** connection so the
  two transactions can overlap and `FOR UPDATE` is exercised. Fixtures use
  the same kind of checkout and committed rows are deleted afterwards.

  Do not switch the Repo to Sandbox `:auto`: that mode is global, so every
  other test running at the same time would commit for real and flake.
  """
  use ExUnit.Case, async: false

  alias Ysc.Events.{Event, Ticket, TicketTier}
  alias Ysc.Accounts.User
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Tickets.TicketOrder
  import Ecto.Query
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)
    Ysc.Settings.ensure_settings_exist()
    :ok
  end

  test "only one of two concurrent buyers claims the last public tier seat" do
    event = event_fixture(%{max_attendees: 100})

    tier =
      ticket_tier_fixture(%{
        event_id: event.id,
        quantity: 1,
        type: :paid,
        sale_audience: :public,
        requires_registration: false
      })

    buyers = Enum.map(1..2, fn _ -> user_fixture() end)
    user_ids = [event.organizer_id | Enum.map(buyers, & &1.id)]

    try do
      results =
        buyers
        |> Task.async_stream(
          fn user ->
            :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)

            Tickets.create_ticket_order(user.id, event.id, %{tier.id => 1})
          end,
          max_concurrency: 2,
          timeout: 15_000
        )
        |> Enum.map(fn
          {:ok, result} -> result
          other -> other
        end)

      successes =
        Enum.filter(results, fn
          {:ok, _order} -> true
          _ -> false
        end)

      failures =
        Enum.filter(results, fn
          {:error, _} -> true
          _ -> false
        end)

      pending_count =
        from(t in Ticket,
          where: t.ticket_tier_id == ^tier.id and t.status == :pending
        )
        |> Repo.aggregate(:count)

      assert length(successes) == 1
      assert length(failures) == 1
      assert pending_count == 1
      assert Enum.all?(failures, &match?({:error, :tier_validation_failed}, &1))
    after
      cleanup_committed_rows(event, tier, user_ids)
    end
  end

  defp cleanup_committed_rows(event, tier, user_ids) do
    order_ids =
      from(o in TicketOrder, where: o.event_id == ^event.id, select: o.id)
      |> Repo.all()

    if order_ids != [] do
      Enum.each(order_ids, fn order_id ->
        from(j in Oban.Job,
          where: fragment("?->>'ticket_order_id' = ?", j.args, ^order_id)
        )
        |> Repo.delete_all()
      end)

      from(t in Ticket, where: t.ticket_order_id in ^order_ids)
      |> Repo.delete_all()

      from(o in TicketOrder, where: o.id in ^order_ids) |> Repo.delete_all()
    end

    from(tt in TicketTier, where: tt.id == ^tier.id) |> Repo.delete_all()
    from(e in Event, where: e.id == ^event.id) |> Repo.delete_all()
    # Registering a user also subscribes them to the newsletter. Deleting the
    # user leaves that row behind, and a few dozen of them are enough to make
    # the newsletter sender tests hit the email rate limiter.
    from(s in Ysc.Newsletter.Subscriber, where: s.user_id in ^user_ids)
    |> Repo.delete_all()

    from(u in User, where: u.id in ^user_ids) |> Repo.delete_all()
    Repo.query!("DELETE FROM email_rate_limits")
  end
end
