defmodule Ysc.Bookings.MembershipFreeNightTest do
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures

  alias Ysc.Bookings
  alias Ysc.Bookings.{BookingEntitlement, BookingLocker, Entitlements}
  alias Ysc.Bookings.MembershipFreeNight
  alias Ysc.Repo
  alias Ysc.Subscriptions

  setup do
    Ysc.Ledgers.ensure_basic_accounts()

    stub(Stripe.PaymentIntentMock, :list, fn _params ->
      {:ok,
       %Stripe.List{
         data: [],
         has_more: false,
         object: "list",
         url: "/v1/payment_intents"
       }}
    end)

    %{user: user_fixture()}
  end

  defp subscription(user, stripe_id, status) do
    {:ok, subscription} =
      Subscriptions.create_subscription(%{
        user_id: user.id,
        name: "Membership",
        stripe_id: stripe_id,
        stripe_status: status,
        start_date: DateTime.utc_now(),
        current_period_start: DateTime.utc_now(),
        current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
      })

    subscription
  end

  defp clear_lake_pricing do
    {:ok, _} =
      Bookings.create_pricing_rule(%{
        amount: Money.new(:USD, 50),
        booking_mode: :day,
        price_unit: :per_guest_per_day,
        property: :clear_lake,
        season_id: nil
      })
  end

  defp hold(user, nights, guests) do
    {checkin, checkout} = clear_lake_upcoming_stay_dates(7, nights)

    {:ok, booking} =
      BookingLocker.create_per_guest_booking(
        user.id,
        :clear_lake,
        checkin,
        checkout,
        guests
      )

    booking
  end

  describe "grant_for_signup/2" do
    test "grants one Clear Lake night for one guest, good for a year", %{
      user: user
    } do
      subscription(user, "sub_new", "active")

      assert {:ok, ent} = MembershipFreeNight.grant_for_signup(user, "sub_new")

      assert ent.benefit_kind == :free_nights
      assert ent.free_nights == 1
      assert ent.max_guests == 1
      assert ent.property == :clear_lake
      assert MembershipFreeNight.perk?(ent)

      assert_in_delta DateTime.diff(ent.expires_at, DateTime.utc_now(), :day),
                      365,
                      2
    end

    test "is only granted once", %{user: user} do
      assert {:ok, first} = MembershipFreeNight.grant_for_signup(user, "sub_a")
      assert {:ok, second} = MembershipFreeNight.grant_for_signup(user, "sub_a")

      assert first.id == second.id
      assert Repo.aggregate(BookingEntitlement, :count) == 1
    end

    test "is not granted when a lapsed member rejoins", %{user: user} do
      subscription(user, "migrated_old", "canceled")
      subscription(user, "sub_rejoin", "active")

      assert :not_eligible =
               MembershipFreeNight.grant_for_signup(user, "sub_rejoin")
    end

    test "is not granted to lifetime members or migrated accounts", %{
      user: user
    } do
      lifetime = %{user | lifetime_membership_awarded_at: DateTime.utc_now()}
      migrated = %{user | post_migration_onboarding_completed_at: nil}
      sub_account = %{user | primary_user_id: Ecto.ULID.generate()}

      for ineligible <- [lifetime, migrated, sub_account] do
        assert :not_eligible =
                 MembershipFreeNight.grant_for_signup(ineligible, "sub_x")
      end
    end
  end

  describe "grant_for_renewal/2" do
    test "grants one night per renewal invoice", %{user: user} do
      assert {:ok, first} = MembershipFreeNight.grant_for_renewal(user, "in_1")
      assert {:ok, again} = MembershipFreeNight.grant_for_renewal(user, "in_1")
      assert {:ok, next} = MembershipFreeNight.grant_for_renewal(user, "in_2")

      assert first.id == again.id
      refute first.id == next.id
    end
  end

  describe "redeeming the night" do
    setup %{user: user} do
      clear_lake_pricing()
      {:ok, ent} = MembershipFreeNight.grant_for_renewal(user, "in_redeem")
      %{entitlement: ent}
    end

    test "takes exactly one person-night off the total", %{user: user} do
      booking = hold(user, 3, 2)

      # 3 nights x 2 guests x $50 = $300, less one person-night.
      assert Money.equal?(booking.discount_total, Money.new(:USD, 50))
      assert Money.equal?(booking.total_price, Money.new(:USD, 250))
    end

    test "makes a one-guest, one-night stay free", %{user: user} do
      booking = hold(user, 1, 1)

      assert Money.zero?(booking.total_price)
    end

    test "does not apply to a full-cabin buyout", %{
      user: user,
      entitlement: ent
    } do
      refute Ysc.Bookings.EntitlementDiscount.eligible?(
               ent,
               :clear_lake,
               :buyout,
               [],
               1
             )

      assert [_] = Entitlements.list_usable_for_user(user.id)
    end

    test "comes back when the booking is canceled before check-in", %{
      user: user,
      entitlement: ent
    } do
      booking = hold(user, 2, 1)
      {:ok, confirmed} = BookingLocker.confirm_booking(booking.id)

      assert Repo.reload!(ent).status == :consumed

      # Date changes on the booking that used it keep the discount.
      assert {:ok, %{discount: discount}} =
               Entitlements.price_with_locked_entitlement(
                 confirmed,
                 Money.new(:USD, 100),
                 :day,
                 room_ids: []
               )

      assert Money.equal?(discount, Money.new(:USD, 50))

      {:ok, _} = BookingLocker.cancel_complete_booking(confirmed.id)

      restored = Repo.reload!(ent)
      assert restored.status == :active
      assert is_nil(restored.consumed_booking_id)
      assert [_] = Entitlements.list_usable_for_user(user.id)
    end
  end

  describe "canceling on the day of check-in" do
    setup %{user: user} do
      clear_lake_pricing()
      {:ok, ent} = MembershipFreeNight.grant_for_renewal(user, "in_same_day")
      {:ok, confirmed} = BookingLocker.confirm_booking(hold(user, 1, 1).id)

      %{booking: confirmed, entitlement: ent}
    end

    defp pacific(date, time),
      do: DateTime.new!(date, time, "America/Los_Angeles")

    test "returns the night before check-in time", ctx do
      :ok =
        MembershipFreeNight.restore_for_canceled_booking(
          ctx.booking,
          pacific(ctx.booking.checkin_date, ~T[10:00:00])
        )

      assert Repo.reload!(ctx.entitlement).status == :active
    end

    test "keeps it used from check-in time on", ctx do
      :ok =
        MembershipFreeNight.restore_for_canceled_booking(
          ctx.booking,
          pacific(ctx.booking.checkin_date, ~T[15:00:00])
        )

      assert Repo.reload!(ctx.entitlement).status == :consumed
    end
  end

  describe "reactivating a canceled booking" do
    setup %{user: user} do
      clear_lake_pricing()
      {:ok, ent} = MembershipFreeNight.grant_for_renewal(user, "in_reactivate")
      {:ok, confirmed} = BookingLocker.confirm_booking(hold(user, 1, 1).id)
      {:ok, canceled} = BookingLocker.cancel_complete_booking(confirmed.id)

      %{canceled: canceled, entitlement: ent}
    end

    defp reactivate(booking, status \\ :complete) do
      BookingLocker.admin_activate_unreserved_booking(booking, %{
        checkin_date: booking.checkin_date,
        checkout_date: booking.checkout_date,
        guests_count: booking.guests_count,
        children_count: booking.children_count,
        booking_mode: booking.booking_mode,
        status: status
      })
    end

    test "takes the returned night back", ctx do
      assert {:ok, _} = reactivate(ctx.canceled)

      night = Repo.reload!(ctx.entitlement)
      assert night.status == :consumed
      assert night.consumed_booking_id == ctx.canceled.id
    end

    test "is refused once the night was used on another booking", ctx do
      {:ok, other} = BookingLocker.confirm_booking(hold(ctx.user, 1, 1).id)
      assert other.applied_booking_entitlement_id == ctx.entitlement.id

      assert {:error, :benefit_unavailable} = reactivate(ctx.canceled)
      assert Repo.reload!(ctx.canceled).status == :canceled
    end

    test "is refused while another checkout is holding the night", ctx do
      other = hold(ctx.user, 1, 1)
      assert other.applied_booking_entitlement_id == ctx.entitlement.id

      assert {:error, :benefit_unavailable} = reactivate(ctx.canceled)
    end
  end

  describe "reactivating to hold after the night expired" do
    setup %{user: user} do
      clear_lake_pricing()

      {:ok, ent} =
        MembershipFreeNight.grant_for_renewal(user, "in_hold_consumed")

      {:ok, confirmed} = BookingLocker.confirm_booking(hold(user, 1, 1).id)

      ent
      |> Ecto.Changeset.change(
        expires_at:
          DateTime.utc_now()
          |> DateTime.add(-1, :day)
          |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      {:ok, canceled} = BookingLocker.cancel_complete_booking(confirmed.id)

      %{canceled: canceled, entitlement: ent}
    end

    test "is refused when the night stayed consumed", ctx do
      night = Repo.reload!(ctx.entitlement)
      assert night.status == :consumed
      assert night.consumed_booking_id == ctx.canceled.id

      assert {:error, :benefit_unavailable} = reactivate(ctx.canceled, :hold)
      assert Repo.reload!(ctx.canceled).status == :canceled
    end
  end

  describe "who can be promised the night" do
    test "someone whose only checkout was never paid", %{user: user} do
      subscription(user, "sub_unpaid", "incomplete")

      assert MembershipFreeNight.signup_offer?(user)
    end

    test "not a lapsed member or an imported account", %{user: user} do
      subscription(user, "migrated_lapsed", "canceled")
      refute MembershipFreeNight.signup_offer?(user)

      imported = %{user_fixture() | post_migration_onboarding_completed_at: nil}
      refute MembershipFreeNight.signup_offer?(imported)
    end

    test "still_unused? follows consumption" do
      user = user_fixture()
      {:ok, night} = MembershipFreeNight.grant_for_signup(user, "sub_unused")

      assert MembershipFreeNight.still_unused?(night.id)

      night
      |> Ecto.Changeset.change(
        status: :consumed,
        consumed_at: DateTime.truncate(DateTime.utc_now(), :second)
      )
      |> Repo.update!()

      refute MembershipFreeNight.still_unused?(night.id)
    end

    test "only payments from the launch on count" do
      starts_at = Application.fetch_env!(:ysc, :membership_free_night_starts_at)

      assert MembershipFreeNight.in_program?(starts_at)

      refute MembershipFreeNight.in_program?(
               DateTime.add(starts_at, -1, :second)
             )
    end
  end

  describe "before the program starts" do
    setup do
      original = Application.fetch_env!(:ysc, :membership_free_night_starts_at)

      Application.put_env(
        :ysc,
        :membership_free_night_starts_at,
        ~U[2099-01-01 08:00:00Z]
      )

      on_exit(fn ->
        Application.put_env(:ysc, :membership_free_night_starts_at, original)
      end)
    end

    test "nothing is granted or promised", %{user: user} do
      assert MembershipFreeNight.grant_for_signup(user, "sub_early") ==
               :not_eligible

      assert MembershipFreeNight.grant_for_renewal(user, "in_early") ==
               :not_eligible

      refute MembershipFreeNight.signup_offer?(user)
    end

    test "a renewal falling after the start is promised, one before is not", %{
      user: user
    } do
      sub = %{current_period_end: ~U[2099-01-15 00:00:00Z]}

      assert YscWeb.Emails.MembershipRenewalReminder.prepare_email_data(
               user,
               sub
             )
             |> Map.fetch!(:free_night)

      refute YscWeb.Emails.MembershipRenewalReminder.prepare_email_data(
               user,
               %{current_period_end: ~U[2098-12-20 00:00:00Z]}
             )
             |> Map.fetch!(:free_night)
    end

    test "the cutoff is midnight at the cabin" do
      assert MembershipFreeNight.live?(~D[2099-01-01])
      refute MembershipFreeNight.live?(~D[2098-12-31])
      refute MembershipFreeNight.live?(~U[2099-01-01 07:59:59Z])
    end
  end
end
