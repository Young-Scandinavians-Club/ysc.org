defmodule Ysc.BookingReceiptContextTest do
  @moduledoc """
  Covers the context functions the booking receipt page uses instead of
  querying the repo itself.
  """
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures

  alias Ysc.Bookings
  alias Ysc.Bookings.PendingRefund
  alias Ysc.Ledgers
  alias Ysc.Repo

  setup do
    Ledgers.ensure_basic_accounts()
    :ok
  end

  describe "get_booking_with_rooms_and_user!/1" do
    test "returns the booking with its rooms and user loaded" do
      user = user_fixture()
      booking = booking_fixture(%{user_id: user.id})

      loaded = Bookings.get_booking_with_rooms_and_user!(booking.id)

      assert loaded.id == booking.id
      assert loaded.user.id == user.id
      assert is_list(loaded.rooms)
    end

    test "reads the row as it is now, not a cached copy" do
      booking = booking_fixture()

      assert Bookings.get_booking_with_rooms_and_user!(booking.id).status ==
               booking.status

      booking
      |> Ecto.Changeset.change(status: :canceled)
      |> Repo.update!()

      assert Bookings.get_booking_with_rooms_and_user!(booking.id).status ==
               :canceled
    end

    test "raises for an unknown booking" do
      assert_raise Ecto.NoResultsError, fn ->
        Bookings.get_booking_with_rooms_and_user!(Ecto.ULID.generate())
      end
    end
  end

  describe "get_pending_refund_for_booking/1" do
    setup do
      user = user_fixture()
      booking = booking_fixture(%{user_id: user.id})

      {:ok, {payment, _, _}} =
        Ledgers.process_payment(%{
          user_id: user.id,
          amount: booking.total_price,
          entity_type: :booking,
          entity_id: booking.id,
          external_payment_id:
            "pi_receipt_#{System.unique_integer([:positive])}",
          stripe_fee: Money.new(100, :USD),
          description: "Booking payment",
          property: booking.property,
          payment_method_id: nil
        })

      %{booking: booking, payment: payment}
    end

    test "returns nil when the booking has none", %{booking: booking} do
      assert Bookings.get_pending_refund_for_booking(booking.id) == nil
    end

    test "returns the newest pending refund and ignores resolved ones", %{
      booking: booking,
      payment: payment
    } do
      older =
        insert_pending_refund(
          booking,
          payment,
          :pending,
          ~U[2026-01-01 10:00:00Z]
        )

      newer =
        insert_pending_refund(
          booking,
          payment,
          :pending,
          ~U[2026-01-02 10:00:00Z]
        )

      _rejected =
        insert_pending_refund(
          booking,
          payment,
          :rejected,
          ~U[2026-01-03 10:00:00Z]
        )

      assert %PendingRefund{id: id} =
               Bookings.get_pending_refund_for_booking(booking.id)

      assert id == newer.id
      refute id == older.id
    end

    test "does not return another booking's refund", %{
      booking: booking,
      payment: payment
    } do
      other = booking_fixture()
      insert_pending_refund(other, payment, :pending, ~U[2026-01-01 10:00:00Z])

      assert Bookings.get_pending_refund_for_booking(booking.id) == nil
    end
  end

  describe "list_stripe_payment_entries_for_booking/1" do
    test "returns the booking's stripe debit entries oldest first, with payments" do
      user = user_fixture()
      booking = booking_fixture(%{user_id: user.id})

      pay = fn suffix ->
        {:ok, {payment, _, _}} =
          Ledgers.process_payment(%{
            user_id: user.id,
            amount: Money.new(5000, :USD),
            entity_type: :booking,
            entity_id: booking.id,
            external_payment_id:
              "pi_entries_#{suffix}_#{System.unique_integer([:positive])}",
            stripe_fee: Money.new(100, :USD),
            description: "Booking payment",
            property: booking.property,
            payment_method_id: nil
          })

        payment
      end

      first = pay.("a")
      second = pay.("b")

      entries = Ledgers.list_stripe_payment_entries_for_booking(booking.id)

      assert Enum.map(entries, & &1.payment.id) == [first.id, second.id]
      assert Enum.all?(entries, &(&1.debit_credit == :debit))
      assert Enum.all?(entries, &Ecto.assoc_loaded?(&1.payment.payment_method))
    end

    test "is empty for a booking with no payments" do
      booking = booking_fixture()
      assert Ledgers.list_stripe_payment_entries_for_booking(booking.id) == []
    end
  end

  describe "query EXPLAIN targets" do
    test "the new queries plan" do
      for query <- [
            Bookings.ci_query_explain_pending_refund_for_booking_query(),
            Ledgers.ci_query_explain_stripe_payment_entries_for_booking_query()
          ] do
        assert {sql, _params} = Repo.to_sql(:all, query)

        assert {:ok, _} =
                 Ecto.Adapters.SQL.query(
                   Repo,
                   "EXPLAIN " <> sql,
                   explain_params(query)
                 )
      end
    end
  end

  defp explain_params(query) do
    {_sql, params} = Repo.to_sql(:all, query)
    params
  end

  defp insert_pending_refund(booking, payment, status, inserted_at) do
    {:ok, refund} =
      %PendingRefund{}
      |> PendingRefund.changeset(%{
        booking_id: booking.id,
        payment_id: payment.id,
        policy_refund_amount: Money.new(1000, :USD),
        status: status,
        cancellation_reason: "Change of plans"
      })
      |> Repo.insert()

    refund
    |> Ecto.Changeset.change(inserted_at: inserted_at)
    |> Repo.update!()
  end
end
