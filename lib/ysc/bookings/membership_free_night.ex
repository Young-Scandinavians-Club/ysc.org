defmodule Ysc.Bookings.MembershipFreeNight do
  @moduledoc """
  The membership perk: one free night at the Clear Lake cabin.

  Granted as a `BookingEntitlement`, so checkout applies it like any other
  member benefit.

    * First membership payment (a newly approved member).
    * Every automatic renewal.
    * Never when a lapsed member pays to rejoin. Renewals after that rejoin
      count again.

  One per membership (the primary account holder), covering one guest for one
  night of a shared stay, valid for a year. Lifetime members pay no renewals
  and receive nothing.
  """
  import Ecto.Query, warn: false

  require Ysc.Logging

  alias Ysc.Accounts
  alias Ysc.Accounts.User
  alias Ysc.Bookings
  alias Ysc.Bookings.{Booking, BookingEntitlement}
  alias Ysc.Repo
  alias Ysc.Subscriptions

  @signup_source "membership_signup"
  @renewal_source "membership_renewal"
  @sources [@signup_source, @renewal_source]

  @timezone "America/Los_Angeles"

  # A first night still unused this long after it was granted gets one reminder.
  # The window lets the daily sweep catch up after missed runs without mailing
  # every old unused night.
  @reminder_after_days 90
  @reminder_window_days 14

  @doc "True for entitlements created by this perk (not admin grants)."
  def perk?(%BookingEntitlement{source: source}), do: source in @sources

  @doc """
  True when this account can hold the perk at all: the primary account holder
  of a dues-paying membership.
  """
  def eligible_account?(%User{} = user) do
    not Accounts.sub_account?(user) and
      not Accounts.has_lifetime_membership?(user)
  end

  @doc """
  True when this account's first membership payment would earn the night.
  WordPress-migrated members were already members, so they only earn it on
  renewal.
  """
  def signup_eligible?(%User{} = user) do
    live?() and eligible_account?(user) and not Accounts.wp_migrated?(user)
  end

  @doc """
  True when it is safe to promise a first-payment night to someone who has not
  paid yet: they would earn it, and they have not been a member before.
  """
  def signup_offer?(%User{} = user) do
    signup_eligible?(user) and not Subscriptions.returning_member?(user)
  end

  @doc """
  True for a payment made, or a renewal falling, on or after the day the perk
  starts (`:membership_free_night_starts_at`). A late or retried webhook for an
  older payment earns nothing; there is no backfill. A date counts from the
  start of that day at the cabin; no date means now.
  """
  def live?(at \\ nil)

  def live?(nil), do: live?(DateTime.utc_now())

  def live?(%Date{} = date),
    do: live?(DateTime.new!(date, ~T[00:00:00], @timezone))

  def live?(%DateTime{} = at) do
    starts_at = Application.fetch_env!(:ysc, :membership_free_night_starts_at)
    DateTime.compare(at, starts_at) != :lt
  end

  @doc "Like `live?/1`, but a missing payment time counts as now."
  def in_program?(paid_at), do: live?(paid_at)

  @doc """
  True when this perk night is still unused. Used to skip a reminder that
  was queued before the member booked.
  """
  def still_unused?(id) when is_binary(id) do
    Repo.exists?(
      from(e in BookingEntitlement,
        where: e.id == ^id,
        where: e.source in ^@sources,
        where: e.status == :active,
        where: is_nil(e.consumed_at)
      )
    )
  end

  def still_unused?(_), do: false

  @doc """
  Grants the first-payment night for the subscription `stripe_subscription_id`.

  Returns `:not_eligible` when the member has held a membership before (a
  rejoin). Safe to call more than once; a member only ever gets one.
  """
  def grant_for_signup(%User{} = user, stripe_subscription_id) do
    if signup_eligible?(user) and
         not Subscriptions.returning_member?(user,
           except_stripe_id: stripe_subscription_id
         ) do
      grant(user, @signup_source, "#{@signup_source}:#{user.id}")
    else
      :not_eligible
    end
  end

  @doc """
  Grants the renewal night for the paid renewal invoice `invoice_id`.
  Safe to call more than once for the same invoice.
  """
  def grant_for_renewal(%User{} = user, invoice_id)
      when is_binary(invoice_id) do
    if live?() and eligible_account?(user) do
      grant(user, @renewal_source, "#{@renewal_source}:#{invoice_id}")
    else
      :not_eligible
    end
  end

  def grant_for_renewal(_user, _invoice_id), do: :not_eligible

  @doc """
  Gives the night back when a confirmed booking that used it is canceled
  before check-in. Admin-granted entitlements are left as they are.
  """
  def restore_for_canceled_booking(
        %Booking{} = booking,
        now \\ DateTime.utc_now()
      ) do
    now = DateTime.truncate(now, :second)

    if before_checkin?(booking, now) do
      booking.id
      |> restorable_query(now)
      |> Repo.update_all(
        set: [
          status: :active,
          consumed_at: nil,
          consumed_booking_id: nil,
          updated_at: now
        ]
      )
    end

    :ok
  end

  @doc """
  Takes back the night that canceling `booking` returned, before the booking is
  reactivated to `status`. Must run in the same transaction.

  A `:hold` leaves the night active for checkout to consume. Returns
  `{:error, :benefit_unavailable}` when the night has gone elsewhere since, as
  reactivating would honor it twice.
  """
  def reclaim_for_reactivated_booking(
        %Booking{applied_booking_entitlement_id: nil},
        _status
      ),
      do: :ok

  def reclaim_for_reactivated_booking(%Booking{} = booking, status) do
    entitlement =
      Repo.one(
        from(e in BookingEntitlement,
          where: e.id == ^booking.applied_booking_entitlement_id,
          where: e.source in ^@sources,
          lock: "FOR UPDATE"
        )
      )

    cond do
      # Admin grants are never returned on cancel, so there is nothing to take.
      is_nil(entitlement) ->
        :ok

      # Still consumed by this booking: complete reactivation can keep it, but
      # a hold would later fail confirmation because consume requires active.
      entitlement.consumed_booking_id == booking.id and status == :hold ->
        {:error, :benefit_unavailable}

      entitlement.consumed_booking_id == booking.id ->
        :ok

      taken_elsewhere?(entitlement, booking) ->
        {:error, :benefit_unavailable}

      status == :complete ->
        consume(entitlement, booking)

      expired?(entitlement) ->
        {:error, :benefit_unavailable}

      true ->
        :ok
    end
  end

  defp taken_elsewhere?(entitlement, booking) do
    not is_nil(entitlement.consumed_booking_id) or
      entitlement.status == :revoked or
      Repo.exists?(
        from(b in Booking,
          where: b.applied_booking_entitlement_id == ^entitlement.id,
          where: b.status == :hold,
          where: b.id != ^booking.id
        )
      )
  end

  # Not `Entitlements.consume_for_booking!/2`: this booking already used the
  # night, so it is honored even if it has expired since.
  defp consume(entitlement, booking) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    entitlement
    |> Ecto.Changeset.change(
      status: :consumed,
      consumed_at: now,
      consumed_booking_id: booking.id
    )
    |> Repo.update!()

    :ok
  end

  defp expired?(%{expires_at: nil}), do: false

  defp expired?(%{expires_at: expires_at}),
    do: DateTime.compare(expires_at, DateTime.utc_now()) != :gt

  defp before_checkin?(booking, now) do
    checkin =
      DateTime.new!(booking.checkin_date, Bookings.checkin_time(), @timezone)

    DateTime.compare(now, checkin) == :lt
  end

  @doc """
  First-payment nights still unused about three months on, held by active
  accounts. Renewal nights are not reminded about.
  """
  def list_due_for_reminder(now \\ DateTime.utc_now()) do
    now |> due_for_reminder_query() |> Repo.all()
  end

  @doc ~S|The last day to book with this night, e.g. "December 10, 2027".|
  def book_by(%BookingEntitlement{expires_at: %DateTime{} = expires_at}) do
    expires_at
    |> DateTime.shift_zone!(@timezone)
    |> Calendar.strftime("%B %-d, %Y")
  end

  def book_by(_entitlement), do: nil

  defp due_for_reminder_query(now) do
    now = DateTime.truncate(now, :second)
    newest = DateTime.add(now, -@reminder_after_days, :day)
    oldest = DateTime.add(newest, -@reminder_window_days, :day)

    from(e in BookingEntitlement,
      join: u in assoc(e, :user),
      where: u.state == :active,
      where: e.source == ^@signup_source,
      where: e.status == :active,
      where: is_nil(e.consumed_at),
      where: e.expires_at > ^now,
      where: e.inserted_at <= ^newest and e.inserted_at > ^oldest
    )
  end

  defp restorable_query(booking_id, now) do
    from(e in BookingEntitlement,
      where: e.consumed_booking_id == ^booking_id,
      where: e.status == :consumed,
      where: e.source in ^@sources,
      where: is_nil(e.expires_at) or e.expires_at > ^now
    )
  end

  defp grant(user, source, reference) do
    attrs = %{
      benefit_kind: :free_nights,
      free_nights: 1,
      max_guests: 1,
      property: :clear_lake,
      expires_at: expires_at(),
      internal_note: internal_note(source)
    }

    changeset =
      %BookingEntitlement{}
      |> BookingEntitlement.create_changeset(attrs)
      |> Ecto.Changeset.put_change(:user_id, user.id)
      |> Ecto.Changeset.put_change(:source, source)
      |> Ecto.Changeset.put_change(:source_reference, reference)

    case Repo.insert(changeset,
           on_conflict: :nothing,
           conflict_target: :source_reference
         ) do
      {:ok, _} ->
        {:ok, Repo.get_by!(BookingEntitlement, source_reference: reference)}

      {:error, changeset} ->
        Ysc.Logging.error("Failed to grant membership free night",
          user_id: user.id,
          source: source,
          extra: %{errors: inspect(changeset.errors)}
        )

        :not_eligible
    end
  end

  # A year to use it, through the end of that day at the cabin.
  defp expires_at do
    today()
    |> Date.shift(year: 1)
    |> DateTime.new!(~T[23:59:59], @timezone)
    |> DateTime.shift_zone!("Etc/UTC")
  end

  defp today do
    DateTime.utc_now()
    |> DateTime.shift_zone!(@timezone)
    |> DateTime.to_date()
  end

  defp internal_note(@signup_source), do: "Membership perk: first payment"
  defp internal_note(@renewal_source), do: "Membership perk: automatic renewal"

  @doc false
  def ci_query_explain_query do
    restorable_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      Ysc.Ci.QueryExplain.Fixtures.now()
    )
  end

  @doc false
  def ci_query_explain_due_for_reminder_query do
    due_for_reminder_query(Ysc.Ci.QueryExplain.Fixtures.now())
  end
end
