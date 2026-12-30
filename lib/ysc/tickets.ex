defmodule Ysc.Tickets do
  @moduledoc """
  The Tickets context for managing ticket orders and individual tickets.

  This module provides utilities for:
  - Creating ticket orders with multiple tickets
  - Validating booking capacity and preventing overbooking
  - Processing payments with Stripe integration
  - Managing 5-minute payment timeouts
  - Handling ticket order lifecycle
  """

  import Ecto.Query, warn: false
  alias Ysc.Repo
  alias Ysc.MoneyHelper
  alias Ysc.Events

  alias Ysc.Tickets.TicketOrder
  alias Ysc.Tickets.BookingLocker
  alias Ysc.Tickets.AdminGrants
  alias Ysc.Tickets.CheckoutCancel
  alias Ysc.Tickets.DonationDisplay
  alias Ysc.Tickets.ReservationDiscount
  alias Ysc.Events.Agenda
  alias Ysc.Events.AgendaItem
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketDetail
  alias Ysc.Events.TicketTier
  alias Ysc.Events.TicketTierHelpers
  alias Ysc.Events.TierAudience
  alias Ysc.Events.MemberOnlyTickets
  alias Ysc.Events.TierPurchaseLimits
  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Accounts
  alias Ysc.Accounts.User
  alias Ysc.Accounts.MembershipCache
  alias Ysc.Ledgers
  alias Ysc.Ledgers.Payment
  alias Ysc.Refunds
  alias Ysc.Media.Image
  alias Ysc.Payments.PaymentMethod
  alias Ysc.Tickets.PricePaid
  alias Ysc.Waitlist
  alias Ysc.Waitlist.Offer

  @payment_timeout_minutes 5

  # Finding 99 / 102: pending ticket rows must be bounded on every checkout
  # path that inserts them (door sale, web, guest). Caps match merch's
  # per-line max of 25 and a generous group purchase. Donation amounts are
  # cents, not ticket counts, and are excluded.
  @max_checkout_quantity_per_tier 25
  @max_checkout_tickets 50

  # Two-arg advisory lock namespace so ticket checkout serialization cannot
  # collide with merch (`8_233_202`) or unrelated app locks.
  @checkout_advisory_lock_namespace 8_233_203

  @doc "Per-tier admission quantity cap for web, guest, and door-sale checkout."
  def max_checkout_quantity_per_tier, do: @max_checkout_quantity_per_tier

  @doc "Total admission ticket cap across tiers for one checkout order."
  def max_checkout_tickets, do: @max_checkout_tickets

  @doc "Per-tier quantity cap for door-sale (`bypass_guards`) ticket orders."
  def max_door_sale_quantity_per_tier, do: max_checkout_quantity_per_tier()

  @doc "Total ticket cap across tiers for door-sale (`bypass_guards`) orders."
  def max_door_sale_tickets, do: max_checkout_tickets()

  ## Ticket Order Management

  @doc """
  Creates a new ticket order with multiple tickets.

  This function:
  - Validates user membership
  - Cancels older pending orders for the user (keeps newest session)
  - Uses atomic booking to prevent overbooking
  - Creates tickets with pending status
  - Schedules timeout cleanup

  Concurrent checkouts for the same user/event (two tabs both clicking
  proceed-to-checkout before either insert) are serialized with a per-user/
  event advisory lock so both cannot mint payable pending orders.

  ## Parameters:
  - `user_id`: The user purchasing tickets
  - `event_id`: The event being purchased for
  - `ticket_selections`: Map of ticket_tier_id => quantity

  ## Returns:
  - `{:ok, %TicketOrder{}}` on success, with `:tickets` (each carrying
    `:ticket_tier`) and `:user` loaded from `atomic_booking/4`
  - `{:error, changeset}` on validation failure
  - `{:error, :overbooked}` if event or tier capacity exceeded
  - `{:error, :event_capacity_exceeded}` if event's global max_attendees limit would be exceeded
  - `{:error, :event_not_available}` if event is not available for purchase
  - `{:error, :membership_required}` if user doesn't have active membership
  - `{:error, :member_only_not_eligible}` if the selection includes member-only tiers the buyer's plan can't purchase
  - `{:error, :member_only_limit_exceeded}` if the selection exceeds the buyer's per-event member-only ticket limit
  - `{:error, :tier_purchase_limit_exceeded}` if the selection (plus tickets already held) exceeds a tier's per-buyer limit (`max_per_buyer`)
  - `{:error, :checkout_payment_in_progress}` when another pending checkout has in-flight payment
  - `{:error, :ticket_quantity_exceeds_limit}` when a non-donation quantity
    exceeds `max_checkout_quantity_per_tier/0` or the order exceeds
    `max_checkout_tickets/0` (Finding 99 / 102)

  ## Options

    * `:bypass_guards` - passed straight through to
      `Ysc.Tickets.BookingLocker.atomic_booking/4` — see its doc for what
      this relaxes and why (the admin/volunteer mobile app's door sales).
      Membership and member-only-tier eligibility are unaffected regardless
      of this option. Admission quantity is still capped (Finding 99 / 102).
    * `:user` - `%User{}` already loaded for `user_id`. Skips the membership
      lookup when the struct is the same user; subscriptions are preloaded
      only if membership still needs them.
    * `:event` - `%Event{}` already loaded for `event_id`. Forwarded to
      `atomic_booking/4` so checkout does not SELECT the event again.
    * `:tiers` - ticket tier structs already loaded for the selection. Skips
      the member-only attribute query when every selected id is present, and
      is forwarded to `atomic_booking/4` so checkout does not SELECT tiers
      again. Pass rows loaded in the same request (door sale).
  """
  def create_ticket_order(user_id, event_id, ticket_selections, opts \\ []) do
    require Ysc.Logging

    Ysc.Logging.info("Creating ticket order",
      user_id: user_id,
      event_id: event_id,
      ticket_selections: ticket_selections
    )

    ticket_tiers = selection_tier_attrs(ticket_selections, opts)

    case membership_user(user_id, ticket_tiers, opts) do
      {:ok, user} ->
        with :ok <-
               validate_checkout_quantities(ticket_selections, ticket_tiers),
             :ok <-
               validate_member_only_selection(
                 user,
                 event_id,
                 ticket_selections,
                 ticket_tiers
               ),
             :ok <-
               validate_tier_purchase_limits(
                 user,
                 event_id,
                 ticket_selections,
                 ticket_tiers
               ),
             {:ok, ticket_order} <-
               create_ticket_order_locked(
                 user_id,
                 event_id,
                 ticket_selections,
                 Keyword.merge(
                   Keyword.take(opts, [:bypass_guards, :event, :tiers]),
                   user: user
                 )
               ) do
          announce_order_created(ticket_order)
          {:ok, ticket_order}
        end

      error ->
        require Ysc.Logging

        Ysc.Logging.warning("Failed to create ticket order",
          user_id: user_id,
          event_id: event_id,
          ticket_selections: ticket_selections,
          error: error
        )

        error
    end
  end

  defp announce_order_created(ticket_order) do
    # Emit telemetry event for ticket order creation
    ticket_count =
      if Ecto.assoc_loaded?(ticket_order.tickets) do
        length(ticket_order.tickets)
      else
        0
      end

    :telemetry.execute(
      [:ysc, :tickets, :order_created],
      %{count: 1},
      %{
        ticket_order_id: ticket_order.id,
        event_id: ticket_order.event_id,
        user_id: ticket_order.user_id,
        total_amount: Money.to_decimal(ticket_order.total_amount),
        ticket_count: ticket_count
      }
    )

    # Broadcast ticket availability update to all users viewing this event
    broadcast_ticket_availability_update(ticket_order.event_id)
  end

  @doc """
  Starts buying the tickets in a waitlist offer.

  `selections` is `%{tier_id => quantity}` for exactly the number of tickets
  offered, using types from `Ysc.Waitlist.list_types/2`. It is ignored when the
  offer is already in checkout: that order is returned, so opening the offer in
  a second tab continues the same purchase.

  Errors are those of `create_ticket_order/4`, plus `:invalid_ticket_types`, and
  `:offer_ended` when the offer is over or a ticket in it is no longer available.
  """
  def create_waitlist_ticket_order(%User{} = user, offer_id, selections) do
    with %Offer{} = offer <- Repo.get(Offer, offer_id),
         true <- offer.user_id == user.id,
         {:ok, user} <- check_loaded_membership(user) do
      case resumable_waitlist_order(offer) do
        %TicketOrder{} = order -> {:ok, order}
        nil -> start_waitlist_order(user, offer, selections)
      end
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :offer_ended}
    end
  end

  defp resumable_waitlist_order(%Offer{checkout_order_id: nil}), do: nil

  defp resumable_waitlist_order(%Offer{checkout_order_id: order_id}) do
    case get_ticket_order_for_checkout(order_id) do
      %TicketOrder{status: :pending} = order ->
        if ticket_order_expired?(order), do: nil, else: order

      _ ->
        nil
    end
  end

  # Same locking and clean-up of older carts as `create_ticket_order_locked/4`.
  defp start_waitlist_order(user, offer, selections) do
    result =
      Repo.transaction(fn ->
        lock_buyer_event_ticket_checkout!(offer.event_id, user.id, user.email)

        with {:ok, types} <- waitlist_types(user, offer, selections),
             :ok <- prepare_new_checkout_session(user.id, offer.event_id) do
          {:created, Waitlist.Checkout.create_order!(user, offer, types)}
        else
          # Has to commit, like in `create_ticket_order_locked/4`.
          {:error, :checkout_payment_in_progress} ->
            {:blocked, :checkout_payment_in_progress}

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, {:created, order}} ->
        announce_order_created(order)
        {:ok, order}

      {:ok, {:blocked, reason}} ->
        broadcast_after_blocked_checkout(offer.event_id)
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The chosen types as `[{tier, quantity}]`, once they check out.
  defp waitlist_types(user, offer, selections) do
    tiers = Waitlist.list_types(user, Waitlist.get_event(offer.event_id))

    types =
      for tier <- tiers,
          quantity = Map.get(selections, tier.id, 0),
          quantity > 0,
          do: {tier, quantity}

    if map_size(Map.drop(selections, Enum.map(tiers, & &1.id))) == 0 and
         Enum.sum(Map.values(selections)) == offer.quantity do
      with :ok <-
             validate_waitlist_selection(
               user,
               offer.event_id,
               selections,
               tiers
             ),
           do: {:ok, types}
    else
      {:error, :invalid_ticket_types}
    end
  end

  @doc """
  Checks what one person may buy, for `%{tier_id => quantity}` on the waitlist.
  Capacity does not apply there. Closed sale windows still do: `list_types/2`
  is the allowlist, so an ended early-bird cannot be selected (Finding 112).

  Returns `:ok` or one of `create_ticket_order/4`'s errors.
  """
  def validate_waitlist_selection(user, event_id, selections, tiers) do
    tiers = selection_tier_attrs(selections, tiers: tiers)

    with :ok <- validate_checkout_quantities(selections, tiers),
         :ok <-
           validate_member_only_selection(user, event_id, selections, tiers) do
      validate_tier_purchase_limits(user, event_id, selections, tiers)
    end
  end

  @doc """
  How many tickets of each given type this buyer may still add on the waitlist,
  capped at the checkout per-tier limit.

  One owned-ticket query (when any type has `max_per_buyer`) and one
  member-only count (when a Single member is looking at a member-only type),
  instead of probing each quantity through `validate_waitlist_selection/4`.
  Types they cannot buy have remaining `0`.
  """
  def waitlist_remaining(user, event_id, tiers) do
    {rows, _allowance} =
      waitlist_remaining_with_allowance(user, event_id, tiers)

    rows
  end

  @doc """
  Like `waitlist_remaining/3`, plus the member-only tickets this buyer may
  still add in all: `:unlimited`, or a number.

  The plan's per-event limit is shared by every member-only type, so adding up
  what is left per type counts it more than once.
  """
  def waitlist_remaining_with_allowance(_user, _event_id, []),
    do: {[], :unlimited}

  def waitlist_remaining_with_allowance(user, event_id, tiers)
      when is_list(tiers) do
    cap = max_checkout_quantity_per_tier()
    owned_by_tier = waitlist_owned_by_tier(user, event_id, tiers)
    member_only = waitlist_member_only_remaining(user, event_id, tiers)

    rows =
      Enum.map(tiers, fn tier ->
        {tier, waitlist_tier_remaining(tier, owned_by_tier, member_only, cap)}
      end)

    allowance =
      case member_only do
        {:unlimited, _owned} -> :unlimited
        {limit, owned} -> max(limit - owned, 0)
      end

    {rows, allowance}
  end

  @doc """
  Like `waitlist_remaining_with_allowance/3` for many buyers at once.

  One owned-ticket query (when any type has `max_per_buyer`), one member-only
  COUNT grouped by user (when a Single member is looking at a member-only type),
  and one membership batch. The waitlist allocator uses this so it does not
  re-list tiers or invalidate the membership cache per waiter.

  Returns `%{user_id => %{rows, allowance, member?}}`.
  """
  def waitlist_remaining_for_users([], _event_id, _tiers), do: %{}

  def waitlist_remaining_for_users(users, event_id, tiers)
      when is_list(users) and is_list(tiers) do
    cap = max_checkout_quantity_per_tier()
    memberships = MembershipCache.batch_membership_data_for_users(users)
    owned_by_user = waitlist_owned_by_users(users, event_id, tiers)

    member_only_owned =
      waitlist_member_only_owned_by_users(users, event_id, tiers, memberships)

    Map.new(users, fn user ->
      {membership, plan_type} = Map.fetch!(memberships, user.id)
      owned_by_tier = Map.get(owned_by_user, user.id, %{})

      member_only =
        waitlist_member_only_from_plan(
          plan_type,
          Map.get(member_only_owned, user.id, 0),
          tiers
        )

      rows =
        Enum.map(tiers, fn tier ->
          {tier, waitlist_tier_remaining(tier, owned_by_tier, member_only, cap)}
        end)

      allowance =
        case member_only do
          {:unlimited, _owned} -> :unlimited
          {limit, owned} -> max(limit - owned, 0)
        end

      {user.id,
       %{
         rows: rows,
         allowance: allowance,
         member?: not is_nil(membership)
       }}
    end)
  end

  defp waitlist_owned_by_tier(user, event_id, tiers) do
    limited_ids = TierPurchaseLimits.limited_tier_ids(tiers)

    if limited_ids == [] do
      %{}
    else
      owned_tickets_by_tier(user.id, event_id, limited_ids, email: user.email)
    end
  end

  defp waitlist_member_only_remaining(user, event_id, tiers) do
    if MemberOnlyTickets.any_member_only?(tiers) do
      limit =
        MemberOnlyTickets.event_limit(
          MembershipCache.get_membership_plan_type(user)
        )

      owned =
        if needs_owned_member_only_count?(limit) do
          count_owned_member_only_tickets(user.id, event_id)
        else
          0
        end

      {limit, owned}
    else
      {:unlimited, 0}
    end
  end

  defp waitlist_owned_by_users(_users, _event_id, []), do: %{}

  defp waitlist_owned_by_users(users, event_id, tiers) do
    limited_ids = TierPurchaseLimits.limited_tier_ids(tiers)

    if limited_ids == [] do
      %{}
    else
      owned_tickets_by_tier_for_users(users, event_id, limited_ids)
    end
  end

  defp waitlist_member_only_owned_by_users(_users, _event_id, [], _memberships),
    do: %{}

  defp waitlist_member_only_owned_by_users(users, event_id, tiers, memberships) do
    if MemberOnlyTickets.any_member_only?(tiers) do
      user_ids =
        users
        |> Enum.filter(fn user ->
          {_membership, plan_type} = Map.fetch!(memberships, user.id)

          needs_owned_member_only_count?(
            MemberOnlyTickets.event_limit(plan_type)
          )
        end)
        |> Enum.map(& &1.id)

      owned_member_only_tickets_counts(user_ids, event_id)
    else
      %{}
    end
  end

  defp waitlist_member_only_from_plan(plan_type, owned, tiers) do
    if MemberOnlyTickets.any_member_only?(tiers) do
      limit = MemberOnlyTickets.event_limit(plan_type)

      owned = if needs_owned_member_only_count?(limit), do: owned, else: 0

      {limit, owned}
    else
      {:unlimited, 0}
    end
  end

  defp waitlist_tier_remaining(tier, owned_by_tier, member_only, cap) do
    purchase =
      case TierPurchaseLimits.limit(tier) do
        nil -> cap
        n -> max(n - Map.get(owned_by_tier, tier.id, 0), 0)
      end

    member =
      if MemberOnlyTickets.member_only?(tier) do
        case member_only do
          {:unlimited, _} -> cap
          {n, owned} when is_integer(n) -> max(n - owned, 0)
        end
      else
        cap
      end

    cap |> min(purchase) |> min(member)
  end

  # Serialize prepare → atomic_booking per user/event. Without this, two
  # LiveView processes that both pass prepare_new_checkout_session (no pending
  # yet) both insert — two confirmable PaymentIntents for the same event.
  #
  # When prepare fulfills a succeeded abandoned PI, it returns
  # `:checkout_payment_in_progress`. That path must *commit* the transaction
  # (so the fulfill sticks) rather than `Repo.rollback/1`, which would undo
  # the completion and leave a captured charge on a pending cart.
  defp create_ticket_order_locked(
         user_id,
         event_id,
         ticket_selections,
         booking_opts
       ) do
    case Repo.transaction(fn ->
           user = Keyword.fetch!(booking_opts, :user)

           # Finding 103: lock the member row and the canonical mailbox so a
           # guest checkout on the same address cannot race past max_per_buyer.
           lock_buyer_event_ticket_checkout!(event_id, user_id, user.email)

           # Re-check max_per_buyer under the lock. The pre-lock validate in
           # create_ticket_order/4 can race a cash door grant that confirms
           # tickets without sharing this lock (#1856 leftover).
           ticket_tiers = selection_tier_attrs(ticket_selections, booking_opts)

           case validate_tier_purchase_limits(
                  user,
                  event_id,
                  ticket_selections,
                  ticket_tiers
                ) do
             :ok ->
               case prepare_new_checkout_session(user_id, event_id) do
                 :ok ->
                   case BookingLocker.atomic_booking(
                          user_id,
                          event_id,
                          ticket_selections,
                          booking_opts
                        ) do
                     {:ok, ticket_order} -> {:created, ticket_order}
                     {:error, reason} -> Repo.rollback(reason)
                   end

                 # Fulfill-during-cleanup must commit: rollback would un-complete
                 # the tickets and leave a captured charge on a pending cart.
                 {:error, :checkout_payment_in_progress} ->
                   {:blocked, :checkout_payment_in_progress}
               end

             {:error, reason} ->
               Repo.rollback(reason)
           end
         end) do
      {:ok, {:created, ticket_order}} ->
        {:ok, ticket_order}

      {:ok, {:blocked, reason}} ->
        # A fulfillment in there signalled before its commit, so a reader may
        # have cached the old counts since. Signal again now it is visible.
        broadcast_after_blocked_checkout(event_id)
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Serializes ticket checkout and offline cash/check door grants for one
  `(user_id, event_id)` pair via a transaction-scoped advisory lock.

  Must be called inside an open `Repo.transaction/1`. Used by
  `create_ticket_order/4` and by `Ysc.Tickets.AdminGrants` when recording an
  in-person sale so max_per_buyer cannot be exceeded across cash+online tabs.
  """
  def lock_user_event_ticket_checkout!(user_id, event_id) do
    Repo.query!("SELECT pg_advisory_xact_lock($1, $2)", [
      @checkout_advisory_lock_namespace,
      :erlang.phash2({user_id, event_id}, 2_147_483_647)
    ])
  end

  @doc """
  Serializes member checkout, guest checkout, and cash door grants that share
  a mailbox (Finding 103).

  Always lock `user_id` first when present, then the canonical guest-email
  key, so member and guest paths take the same locks in the same order.
  """
  def lock_buyer_event_ticket_checkout!(event_id, user_id, email) do
    if user_id do
      lock_user_event_ticket_checkout!(user_id, event_id)
    end

    case email do
      email when is_binary(email) and email != "" ->
        lock_user_event_ticket_checkout!(
          {:guest, Ysc.Accounts.Email.normalize(email)},
          event_id
        )

      _ ->
        :ok
    end
  end

  @doc """
  Grants confirmed tickets to a member immediately (admin migration / complimentary).

  Creates a completed $0 ticket order without checkout. See `Ysc.Tickets.AdminGrants` for details.

  ## Options

    * `:skip_capacity` - when true, bypass tier and event capacity checks only
    * `:skip_sale_guards` - when true, bypass publish state, event date, and tier sale window checks (for legacy migration)
    * `:skip_email` - when true, do not send the ticket confirmation email
    * `:admin_grant_notes` - optional audit note (e.g. legacy order reference)
    * `:payment_channel` - optional `"cash"` | `"check"` | `"other"` for an in-person sale recorded outside Stripe
    * `:offline_amount_collected` - optional `Money` the seller physically collected (order total stays $0)
    * `:enforce_max_per_buyer` - when true (also implied by `:payment_channel`),
      re-check `max_per_buyer` under the shared checkout advisory lock so a
      cash door sale cannot race an online checkout past the limit
    * `:user` / `:event` / `:tiers` - preloaded structs matching the ids; skips
      the corresponding Repo lookups in `AdminGrants`

  ## Returns

    * `{:ok, %TicketOrder{}}` with tickets preloaded
    * `{:error, reason}` or `{:error, %Ecto.Changeset{}}`
  """
  def grant_admin_tickets(
        granted_by_id,
        user_id,
        event_id,
        ticket_selections,
        opts \\ []
      ) do
    skip_email? = Keyword.get(opts, :skip_email, false)

    case AdminGrants.grant_admin_tickets(
           granted_by_id,
           user_id,
           event_id,
           ticket_selections,
           opts
         ) do
      {:ok, ticket_order} ->
        broadcast_ticket_availability_update(event_id)

        if !skip_email? do
          send_ticket_confirmation_email(ticket_order)
        end

        {:ok, ticket_order}

      error ->
        error
    end
  end

  @doc """
  Gets a ticket order by ID with preloaded tickets.

  Fat load for cancel/resume. Payment fulfillment uses
  `get_ticket_order_for_checkout/1` via `ensure_ticket_order_for_payment/1`.
  Purchase and refund emails should use `get_ticket_order_for_email/1`.
  """
  def get_ticket_order(id) do
    TicketOrder
    |> where([to], to.id == ^id)
    |> preload([
      :user,
      event: [agendas: :agenda_items],
      payment: :payment_method,
      tickets: :ticket_tier
    ])
    |> Repo.one()
  end

  @doc """
  Loads a ticket order for purchase-confirmation and refund emails.

  Struct-selects purchaser identity, event card copy, slim agendas/items,
  payment display fields, and ticket/tier line items. Omits event body HTML
  (`raw_details` / `rendered_details`), QuickBooks payment JSON, purchaser
  secrets, and unused grant/cancel copy.
  """
  def get_ticket_order_for_email(id) do
    id
    |> ticket_order_for_email_query()
    |> Repo.one()
  end

  # Confirmation/refund MJML: greeting, event card, agenda table, payment
  # method line, and per-tier totals. Skip cover images, attendee answers,
  # hashed_password, and QuickBooks blobs.
  @email_ticket_order_fields [
    :id,
    :status,
    :reference_id,
    :total_amount,
    :discount_amount,
    :completed_at,
    :payment_channel,
    :payment_intent_id,
    :offline_amount_collected,
    :granted_by_id,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name,
    :event_id,
    :payment_id
  ]
  @email_user_fields [:id, :email, :first_name, :last_name]
  @email_event_fields [
    :id,
    :title,
    :description,
    :start_date,
    :start_time,
    :location_name,
    :address,
    :age_restriction,
    :waitlist_enabled
  ]
  @email_agenda_fields [:id, :event_id, :title, :position]
  @email_agenda_item_fields [
    :id,
    :agenda_id,
    :title,
    :description,
    :start_time,
    :end_time,
    :position
  ]
  @email_payment_fields [
    :id,
    :reference_id,
    :external_payment_id,
    :payment_date,
    :amount,
    :status,
    :payment_method_id
  ]
  @email_payment_method_fields [
    :id,
    :type,
    :display_brand,
    :last_four,
    :bank_name
  ]
  @email_ticket_fields [
    :id,
    :status,
    :reference_id,
    :ticket_tier_id,
    :ticket_order_id,
    :discount_amount,
    :full_price,
    :price_paid
  ]
  @email_ticket_tier_fields [:id, :name, :type, :price]
  @email_registration_fields [:id, :ticket_id, :first_name, :last_name, :email]

  defp ticket_order_for_email_query(order_id) do
    user_query = from(u in User, select: struct(u, ^@email_user_fields))

    agenda_item_query =
      from(ai in AgendaItem,
        select: struct(ai, ^@email_agenda_item_fields),
        order_by: [asc: ai.position]
      )

    agenda_query =
      from(a in Agenda,
        select: struct(a, ^@email_agenda_fields),
        order_by: [asc: a.position],
        preload: [agenda_items: ^agenda_item_query]
      )

    event_query =
      from(e in Event,
        select: struct(e, ^@email_event_fields),
        preload: [agendas: ^agenda_query]
      )

    payment_method_query =
      from(pm in PaymentMethod,
        select: struct(pm, ^@email_payment_method_fields)
      )

    payment_query =
      from(p in Payment,
        select: struct(p, ^@email_payment_fields),
        preload: [payment_method: ^payment_method_query]
      )

    tier_query =
      from(tt in TicketTier, select: struct(tt, ^@email_ticket_tier_fields))

    registration_query =
      from(td in TicketDetail,
        select: struct(td, ^@email_registration_fields)
      )

    ticket_query =
      from(t in Ticket,
        select: struct(t, ^@email_ticket_fields),
        order_by: [asc: t.inserted_at, asc: t.id],
        preload: [ticket_tier: ^tier_query, registration: ^registration_query]
      )

    from(to in TicketOrder,
      where: to.id == ^order_id,
      select: struct(to, ^@email_ticket_order_fields),
      preload: [
        user: ^user_query,
        event: ^event_query,
        payment: ^payment_query,
        tickets: ^ticket_query
      ]
    )
  end

  defp ticket_order_ready_for_email?(%TicketOrder{} = ticket_order) do
    Ecto.assoc_loaded?(ticket_order.user) and
      Ecto.assoc_loaded?(ticket_order.event) and
      Ecto.assoc_loaded?(ticket_order.event.agendas) and
      Ecto.assoc_loaded?(ticket_order.payment) and
      Ecto.assoc_loaded?(ticket_order.tickets) and
      ticket_order.tickets != [] and
      Enum.all?(
        ticket_order.tickets,
        &(Ecto.assoc_loaded?(&1.ticket_tier) and
            Ecto.assoc_loaded?(&1.registration))
      )
  end

  defp ensure_ticket_order_for_email(%TicketOrder{} = ticket_order) do
    if ticket_order_ready_for_email?(ticket_order) do
      ticket_order
    else
      get_ticket_order_for_email(ticket_order.id) || ticket_order
    end
  end

  @doc """
  Gets a ticket order for checkout UI (payment modal, registration).

  Lighter than `get_ticket_order/1` — no event, agendas, or payment. Tiers
  keep `attendee_questions` for checkout cards; skip description and the
  sale window. Purchaser skips `hashed_password` and board copy.
  """
  def get_ticket_order_for_checkout(id) do
    id
    |> ticket_order_for_checkout_query()
    |> Repo.one()
  end

  @doc """
  Gets a ticket order for checkout for a specific user (authorization + light preload).
  """
  def get_user_ticket_order_for_checkout(user_id, order_id) do
    order_id
    |> ticket_order_for_checkout_query()
    |> where([to], to.user_id == ^user_id)
    |> Repo.one()
  end

  # Checkout UI + Stripe PI: order identity/pricing, ticket cards, and
  # attendee-question collection. Omits grant notes, cancellation copy,
  # event body HTML (not preloaded), and purchaser hashed_password.
  @checkout_ticket_order_fields [
    :id,
    :status,
    :reference_id,
    :total_amount,
    :discount_amount,
    :payment_intent_id,
    :expires_at,
    :completed_at,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name,
    :event_id,
    :payment_id,
    :waitlist_offer_id
  ]
  @checkout_ticket_fields [
    :id,
    :status,
    :reference_id,
    :ticket_tier_id,
    :ticket_order_id,
    :user_id,
    :event_id,
    :discount_amount,
    :full_price,
    :price_paid
  ]
  @checkout_ticket_tier_fields [
    :id,
    :name,
    :type,
    :price,
    :requires_registration,
    :attendee_questions
  ]
  @checkout_user_fields [
    :id,
    :email,
    :first_name,
    :last_name,
    :stripe_id
  ]

  defp ticket_order_for_checkout_query(order_id) do
    user_query =
      from(u in User, select: struct(u, ^@checkout_user_fields))

    tier_query =
      from(tt in TicketTier, select: struct(tt, ^@checkout_ticket_tier_fields))

    ticket_query =
      from(t in Ticket,
        select: struct(t, ^@checkout_ticket_fields),
        preload: [ticket_tier: ^tier_query]
      )

    from(to in TicketOrder,
      where: to.id == ^order_id,
      select: struct(to, ^@checkout_ticket_order_fields),
      preload: [user: ^user_query, tickets: ^ticket_query]
    )
  end

  @doc """
  Gets a ticket order by payment ID with the associations the treasurer
  refund modal actually renders.

  Tickets are id/status/reference + tier name/type/price. Skip the member
  row (`hashed_password`) and event body HTML (`raw_details` /
  `rendered_details`) — the checkboxes never show them. Refund amount
  calculation re-fetches tickets via `order_tickets_for_refund_query/1`.
  """
  def get_ticket_order_by_payment_id(payment_id) do
    payment_id
    |> ticket_order_by_payment_id_query()
    |> Repo.one()
  end

  @doc """
  The order's cancelled tickets (the ones a refund released), most recently
  changed first, with their tier name/type. Order confirmation only lists
  `reference_id` and the tier name; skip description, attendee questions,
  and other unused tier columns.
  """
  def list_cancelled_tickets_for_order(ticket_order_id) do
    ticket_order_id
    |> cancelled_tickets_for_order_query()
    |> Repo.all()
  end

  # Confirmation refunded-ticket lines: id/status/reference + tier name/type
  # (donation vs event). Skip description, sale window, and attendee questions.
  @confirmation_cancelled_ticket_fields [
    :id,
    :status,
    :reference_id,
    :ticket_tier_id,
    :ticket_order_id,
    :updated_at
  ]
  @confirmation_cancelled_ticket_tier_fields [:id, :name, :type]

  defp cancelled_tickets_for_order_query(ticket_order_id) do
    tier_query =
      from(tt in TicketTier,
        select: struct(tt, ^@confirmation_cancelled_ticket_tier_fields)
      )

    from(t in Ticket,
      where: t.ticket_order_id == ^ticket_order_id,
      where: t.status == :cancelled,
      select: struct(t, ^@confirmation_cancelled_ticket_fields),
      preload: [ticket_tier: ^tier_query],
      order_by: [desc: t.updated_at]
    )
  end

  @doc false
  def ci_query_explain_cancelled_tickets_for_order_query do
    cancelled_tickets_for_order_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_tickets_confirmed_stats_query do
    tickets_confirmed_stats_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc """
  Gets the completed ticket order paid by `payment_id`, or `nil`.

  Used when a refund releases the tickets: only a `:completed` order is
  still holding them.
  """
  def get_completed_ticket_order_by_payment_id(payment_id) do
    Repo.one(
      from o in TicketOrder,
        where: o.payment_id == ^payment_id,
        where: o.status == :completed,
        limit: 1
    )
  end

  # Refund modal: order identity + ticket checkboxes. Omits event HTML and
  # the purchaser row.
  @admin_refund_ticket_order_fields [
    :id,
    :status,
    :total_amount,
    :payment_id,
    :event_id,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name,
    :reference_id
  ]
  @admin_refund_ticket_fields [
    :id,
    :status,
    :reference_id,
    :ticket_tier_id,
    :ticket_order_id,
    :discount_amount,
    :full_price,
    :price_paid
  ]
  @admin_refund_ticket_tier_fields [:id, :name, :type, :price]

  defp ticket_order_by_payment_id_query(payment_id) do
    tier_query =
      from(tt in TicketTier,
        select: struct(tt, ^@admin_refund_ticket_tier_fields)
      )

    ticket_query =
      from(t in Ticket,
        select: struct(t, ^@admin_refund_ticket_fields),
        preload: [ticket_tier: ^tier_query]
      )

    from(to in TicketOrder,
      where: to.payment_id == ^payment_id,
      limit: 1,
      select: struct(to, ^@admin_refund_ticket_order_fields),
      preload: [tickets: ^ticket_query]
    )
  end

  def get_ticket_order_by_reference(reference_id) do
    TicketOrder
    |> where([to], to.reference_id == ^reference_id)
    |> preload([
      :user,
      :event,
      payment: :payment_method,
      tickets: :ticket_tier
    ])
    |> Repo.one()
  end

  @doc """
  Gets a ticket order by ID for a specific user with preloaded tickets.

  This function filters by user_id to ensure users can only access their own ticket orders.
  Use this instead of `get_ticket_order/1` for user-facing operations.
  """
  def get_user_ticket_order(user_id, order_id) do
    from(to in TicketOrder,
      where: to.id == ^order_id and to.user_id == ^user_id,
      preload: [
        :user,
        event: [agendas: :agenda_items],
        payment: :payment_method,
        tickets: [:ticket_tier, :registration]
      ]
    )
    |> Repo.one()
  end

  @doc """
  Gets a ticket order for the QR check-in page.

  Struct-selects order identity, event card copy, slim tiers, and
  registration names — not event body HTML, payment, purchaser, agendas,
  or unused tier/registration columns.
  """
  def get_user_ticket_order_for_qr(user_id, order_id) do
    user_id
    |> ticket_order_for_qr_query(order_id)
    |> Repo.one()
  end

  # Member QR page: event title/when/where, ticket cards, and holder names.
  # Skip event HTML, payment, grant notes, and tier description / questions.
  @qr_ticket_order_fields [
    :id,
    :reference_id,
    :status,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name,
    :event_id
  ]
  @qr_event_fields [
    :id,
    :title,
    :start_date,
    :start_time,
    :end_date,
    :end_time,
    :location_name,
    :address
  ]
  @qr_ticket_fields [
    :id,
    :reference_id,
    :status,
    :ticket_tier_id,
    :ticket_order_id,
    :user_id
  ]
  @qr_ticket_tier_fields [:id, :name, :type]
  @qr_registration_fields [:id, :ticket_id, :first_name, :last_name]

  @doc """
  Resolves a verified `Ysc.Tickets.AccessToken` payload to the order the
  sign-in-free ticket page shows.

  Returns the same shape as `get_user_ticket_order_for_qr/2`, with `tickets`
  narrowed to the ones the token covers, or `nil` when nothing matches.

  Guest `{:tickets, ids}` payloads resolve in one `ticket_orders` round-trip
  (order id via subquery) and preload only those tickets — not a separate
  order-id lookup followed by every sibling on the order.
  """
  def get_ticket_order_for_access({:order, order_id}) do
    order_id |> ticket_order_for_qr_query() |> Repo.one()
  end

  def get_ticket_order_for_access({:ticket, ticket_id}),
    do: get_ticket_order_for_access({:tickets, [ticket_id]})

  def get_ticket_order_for_access({:tickets, ticket_ids}) do
    ticket_ids = Enum.uniq(ticket_ids)

    case ticket_ids do
      [] ->
        nil

      _ ->
        ticket_ids
        |> ticket_order_for_access_tickets_query()
        |> Repo.all()
        |> case do
          [%TicketOrder{} = order] -> order
          _ -> nil
        end
    end
  end

  @doc """
  Returns the ticket when it can be used at the door (confirmed and not a
  donation), else `nil`. Slim load for the sign-in-free QR image endpoint.
  Wallet downloads load the ticket themselves and already exclude donations.
  """
  def get_check_in_ticket(ticket_id) do
    tier_query = from(tt in TicketTier, select: struct(tt, [:id, :type]))

    ticket =
      from(t in Ticket,
        where: t.id == ^ticket_id,
        select: struct(t, [:id, :status, :ticket_tier_id]),
        preload: [ticket_tier: ^tier_query]
      )
      |> Repo.one()

    if ticket && TicketTierHelpers.check_in_ticket?(ticket), do: ticket
  end

  @doc false
  def ci_query_explain_ticket_order_for_access_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    ticket_order_for_access_tickets_query([Fixtures.ulid()])
  end

  defp ticket_order_for_qr_query(user_id, order_id) do
    order_id
    |> ticket_order_for_qr_query()
    |> where([to], to.user_id == ^user_id)
  end

  defp ticket_order_for_qr_query(order_id) do
    from(to in TicketOrder,
      where: to.id == ^order_id,
      select: struct(to, ^@qr_ticket_order_fields),
      preload: [
        event: ^qr_event_preload_query(),
        tickets: ^qr_tickets_preload_query()
      ]
    )
  end

  defp ticket_order_for_access_tickets_query(ticket_ids) do
    order_ids_query =
      from(t in Ticket,
        where: t.id in ^ticket_ids,
        distinct: true,
        select: t.ticket_order_id
      )

    from(to in TicketOrder,
      where: to.id in subquery(order_ids_query),
      select: struct(to, ^@qr_ticket_order_fields),
      preload: [
        event: ^qr_event_preload_query(),
        tickets: ^qr_tickets_preload_query(ticket_ids)
      ]
    )
  end

  defp qr_event_preload_query do
    from(e in Event, select: struct(e, ^@qr_event_fields))
  end

  defp qr_tickets_preload_query(ticket_ids \\ nil) do
    tier_query =
      from(tt in TicketTier, select: struct(tt, ^@qr_ticket_tier_fields))

    registration_query =
      from(td in TicketDetail, select: struct(td, ^@qr_registration_fields))

    query =
      from(t in Ticket,
        select: struct(t, ^@qr_ticket_fields),
        preload: [ticket_tier: ^tier_query, registration: ^registration_query]
      )

    case ticket_ids do
      nil -> query
      ids -> from(t in query, where: t.id in ^ids)
    end
  end

  @doc """
  Gets a ticket order for the post-checkout confirmation page.

  Lighter than `get_user_ticket_order/2` — no agendas, purchaser row, event
  body HTML, QuickBooks payment blobs, or image upload payloads. Includes
  cover image, payment method, ticket registrations, and attendee answers
  the confirmation UI renders.
  """
  def get_user_ticket_order_for_confirmation(user_id, order_id) do
    dynamic([to], to.id == ^order_id and to.user_id == ^user_id)
    |> ticket_order_for_confirmation_query()
    |> Repo.one()
  end

  @doc """
  Loads a guest checkout order (one with no account) for the confirmation page.

  The caller must already have proven access, e.g. through a verified
  `Ysc.Tickets.AccessToken`. Orders placed by a member are never returned, so a
  token can't be used to open a member's receipt through the guest page.
  """
  def get_guest_ticket_order_for_confirmation(order_id) do
    dynamic([to], to.id == ^order_id and is_nil(to.user_id))
    |> ticket_order_for_confirmation_query()
    |> Repo.one()
  end

  @confirmation_ticket_order_fields [
    :id,
    :status,
    :reference_id,
    :total_amount,
    :discount_amount,
    :payment_intent_id,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name,
    :event_id,
    :payment_id,
    :payment_channel
  ]
  @confirmation_event_fields [
    :id,
    :title,
    :start_date,
    :start_time,
    :location_name,
    :address,
    :image_id,
    # Whether the buyer can still offer a ticket to the waitlist.
    :state,
    :waitlist_enabled,
    :waitlist_opened_at
  ]
  @confirmation_cover_image_fields [
    :id,
    :title,
    :alt_text,
    :raw_image_path,
    :optimized_image_path,
    :thumbnail_path,
    :blur_hash,
    :width,
    :height
  ]
  @confirmation_payment_fields [
    :id,
    :external_payment_id,
    :amount,
    :status,
    :payment_method_id,
    :user_id
  ]
  @confirmation_payment_method_fields [
    :id,
    :type,
    :display_brand,
    :last_four,
    :bank_name
  ]
  @confirmation_registration_fields [
    :id,
    :ticket_id,
    :first_name,
    :last_name,
    :email,
    :answers
  ]

  defp ticket_order_for_confirmation_query(filter) do
    image_query =
      from(i in Image, select: struct(i, ^@confirmation_cover_image_fields))

    event_query =
      from(e in Event,
        select: struct(e, ^@confirmation_event_fields),
        preload: [cover_image: ^image_query]
      )

    payment_method_query =
      from(pm in PaymentMethod,
        select: struct(pm, ^@confirmation_payment_method_fields)
      )

    payment_query =
      from(p in Payment,
        select: struct(p, ^@confirmation_payment_fields),
        preload: [payment_method: ^payment_method_query]
      )

    tier_query =
      from(tt in TicketTier, select: struct(tt, ^@checkout_ticket_tier_fields))

    registration_query =
      from(td in TicketDetail,
        select: struct(td, ^@confirmation_registration_fields)
      )

    ticket_query =
      from(t in Ticket,
        select: struct(t, ^@checkout_ticket_fields),
        preload: [ticket_tier: ^tier_query, registration: ^registration_query]
      )

    from(to in TicketOrder,
      where: ^filter,
      select: struct(to, ^@confirmation_ticket_order_fields),
      preload: [
        event: ^event_query,
        payment: ^payment_query,
        tickets: ^ticket_query
      ]
    )
  end

  @doc """
  Returns `event_id` when the user owns the ticket order, otherwise `nil`.

  Use for redirect/authorization checks that do not need full order preloads.
  """
  def get_user_ticket_order_event_id(user_id, order_id) do
    from(to in TicketOrder,
      where: to.id == ^order_id and to.user_id == ^user_id,
      select: to.event_id
    )
    |> Repo.one()
  end

  @doc """
  Gets a ticket order by payment ID for a specific user with preloaded associations.

  This function filters by user_id to ensure users can only access their own ticket orders.
  Use this instead of `get_ticket_order_by_payment_id/1` for user-facing operations.
  """
  def get_user_ticket_order_by_payment_id(user_id, payment_id) do
    from(to in TicketOrder,
      where: to.payment_id == ^payment_id and to.user_id == ^user_id,
      limit: 1,
      preload: [:user, event: [], tickets: :ticket_tier]
    )
    |> Repo.one()
  end

  @doc """
  Gets a ticket order by reference ID for a specific user with preloaded associations.

  This function filters by user_id to ensure users can only access their own ticket orders.
  Use this instead of `get_ticket_order_by_reference/1` for user-facing operations.
  """
  def get_user_ticket_order_by_reference(user_id, reference_id) do
    from(to in TicketOrder,
      where: to.reference_id == ^reference_id and to.user_id == ^user_id,
      preload: [
        :user,
        :event,
        payment: :payment_method,
        tickets: :ticket_tier
      ]
    )
    |> Repo.one()
  end

  @doc """
  Gets all ticket orders for a user.
  """
  def list_user_ticket_orders(user_id) do
    TicketOrder
    |> where([to], to.user_id == ^user_id)
    |> order_by([to], desc: to.inserted_at)
    |> preload([:tickets, :event, tickets: :ticket_tier])
    |> Repo.all()
  end

  # Member "Your Tickets" list: order identity + ticket cards. Omits Stripe
  # payment-intent ids, grant notes, and cancellation copy the page never renders.
  @member_upcoming_order_fields [
    :id,
    :status,
    :reference_id,
    :event_id,
    :expires_at,
    :total_amount
  ]
  @member_upcoming_ticket_fields [
    :id,
    :reference_id,
    :status,
    :ticket_tier_id,
    :ticket_order_id,
    :discount_amount,
    :full_price,
    :price_paid
  ]
  @member_upcoming_ticket_tier_fields [:id, :name, :type, :price]

  # Public event page + QR check-in: ticket identity, order grouping, and
  # member-only counting. Omits payment ids, check-in columns, and tier
  # description / sale-window columns.
  @member_event_ticket_fields [
    :id,
    :reference_id,
    :status,
    :inserted_at,
    :ticket_order_id,
    :ticket_tier_id,
    :user_id,
    :event_id
  ]
  @member_event_ticket_tier_fields [:id, :name, :type, :member_only]
  @member_event_ticket_order_fields [:id, :reference_id, :completed_at]
  @member_event_registration_fields [:id, :ticket_id, :first_name, :last_name]

  @doc """
  Ticket orders for the member "Your Tickets" list: not cancelled, linked to an event,
  and the event is not over yet at `now` (see `Ysc.Events.event_upcoming_dynamic/1`),
  so an event happening today stays listed until it ends.

  This avoids loading the full order history and filtering in application code.
  Results are capped at 50 by default; pass `limit:` to override.
  """
  def list_user_upcoming_ticket_orders(user_id, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    limit = Keyword.get(opts, :limit, 50)

    user_id
    |> list_user_upcoming_ticket_orders_query(now, limit)
    |> Repo.all()
  end

  defp list_user_upcoming_ticket_orders_query(user_id, now, limit) do
    event_query = event_summary_preload_query()

    tier_query =
      from(tt in TicketTier,
        select: struct(tt, ^@member_upcoming_ticket_tier_fields)
      )

    ticket_query =
      from(t in Ticket,
        select: struct(t, ^@member_upcoming_ticket_fields),
        preload: [ticket_tier: ^tier_query]
      )

    from(to in TicketOrder,
      where: to.user_id == ^user_id,
      where: to.status != ^:cancelled,
      join: e in Event,
      as: :event,
      on: e.id == to.event_id,
      where: ^Events.event_upcoming_on_event_dynamic(now),
      order_by: [desc: to.inserted_at],
      limit: ^limit,
      select: struct(to, ^@member_upcoming_order_fields),
      preload: [
        tickets: ^ticket_query,
        event: ^event_query
      ]
    )
  end

  # Memory gallery cards: receipt link + event title/location/date.
  # Omits Stripe ids, grant notes, guest checkout columns, ticket rows,
  # and event body HTML this page never renders.
  @member_past_gallery_order_fields [:id, :reference_id, :event_id]
  @member_past_gallery_event_fields [:id, :title, :location_name, :start_date]

  @doc """
  Completed orders whose event is over at `now`, for the memory gallery (newest events first).
  Mirrors `list_user_upcoming_ticket_orders/2` so an event is in exactly one of the two lists.
  """
  def list_user_past_memory_gallery_ticket_orders(user_id, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    limit = Keyword.get(opts, :limit, 12)

    user_id
    |> list_user_past_memory_gallery_ticket_orders_query(now, limit)
    |> Repo.all()
  end

  defp list_user_past_memory_gallery_ticket_orders_query(user_id, now, limit) do
    event_query =
      from(e in Event, select: struct(e, ^@member_past_gallery_event_fields))

    from(to in TicketOrder,
      where: to.user_id == ^user_id,
      where: to.status == ^:completed,
      join: e in Event,
      as: :event,
      on: e.id == to.event_id,
      where: ^Events.event_past_on_event_dynamic(now),
      order_by: [desc: e.start_date],
      limit: ^limit,
      select: struct(to, ^@member_past_gallery_order_fields),
      preload: [event: ^event_query]
    )
  end

  # Admin user-detail orders table: identity, amount, status, event title/date,
  # and ticket ids for the count column. Omits payment (incl. QuickBooks JSON),
  # grant notes, Stripe payment-intent ids, cancellation copy, event body HTML,
  # and ticket tiers — that page never renders them.
  @admin_user_order_fields [
    :id,
    :status,
    :reference_id,
    :event_id,
    :total_amount,
    :inserted_at,
    :completed_at
  ]
  @admin_user_order_ticket_fields [:id, :ticket_order_id]
  @admin_user_order_event_fields [:id, :title, :start_date]

  @doc """
  Gets paginated ticket orders for a user with Flop.

  Used by the admin user-detail orders table. Keep `get_user_ticket_order/2`
  and `get_ticket_order/1` fat for cancel/resume. Checkout and payment
  fulfillment use `get_ticket_order_for_checkout/1`. Emails use
  `get_ticket_order_for_email/1`.
  """
  def list_user_ticket_orders_paginated(user_id, params) do
    case Flop.validate_and_run(
           list_user_ticket_orders_paginated_query(user_id),
           params,
           for: TicketOrder
         ) do
      {:ok, {orders, meta}} ->
        {:ok, {orders, meta}}

      error ->
        error
    end
  end

  defp list_user_ticket_orders_paginated_query(user_id) do
    event_query =
      from(e in Event, select: struct(e, ^@admin_user_order_event_fields))

    ticket_query =
      from(t in Ticket, select: struct(t, ^@admin_user_order_ticket_fields))

    from(to in TicketOrder,
      where: to.user_id == ^user_id,
      select: struct(to, ^@admin_user_order_fields),
      preload: [event: ^event_query, tickets: ^ticket_query]
    )
  end

  @doc """
  Gets all confirmed tickets for a user for a specific event.

  Used by the QR check-in page. Selects event summary columns (no body HTML),
  slim tiers, order identity, and registration names — not payment or
  check-in columns.
  """
  def list_user_tickets_for_event(user_id, event_id) do
    user_id
    |> list_user_tickets_for_event_query(event_id)
    |> Repo.all()
  end

  defp list_user_tickets_for_event_query(user_id, event_id) do
    event_query = event_summary_preload_query()

    {tier_query, order_query, registration_query} =
      member_event_ticket_preloads()

    from(t in Ticket,
      where:
        t.user_id == ^user_id and t.event_id == ^event_id and
          t.status == :confirmed,
      order_by: [desc: t.inserted_at],
      select: struct(t, ^@member_event_ticket_fields),
      preload: [
        ticket_tier: ^tier_query,
        ticket_order: ^order_query,
        registration: ^registration_query,
        event: ^event_query
      ]
    )
  end

  @doc """
  Tickets for the public event page "Your Tickets" card.

  Returns `{confirmed_tickets, tickets_by_order}` in one tickets SELECT:
  confirmed tickets the viewer holds, plus every ticket on those same orders
  (cancelled siblings for refund / partial-refund badges). Previously the
  LiveView issued a second `WHERE ticket_order_id IN (...)` query after this
  list, doubling ticket/tier/order preloads.
  """
  def list_user_event_tickets_for_page(user_id, event_id) do
    tickets =
      user_id
      |> list_user_event_tickets_for_page_query(event_id)
      |> Repo.all()

    confirmed_tickets =
      Enum.filter(tickets, fn ticket ->
        ticket.user_id == user_id and ticket.status == :confirmed
      end)

    {confirmed_tickets, Enum.group_by(tickets, & &1.ticket_order_id)}
  end

  defp list_user_event_tickets_for_page_query(user_id, event_id) do
    {tier_query, order_query, _registration_query} =
      member_event_ticket_preloads()

    order_ids_query =
      from(t in Ticket,
        where:
          t.user_id == ^user_id and t.event_id == ^event_id and
            t.status == :confirmed and not is_nil(t.ticket_order_id),
        distinct: true,
        select: t.ticket_order_id
      )

    from(t in Ticket,
      where: t.ticket_order_id in subquery(order_ids_query),
      order_by: [desc: t.inserted_at],
      select: struct(t, ^@member_event_ticket_fields),
      preload: [
        ticket_tier: ^tier_query,
        ticket_order: ^order_query
      ]
    )
  end

  defp member_event_ticket_preloads do
    tier_query =
      from(tt in TicketTier,
        select: struct(tt, ^@member_event_ticket_tier_fields)
      )

    order_query =
      from(to in TicketOrder,
        select: struct(to, ^@member_event_ticket_order_fields)
      )

    registration_query =
      from(td in TicketDetail,
        select: struct(td, ^@member_event_registration_fields)
      )

    {tier_query, order_query, registration_query}
  end

  @doc """
  Updates a ticket order's payment intent ID.

  Only pending orders are updated. Deferred checkout (#1532) can create a
  Stripe PaymentIntent after another tab, admin grant, or `create_ticket_order/4`
  has already cancelled this cart. Attaching anyway lets the member pay a
  `:cancelled` order; `process_ticket_order_payment/2` then returns
  `:cannot_complete_order` and `maybe_refund_unfulfilled_ticket_payment/3`
  does not refund (only `:amount_mismatch` on pending/expired carts).
  """
  def update_payment_intent(ticket_order, payment_intent_id)
      when is_binary(payment_intent_id) do
    require Ysc.Logging

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {count, _} =
      from(to in TicketOrder,
        where: to.id == ^ticket_order.id and to.status == :pending
      )
      |> Repo.update_all(
        set: [payment_intent_id: payment_intent_id, updated_at: now]
      )

    if count == 1 do
      {:ok,
       %{ticket_order | payment_intent_id: payment_intent_id, updated_at: now}}
    else
      Ysc.Logging.warning(
        "Refusing to attach PaymentIntent to non-pending ticket order",
        ticket_order_id: ticket_order.id,
        payment_intent_id: payment_intent_id
      )

      {:error, :order_not_pending}
    end
  end

  @doc """
  Marks a ticket order as completed after successful payment.
  """
  def complete_ticket_order(ticket_order, payment_id) do
    ticket_order
    |> TicketOrder.status_changeset(%{
      status: :completed,
      payment_id: payment_id,
      completed_at: DateTime.utc_now()
    })
    |> Repo.update()
    |> case do
      {:ok, completed} = ok ->
        Events.consume_reservations_for_order(completed.id)
        ok

      error ->
        error
    end
  end

  @doc """
  Cancels a ticket order and releases the reserved tickets.

  Only transitions orders in `from_statuses` (default `[:pending]`). Pass
  `from_statuses: [:completed]` when voiding tickets after an admin refund.

  Pending checkout orders with in-flight Stripe payments are not cancelled so a
  concurrent user cancel cannot race a processing or 3DS payment into a charge
  without ticket fulfillment.

  Pass `reconcile_with_stripe: false` (default `true`) to skip the atomic
  Stripe PaymentIntent cancel and just cancel the local order. Do not use
  this on user-facing abandonment paths: a card decline typically leaves the
  PaymentIntent in `requires_payment_method`, and redirect wallets can still
  capture after `/payment/success` reports failure. `StripeService.handle_failed_payment/2`
  keeps the order pending for inline retries (`keep_retryable_order: true`)
  and Stripe-cancels before releasing seats on the failure-redirect path.
  """
  def cancel_ticket_order(ticket_order, reason \\ "User cancelled", opts \\ []) do
    from_statuses = Keyword.get(opts, :from_statuses, [:pending])
    context = Keyword.get(opts, :context, "cancel_ticket_order")
    reconcile_with_stripe = Keyword.get(opts, :reconcile_with_stripe, true)

    cond do
      from_statuses != [:pending] ->
        do_cancel_ticket_order(ticket_order, reason, from_statuses)

      Keyword.get(opts, :payment_redirect_in_progress, false) ->
        {:error, :checkout_payment_in_progress}

      not reconcile_with_stripe ->
        do_cancel_ticket_order(ticket_order, reason, from_statuses)

      true ->
        resolve_abandoned_checkout(ticket_order, reason, from_statuses, context)
    end
  end

  # Reconciles a checkout-abandonment cancel with Stripe before touching the
  # local order. See CheckoutCancel.cancel_payment_intent_for_abandoned_checkout/2
  # for why this must cancel (not just read) the PaymentIntent: a status read can
  # go stale between the check and the cancel, letting a client finish confirming
  # payment against an order we're about to throw away. Cancelling atomically closes
  # that gap - and when Stripe reveals the payment already succeeded, we fulfill the
  # order right here instead of orphaning a captured charge with no ticket granted.
  defp resolve_abandoned_checkout(ticket_order, reason, from_statuses, context) do
    require Ysc.Logging

    case CheckoutCancel.cancel_payment_intent_for_abandoned_checkout(
           ticket_order,
           context
         ) do
      {:cancel, _payment_intent} ->
        do_cancel_ticket_order(ticket_order, reason, from_statuses)

      {:already_succeeded, payment_intent} ->
        fulfill_succeeded_checkout_payment(ticket_order, payment_intent)

      {:in_progress, _payment_intent} ->
        Ysc.Logging.info(
          "Skipped ticket order cancellation while checkout payment is in flight",
          ticket_order_id: ticket_order.id,
          payment_intent_id: ticket_order.payment_intent_id
        )

        {:error, :checkout_payment_in_progress}

      {:error, stripe_error} ->
        Ysc.Logging.warning(
          "Could not reconcile checkout payment with Stripe, not cancelling order",
          ticket_order_id: ticket_order.id,
          payment_intent_id: ticket_order.payment_intent_id,
          error: inspect(stripe_error)
        )

        {:error, :checkout_payment_in_progress}
    end
  end

  defp do_cancel_ticket_order(ticket_order, reason, from_statuses) do
    now = DateTime.utc_now()
    ticket_statuses = ticket_cancel_statuses(from_statuses)

    result =
      Repo.transaction(fn ->
        {count, _} =
          from(to in TicketOrder,
            where: to.id == ^ticket_order.id and to.status in ^from_statuses
          )
          |> Repo.update_all(
            set: [
              status: :cancelled,
              cancelled_at: now,
              cancellation_reason: reason,
              updated_at: now
            ]
          )

        if count == 1 do
          from(t in Ticket,
            where:
              t.ticket_order_id == ^ticket_order.id and
                t.status in ^ticket_statuses
          )
          |> Repo.update_all(set: [status: :cancelled, updated_at: now])

          case get_ticket_order(ticket_order.id) do
            nil -> Repo.rollback({:error, :not_found})
            updated_order -> {:cancelled, updated_order}
          end
        else
          case get_ticket_order(ticket_order.id) do
            nil -> Repo.rollback({:error, :not_found})
            order -> {:skipped, order}
          end
        end
      end)

    case result do
      {:ok, {:cancelled, updated_order}} ->
        event = %Ysc.MessagePassingEvents.CheckoutSessionCancelled{
          ticket_order: updated_order,
          user_id: updated_order.user_id,
          event_id: updated_order.event_id,
          reason: reason
        }

        require Ysc.Logging

        Ysc.Logging.info("Broadcasting CheckoutSessionCancelled event",
          user_id: updated_order.user_id,
          event_id: updated_order.event_id,
          reason: reason
        )

        # Voiding a completed order (admin refund) keeps its holds consumed;
        # only abandoned checkouts hand them back.
        unless :completed in from_statuses do
          Events.restore_claimed_reservations_for_orders([updated_order.id])
          Waitlist.Checkout.release(updated_order)
        end

        broadcast_to_user(updated_order.user_id, event)
        broadcast_ticket_availability_update(updated_order.event_id)
        {:ok, updated_order}

      {:ok, {:skipped, order}} ->
        {:ok, order}

      error ->
        error
    end
  end

  defp ticket_cancel_statuses(from_statuses) do
    if :completed in from_statuses do
      [:confirmed]
    else
      [:pending]
    end
  end

  @doc """
  Calculates the refund amount for the given tickets without mutating anything.

  Lets a caller (e.g. an admin refund flow) get the amount to send to the
  payment provider *before* committing to cancelling any tickets, so a
  provider-side failure doesn't leave tickets cancelled with no refund
  actually issued.

  Re-reads tickets from the database. For classifying already-loaded orders
  (the event-cancellation refund modal), use
  `refund_amount_from_loaded_tickets/2` instead so each order does not
  issue another tickets SELECT.

  ## Returns:
  - `{:ok, Money.t()}` on success
  - `{:error, :no_valid_tickets}` if none of `ticket_ids` are refundable
  """
  def calculate_refund_amount(ticket_order, ticket_ids) do
    case fetch_refundable_tickets(ticket_order, ticket_ids) do
      {:ok, %{refund_amount: refund_amount}} -> {:ok, refund_amount}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Computes a refund amount from tickets already preloaded on the order.

  Same arithmetic as `calculate_refund_amount/2` (`price - discount`,
  donation remainder split across every donation ticket on the order), but
  skips the per-order tickets re-SELECT. Callers that mutate tickets must
  still use `calculate_refund_amount/2` / `refund_tickets/3` so they see a
  fresh snapshot.
  """
  def refund_amount_from_loaded_tickets(
        %{tickets: tickets} = ticket_order,
        ticket_ids
      )
      when is_list(tickets) do
    case refundable_from_order_tickets(ticket_order, tickets, ticket_ids) do
      {:ok, %{refund_amount: refund_amount}} -> {:ok, refund_amount}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Refunds individual tickets from a ticket order.

  This function:
  - Cancels the specified tickets (returns them to stock)
  - Calculates the refund amount based on ticket prices
  - Updates the ticket order if all tickets are refunded

  Call `calculate_refund_amount/2` first if you need the amount before
  deciding whether to cancel the tickets at all (e.g. to issue a payment
  provider refund only after which this should run).

  ## Parameters:
  - `ticket_order`: The ticket order to refund from
  - `ticket_ids`: List of ticket IDs to refund
  - `reason`: Reason for the refund

  ## Returns:
  - `{:ok, %{refund_amount: Money.t(), refunded_tickets: list(), ticket_order: TicketOrder.t()}}` on success
  - `{:error, reason}` on failure
  """
  def refund_tickets(ticket_order, ticket_ids, reason \\ "Admin refund") do
    result =
      Repo.transaction(fn ->
        {tickets_to_refund, refund_amount} =
          case fetch_refundable_tickets(ticket_order, ticket_ids) do
            {:ok, %{tickets_to_refund: tickets, refund_amount: amount}} ->
              {tickets, amount}

            {:error, error_reason} ->
              Repo.rollback(error_reason)
          end

        # Administrative cancel — skip purchase-time membership / event-in-past
        # checks. `Ticket.changeset/2` is for buying tickets; using it here
        # silently left tickets confirmed after a Stripe refund when the event
        # had already started (the #1341 cancel-and-refund modal) or the
        # purchaser's membership had lapsed.
        #
        # One `update_all` matches `do_cancel_ticket_order/3`. The WHERE keeps
        # the status-changeset skip of purchase validations and skips rows that
        # raced into expired/cancelled. Callers are Stripe-first, so a count
        # shortfall must **not** roll the transaction back: that would undo
        # cancels of sibling tickets whose shares were already refunded and
        # leave them live (#1727). Keep every cancel we applied; ids that
        # raced away are already non-refundable.
        maybe_inject_refund_tickets_race(tickets_to_refund)

        now = DateTime.utc_now()
        refund_ids = Enum.map(tickets_to_refund, & &1.id)

        {count, cancelled_ids} =
          ticket_order.id
          |> cancel_refundable_tickets_query(refund_ids)
          |> select([t], t.id)
          |> Repo.update_all(set: [status: :cancelled, updated_at: now])

        if count != length(refund_ids) do
          require Ysc.Logging

          Ysc.Logging.warning(
            "Ticket refund cancel matched fewer rows than fetched (concurrent cancel)",
            ticket_order_id: ticket_order.id,
            fetched: length(refund_ids),
            cancelled: count
          )
        end

        cancelled_id_set = MapSet.new(cancelled_ids || [])

        cancelled_tickets =
          Enum.filter(
            tickets_to_refund,
            &MapSet.member?(cancelled_id_set, &1.id)
          )

        remaining_tickets =
          ticket_order.id
          |> refundable_tickets_on_order_query()
          |> Repo.aggregate(:count, :id)

        updated_order =
          if remaining_tickets == 0 do
            case ticket_order
                 |> TicketOrder.status_changeset(%{
                   status: :cancelled,
                   cancelled_at: now,
                   cancellation_reason: reason
                 })
                 |> Repo.update() do
              {:ok, order} -> order
              {:error, _} -> ticket_order
            end
          else
            ticket_order
          end

        %{
          refund_amount: refund_amount,
          refunded_tickets: cancelled_tickets,
          ticket_order: updated_order
        }
      end)

    case result do
      {:ok, refund_info} ->
        require Ysc.Logging

        Ysc.Logging.info("Refunded individual tickets",
          ticket_order_id: ticket_order.id,
          ticket_ids: ticket_ids,
          refund_amount: Money.to_string!(refund_info.refund_amount),
          reason: reason
        )

        refund_info.refunded_tickets
        |> Enum.map(& &1.id)
        |> Waitlist.Listings.withdraw_for_tickets()

        # From the tickets, as the admin ticket list loads orders without
        # their event id.
        refund_info.refunded_tickets
        |> Enum.map(& &1.event_id)
        |> Enum.uniq()
        |> Enum.each(fn event_id ->
          Waitlist.seats_freed(event_id)
          broadcast_ticket_availability_update(event_id)
        end)

        {:ok, refund_info}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Issues a refund for `amount` against `payment` via Stripe and records it in
  the ledger.

  Shared by the admin Payments refund flow and per-ticket refunds. Issues the
  refund in Stripe first, then records it in the ledger using the
  Stripe-issued refund id (mirrors AdminBookingsLive's process-booking-refund).
  `Ledgers.process_refund/1`'s idempotency check only matches on
  `external_refund_id`, so a ledger-only refund recorded before Stripe
  confirms the money moved would get a synthetic id that a later webhook for
  the real Stripe refund can't match against -- producing a second Refund, a
  second ledger transaction, and a second "your refund has been processed"
  email for the same payment.

  Stripe idempotency is scoped per refund, not per `(payment, amount)`. Two
  tickets of the same price on one order are two intentional refunds; a key
  of only payment+amount would return the first Stripe refund on the second
  ticket, cancel the ticket, and never move the second share of money.
  Pass `:ticket_ids` so a retry of the *same* tickets reuses the Stripe
  refund after a post-refund failure (e.g. `Ledgers.process_refund/1`
  erroring), while a later refund of different tickets issues a new one.
  Amount-only refunds (no ticket ids) include the existing refund count so
  two sequential $50 partials on the same payment also stay distinct.

  ## Options
  - `:ticket_ids` — ids of the tickets this refund covers (per-ticket flows).
    They also decide how much of a mixed event/donation refund comes out of
    the donation; call this before cancelling them
  - `:donation_amount` — how much of the refund gives back a donation, when the
    caller already knows and has cancelled the tickets
  - `:send_email` — set to `false` to skip the refund email (default `true`);
    the caller then sends it with `notify_ticket_refund/2` after cancelling
    the tickets

  ## Returns
  - `{:ok, {:skipped_zero_amount, nil, nil}}` if `amount` is zero or negative
  - `{:ok, {refund, transaction, entries}}` on success
  - `{:error, {:stripe_error, reason}}` if Stripe declines the refund
  - `{:error, :no_stripe_payment}` if `payment` has no Stripe payment to refund
  """
  def refund_via_stripe(payment, amount, reason, opts \\ []) do
    # Stripe refunds whole cents, so record the same rounded amount in the
    # ledger; otherwise a sub-cent input (e.g. 19.004) skews reconciliation.
    amount = round_refund_amount(amount)
    amount_cents = MoneyHelper.money_to_cents(amount)

    cond do
      # Free tickets (and $0 donation leftovers) have nothing to refund in
      # Stripe. Sending amount=0 is rejected by Stripe and would block ticket
      # cancellation after #1077's Stripe-first ordering.
      amount_cents <= 0 ->
        {:ok, {:skipped_zero_amount, nil, nil}}

      payment.external_payment_id && payment.external_provider == :stripe ->
        donation_amount =
          Keyword.get_lazy(opts, :donation_amount, fn ->
            refunded_donation_amount(
              payment,
              amount,
              Keyword.get(opts, :ticket_ids, [])
            )
          end)

        Refunds.issue(payment, amount, reason,
          idempotency_key:
            stripe_refund_idempotency_key(payment, amount_cents, opts),
          metadata: donation_refund_metadata(donation_amount),
          ledger_attrs: %{
            send_email: Keyword.get(opts, :send_email, true),
            donation_amount: donation_amount
          }
        )

      true ->
        {:error, :no_stripe_payment}
    end
  end

  # How much of a refund of `ticket_ids` gives back a donation: what is left of
  # `amount` after the refunded non-donation tickets. nil when the tickets are
  # unknown, which leaves the ledger to split the refund in proportion.
  defp refunded_donation_amount(payment, amount, ticket_ids) do
    ticket_id_set =
      ticket_ids |> List.wrap() |> Enum.map(&to_string/1) |> MapSet.new()

    with false <- Enum.empty?(ticket_id_set),
         %TicketOrder{tickets: tickets} = order <-
           get_ticket_order_by_payment_id(payment.id),
         {:ok, %{tickets_to_refund: refunded}} <-
           refundable_from_order_tickets(order, tickets, ticket_ids) do
      amounts =
        DonationDisplay.money_amounts_by_ticket_id(%{
          tickets: tickets,
          total_amount: order.total_amount
        })

      refunded
      |> Enum.reject(&TicketTierHelpers.donation_ticket?/1)
      |> Enum.reduce(amount, fn ticket, left ->
        {:ok, left} = Money.sub(left, Map.fetch!(amounts, ticket.id))
        left
      end)
    else
      _ -> nil
    end
  end

  # Carried on the Stripe refund so the refund webhook books the same split if it
  # records the refund before refund_via_stripe/4 does.
  defp donation_refund_metadata(nil), do: %{}

  defp donation_refund_metadata(%Money{} = donation_amount) do
    cents = donation_amount |> MoneyHelper.money_to_cents() |> max(0)
    %{donation_amount_cents: cents}
  end

  @doc """
  Sends the ticket refund email for the result of `refund_via_stripe/4`, once
  the refunded tickets have been cancelled.

  Admin flows pass `send_email: false` to `refund_via_stripe/4`, because the
  refund is recorded before the tickets are cancelled and the email lists
  cancelled tickets. Zero-amount skips and failures have no refund to email
  about.

  ## Options
    * `:ticket_ids` - the tickets this refund covered (see
      `Ledgers.resend_refund_email/2`)
  """
  def notify_ticket_refund(result, opts \\ [])

  def notify_ticket_refund(
        {:ok, {%Ledgers.Refund{} = refund, _tx, _entries}},
        opts
      ),
      do: Ledgers.resend_refund_email(refund, opts)

  def notify_ticket_refund(_result, _opts), do: :ok

  defp round_refund_amount(%Money{} = amount) do
    case Money.round(amount, rounding_mode: :half_up) do
      %Money{} = rounded -> rounded
      _ -> amount
    end
  end

  defp round_refund_amount(amount), do: amount

  # Stripe idempotency key for an admin refund. Same tickets + amount (or the
  # same amount-only sequence number) retries the original Stripe refund;
  # a different ticket set or a later partial of the same amount does not.
  defp stripe_refund_idempotency_key(payment, amount_cents, opts) do
    ticket_ids =
      opts
      |> Keyword.get(:ticket_ids, [])
      |> List.wrap()
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&to_string/1)
      |> Enum.sort()

    scope =
      case ticket_ids do
        [] -> "n#{payment_refunds_count(payment.id)}"
        ids -> "t" <> Enum.join(ids, "-")
      end

    Ysc.Stripe.Idempotency.key(
      "admin_refund_#{payment.id}_#{scope}_#{amount_cents}"
    )
  end

  defp payment_refunds_count(payment_id) do
    payment_id
    |> payment_refunds_count_query()
    |> Repo.aggregate(:count, :id)
  end

  defp payment_refunds_count_query(payment_id) do
    from(r in Ysc.Ledgers.Refund, where: r.payment_id == ^payment_id)
  end

  @doc """
  Reassigns a ticket to a different user (the ticket holder, not the ticket
  order's purchaser). Skips purchase-time validations since this is an
  administrative correction.
  """
  def reassign_ticket(%Ticket{} = ticket, new_user_id) do
    ticket
    |> Ticket.reassign_changeset(%{user_id: new_user_id})
    |> Repo.update()
  end

  @doc """
  Lists confirmed tickets for an event for admin display, newest first,
  preloading ticket tier, ticket holder, attendee registration info, and the
  order (with purchaser, for grouping tickets by order). Payment is loaded
  only when refunding — it is not needed to render the list.
  Pending/cancelled/expired tickets aren't actionable from this list, so
  they're excluded.

  Tiers skip description/sale-window columns; orders skip grant notes,
  Stripe payment-intent ids, and cancellation copy the table never renders.
  """
  def list_tickets_for_admin(event_id) do
    event_id
    |> list_tickets_for_admin_query()
    |> Repo.all()
  end

  # Display fields for purchaser / ticket-holder cards. Omits hashed_password,
  # board_bio, and other columns the admin ticket list never renders.
  @admin_ticket_user_fields [
    :id,
    :email,
    :first_name,
    :last_name,
    :most_connected_country,
    :current_avatar_id
  ]
  @admin_ticket_tier_fields [
    :id,
    :name,
    :type,
    :price,
    :requires_registration,
    :attendee_questions
  ]
  @admin_ticket_order_fields [
    :id,
    :reference_id,
    :total_amount,
    :completed_at,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name,
    :payment_id
  ]
  @admin_ticket_registration_fields [
    :id,
    :ticket_id,
    :first_name,
    :last_name,
    :email,
    :answers
  ]
  @admin_ticket_list_fields [
    :id,
    :reference_id,
    :inserted_at,
    :ticket_order_id,
    :user_id,
    :ticket_tier_id,
    :discount_amount,
    :status,
    :event_id
  ]

  defp list_tickets_for_admin_query(event_id) do
    user_query =
      from(u in Ysc.Accounts.User,
        select: struct(u, ^@admin_ticket_user_fields)
      )

    tier_query =
      from(tt in TicketTier, select: struct(tt, ^@admin_ticket_tier_fields))

    registration_query =
      from(td in TicketDetail,
        select: struct(td, ^@admin_ticket_registration_fields)
      )

    order_query =
      from(to in TicketOrder,
        select: struct(to, ^@admin_ticket_order_fields),
        preload: [user: ^user_query]
      )

    from(t in Ticket,
      where: t.event_id == ^event_id and t.status == :confirmed,
      order_by: [desc: t.inserted_at],
      select: struct(t, ^@admin_ticket_list_fields),
      preload: [
        ticket_tier: ^tier_query,
        registration: ^registration_query,
        user: ^user_query,
        ticket_order: ^order_query
      ]
    )
  end

  @doc """
  Lists ticket orders for an event that an admin cancelling the whole event
  needs to review for refunds: every order that reached `:completed` (paid or
  granted), plus any that were later `:cancelled` -- which, for a `:completed`
  order, only happens by refunding every ticket on it (see `refund_tickets/3`).
  Including `:cancelled` orders lets the cancellation-refund UI show a
  "already refunded" order alongside the ones still needing action, instead
  of silently dropping it from the list.

  Preloads all of the order's `:tickets` (not just `:confirmed` ones, unlike
  `list_tickets_for_admin/1`) so a partially-refunded order still shows which
  tickets remain, plus the purchasing `:user`.

  Orders skip grant notes, Stripe payment-intent ids, and cancellation copy.
  Tickets skip check-in / expiry columns. Tiers skip description and the
  sale window — classification only needs type and price to compute refund
  amounts. Users skip `hashed_password` and board copy.
  """
  def list_orders_for_event_refund(event_id) do
    event_id
    |> list_orders_for_event_refund_query()
    |> Repo.all()
  end

  # Cancellation-refund modal: purchaser card, order reference/total/channel,
  # and enough ticket/tier columns to classify refunds and compute amounts.
  @event_refund_order_fields [
    :id,
    :reference_id,
    :total_amount,
    :user_id,
    :guest_email,
    :guest_first_name,
    :guest_last_name,
    :payment_id,
    :payment_channel,
    :status,
    :event_id
  ]
  @event_refund_ticket_fields [
    :id,
    :status,
    :ticket_order_id,
    :ticket_tier_id,
    :discount_amount,
    :full_price,
    :price_paid
  ]
  @event_refund_tier_fields [:id, :type, :price]

  defp list_orders_for_event_refund_query(event_id) do
    user_query =
      from(u in Ysc.Accounts.User,
        select: struct(u, ^@admin_ticket_user_fields)
      )

    tier_query =
      from(tt in TicketTier, select: struct(tt, ^@event_refund_tier_fields))

    ticket_query =
      from(t in Ticket,
        select: struct(t, ^@event_refund_ticket_fields),
        preload: [ticket_tier: ^tier_query]
      )

    from(o in TicketOrder,
      where: o.event_id == ^event_id and o.status in [:completed, :cancelled],
      order_by: [desc: o.completed_at],
      select: struct(o, ^@event_refund_order_fields),
      preload: [tickets: ^ticket_query, user: ^user_query]
    )
  end

  @doc """
  Loads the Stripe payment row for a ticket order, or `nil` when the order
  never collected a payment (admin grants, free tickets).
  """
  def get_payment_for_order(%TicketOrder{payment_id: nil}), do: nil

  def get_payment_for_order(%TicketOrder{payment_id: payment_id}) do
    Repo.get(Ysc.Ledgers.Payment, payment_id)
  end

  # Read-only: finds the refundable tickets and computes the refund amount,
  # without cancelling anything. Shared by calculate_refund_amount/2 (no
  # mutation) and refund_tickets/3 (calculates then mutates in one transaction).
  #
  # Paid tickets refund `price - discount_amount`. Donation tickets refund
  # their share of `total_amount` after non-donation nets — never the full
  # order total. Splitting against every donation ticket on the order (any
  # status) keeps a later refund of a remaining donation at the original
  # per-ticket amount.
  defp fetch_refundable_tickets(ticket_order, ticket_ids) do
    order_tickets =
      ticket_order.id
      |> order_tickets_for_refund_query()
      |> Repo.all()

    refundable_from_order_tickets(ticket_order, order_tickets, ticket_ids)
  end

  defp refundable_from_order_tickets(ticket_order, order_tickets, ticket_ids) do
    ticket_id_set =
      ticket_ids
      |> List.wrap()
      |> Enum.map(&to_string/1)
      |> MapSet.new()

    tickets_to_refund =
      Enum.filter(order_tickets, fn ticket ->
        ticket.status in [:confirmed, :pending] and
          MapSet.member?(ticket_id_set, to_string(ticket.id))
      end)

    if tickets_to_refund == [] do
      {:error, :no_valid_tickets}
    else
      amounts =
        DonationDisplay.money_amounts_by_ticket_id(%{
          tickets: order_tickets,
          total_amount: ticket_order.total_amount
        })

      refund_amount =
        Enum.reduce(tickets_to_refund, Money.new(0, :USD), fn ticket, acc ->
          case Money.add(
                 acc,
                 Map.get(amounts, ticket.id, Money.new(0, :USD))
               ) do
            {:ok, new_total} -> new_total
            {:error, _} -> acc
          end
        end)

      {:ok,
       %{tickets_to_refund: tickets_to_refund, refund_amount: refund_amount}}
    end
  end

  defp order_tickets_for_refund_query(ticket_order_id) do
    from(t in Ticket,
      where: t.ticket_order_id == ^ticket_order_id,
      preload: [:ticket_tier]
    )
  end

  defp refundable_tickets_on_order_query(ticket_order_id) do
    from(t in Ticket,
      where: t.ticket_order_id == ^ticket_order_id,
      where: t.status in [:confirmed, :pending]
    )
  end

  defp cancel_refundable_tickets_query(ticket_order_id, ticket_ids) do
    from(t in Ticket,
      where: t.ticket_order_id == ^ticket_order_id,
      where: t.status in [:confirmed, :pending],
      where: t.id in ^ticket_ids
    )
  end

  # Test-only: tickets_test injects a concurrent cancel between fetch and
  # update_all via a process-local callback. No-op in production.
  defp maybe_inject_refund_tickets_race(tickets_to_refund) do
    case Process.get(:ysc_refund_tickets_after_fetch) do
      fun when is_function(fun, 1) -> fun.(tickets_to_refund)
      _ -> :ok
    end
  end

  @doc """
  Expires a ticket order that has exceeded the payment timeout.

  When a PaymentIntent is present, Stripe cancel runs *before* inventory is
  released — the same atomic reconcile as `cancel_ticket_order/3`.
  `StripeService.cancel_payment_intent/1` treats a succeeded PaymentIntent as
  `:ok`, so the previous expire-then-cancel path could release tickets after a
  captured charge. Late fulfillment then re-checked capacity against seats
  that were already given away, and `maybe_refund_unfulfilled_ticket_payment/3`
  only auto-refunds `:amount_mismatch`.

  Do **not** short-circuit on `CheckoutCancel.pending_order_safe_to_cancel?/2`
  here. That helper treats `succeeded` as "in flight" and would return without
  fulfilling. `payment_intent.succeeded` webhooks ack even when
  `process_successful_payment/1` fails (`Tickets.WebhookHandler`), so TimeoutWorker
  is the recovery path for a captured charge the LiveView never finalized.
  `expire_after_stripe_reconcile/1` is the atomic arbiter: cancel → expire,
  already-succeeded → fulfill, processing → leave pending.
  """
  def expire_ticket_order(ticket_order) do
    case ticket_order.payment_intent_id do
      id when is_binary(id) and id != "" ->
        expire_after_stripe_reconcile(ticket_order)

      _ ->
        do_expire_ticket_order(ticket_order)
    end
  end

  defp expire_after_stripe_reconcile(ticket_order) do
    require Ysc.Logging

    case CheckoutCancel.cancel_payment_intent_for_abandoned_checkout(
           ticket_order,
           "expire_ticket_order"
         ) do
      {:cancel, _payment_intent} ->
        do_expire_ticket_order(ticket_order)

      {:already_succeeded, payment_intent} ->
        fulfill_succeeded_checkout_payment(ticket_order, payment_intent)

      {:in_progress, _payment_intent} ->
        Ysc.Logging.info(
          "Skipped ticket order expiration while checkout payment is in flight",
          ticket_order_id: ticket_order.id,
          payment_intent_id: ticket_order.payment_intent_id
        )

        {:ok, ticket_order}

      {:error, stripe_error} ->
        Ysc.Logging.warning(
          "Could not reconcile checkout payment with Stripe, not expiring order",
          ticket_order_id: ticket_order.id,
          payment_intent_id: ticket_order.payment_intent_id,
          error: inspect(stripe_error)
        )

        {:ok, ticket_order}
    end
  end

  # Shared by checkout-abandonment cancel and payment-timeout expiry: Stripe
  # already captured the charge, so fulfill while tickets are still pending
  # rather than releasing inventory first.
  defp fulfill_succeeded_checkout_payment(ticket_order, payment_intent) do
    require Ysc.Logging

    case Ysc.Tickets.StripeService.process_successful_payment(payment_intent) do
      {:ok, completed_order} = ok ->
        Ysc.Logging.info(
          "Fulfilled ticket order after payment succeeded during checkout reconcile",
          ticket_order_id: completed_order.id,
          payment_intent_id: payment_intent.id
        )

        ok

      {:error, fulfillment_error} ->
        case released_unfulfilled_mismatch_order(
               ticket_order,
               fulfillment_error
             ) do
          {:ok, released} = ok ->
            Ysc.Logging.info(
              "Released ticket order after unfulfilled succeeded payment was refunded",
              ticket_order_id: released.id,
              payment_intent_id: payment_intent.id,
              status: released.status,
              error: inspect(fulfillment_error)
            )

            ok

          :not_released ->
            Ysc.Logging.error(
              "Payment succeeded during checkout reconcile but order could not be fulfilled",
              ticket_order_id: ticket_order.id,
              payment_intent_id: payment_intent.id,
              error: inspect(fulfillment_error)
            )

            # Tagged distinctly from a plain cancel/expire failure: the customer's
            # card was already charged, so callers must not treat this like an
            # ordinary timeout.
            {:error, {:payment_succeeded_fulfillment_failed, fulfillment_error}}
        end
    end
  end

  # Amount-mismatch refunds cancel the pending order (PI is already succeeded,
  # so Stripe-first cancel would loop back into this fulfill path). TimeoutWorker
  # wraps expire in a transaction and rollbacks errors; returning {:ok, ...}
  # here lets that release commit.
  defp released_unfulfilled_mismatch_order(ticket_order, error)
       when error in [:amount_mismatch, :waitlist_ticket_gone] do
    # Cancel/expire already wrote `cancellation_reason`; callers (and PubSub)
    # read it off this return. Checkout slim omits that column on purpose.
    case get_ticket_order(ticket_order.id) do
      %TicketOrder{status: status} = order
      when status in [:cancelled, :expired] ->
        {:ok, order}

      _ ->
        :not_released
    end
  end

  defp released_unfulfilled_mismatch_order(_ticket_order, _error),
    do: :not_released

  defp do_expire_ticket_order(ticket_order) do
    now = DateTime.utc_now()

    result =
      Repo.transaction(fn ->
        {count, _} =
          from(to in TicketOrder,
            where: to.id == ^ticket_order.id and to.status == :pending
          )
          |> Repo.update_all(
            set: [
              status: :expired,
              cancelled_at: now,
              cancellation_reason: "Payment timeout",
              updated_at: now
            ]
          )

        if count == 1 do
          from(t in Ticket,
            where:
              t.ticket_order_id == ^ticket_order.id and t.status == :pending
          )
          |> Repo.update_all(set: [status: :expired, updated_at: now])

          case get_ticket_order(ticket_order.id) do
            nil -> Repo.rollback({:error, :not_found})
            updated_order -> {:expired, updated_order}
          end
        else
          case get_ticket_order(ticket_order.id) do
            nil -> Repo.rollback({:error, :not_found})
            order -> {:skipped, order}
          end
        end
      end)

    case result do
      {:ok, {:expired, updated_order}} ->
        event = %Ysc.MessagePassingEvents.CheckoutSessionExpired{
          ticket_order: updated_order,
          user_id: updated_order.user_id,
          event_id: updated_order.event_id
        }

        Events.restore_claimed_reservations_for_orders([updated_order.id])
        Waitlist.Checkout.release(updated_order)

        broadcast_to_user(updated_order.user_id, event)
        broadcast_ticket_availability_update(updated_order.event_id)
        {:ok, updated_order}

      {:ok, {:skipped, order}} ->
        {:ok, order}

      error ->
        error
    end
  end

  ## Booking Validation

  @doc """
  Validates that the requested ticket quantities don't exceed available capacity.
  """
  def validate_booking_capacity(event_id, ticket_selections) do
    event = Ysc.Events.get_event!(event_id)
    tier_ids = Map.keys(ticket_selections)
    tiers_by_id = batch_load_tiers_for_capacity(tier_ids)
    sold_counts = batch_count_sold_tickets_for_tiers(tier_ids)

    non_donation_qty =
      non_donation_ticket_quantity(ticket_selections, tiers_by_id)

    # Check if event is at capacity (donation-only purchases are still allowed)
    if non_donation_qty > 0 and event_at_capacity?(event) do
      {:error, :event_at_capacity}
    else
      # Check each ticket tier capacity (donation tiers skip tier/event capacity)
      tier_validations =
        Enum.map(ticket_selections, fn {tier_id, quantity} ->
          validate_tier_capacity(tier_id, quantity, tiers_by_id, sold_counts)
        end)

      if Enum.any?(tier_validations, &(&1 == :error)) do
        {:error, :tier_capacity_exceeded}
      else
        if within_event_capacity?(event, non_donation_qty) do
          :ok
        else
          {:error, :event_capacity_exceeded}
        end
      end
    end
  end

  @doc """
  Checks if an event is at its maximum capacity.
  """
  def event_at_capacity?(%Event{max_attendees: nil}), do: false

  def event_at_capacity?(%Event{max_attendees: max_attendees} = event) do
    current_attendees = count_confirmed_tickets_for_event(event.id)
    current_attendees >= max_attendees
  end

  # Handle maps (from our custom query)
  def event_at_capacity?(%{max_attendees: nil}), do: false

  def event_at_capacity?(%{max_attendees: max_attendees, id: event_id}) do
    current_attendees = count_confirmed_tickets_for_event(event_id)
    current_attendees >= max_attendees
  end

  @doc """
  Counts confirmed attendee tickets for an event (donation tiers excluded).
  """
  def count_confirmed_tickets_for_event(event_id) do
    Ysc.Events.count_tickets_sold_excluding_donations(event_id)
  end

  @doc """
  Counts the total number of pending tickets for an event (including expired ones that haven't been cleaned up).
  """
  def count_pending_tickets_for_event(event_id) do
    Ticket
    |> where([t], t.event_id == ^event_id and t.status == :pending)
    |> Waitlist.Holds.where_takes_seat()
    |> Repo.aggregate(:count, :id)
  end

  ## Payment Processing

  @doc """
  Processes payment for a ticket order using Stripe.
  """
  def process_ticket_order_payment(ticket_order, payment_intent_id)
      when is_binary(payment_intent_id) do
    ticket_order = ensure_ticket_order_for_payment(ticket_order)

    cond do
      ticket_order_fully_finalized?(ticket_order) ->
        {:ok, completed_ticket_order_for_return(ticket_order)}

      ticket_order_completed?(ticket_order) ->
        with {:ok, payment_intent} <-
               Ysc.Stripe.RetryHelper.stripe_retry(fn ->
                 stripe_client().retrieve_payment_intent(payment_intent_id, %{})
               end) do
          finalize_already_completed_ticket_order(ticket_order, payment_intent)
        end

      true ->
        with {:ok, payment_intent} <-
               Ysc.Stripe.RetryHelper.stripe_retry(fn ->
                 stripe_client().retrieve_payment_intent(payment_intent_id, %{})
               end) do
          process_ticket_order_payment(ticket_order, payment_intent)
        end
    end
  end

  def process_ticket_order_payment(
        ticket_order,
        %Stripe.PaymentIntent{} = payment_intent
      ) do
    start_time = System.monotonic_time()

    ticket_order = ensure_ticket_order_for_payment(ticket_order)

    result =
      cond do
        ticket_order_fully_finalized?(ticket_order) ->
          {:ok, completed_ticket_order_for_return(ticket_order)}

        ticket_order_completed?(ticket_order) ->
          finalize_already_completed_ticket_order(ticket_order, payment_intent)

        true ->
          do_process_ticket_order_payment(ticket_order, payment_intent)
      end

    emit_payment_processed_telemetry(
      start_time,
      ticket_order,
      payment_intent.id,
      result
    )

    result
  end

  defp do_process_ticket_order_payment(ticket_order, payment_intent) do
    # Complete the order before recording ledger payment so a concurrent cancel
    # cannot leave a Stripe charge recorded without tickets (see booking checkout).
    with {:ok, ticket_order} <-
           sync_pending_order_pricing_for_fulfillment(ticket_order),
         :ok <- validate_fulfillable_order_status(ticket_order),
         :ok <- validate_payment_intent(payment_intent, ticket_order),
         :ok <- validate_expired_order_fulfillment_capacity(ticket_order),
         {:ok, completed_order, completion_status} <-
           complete_and_confirm(ticket_order),
         {:ok, {payment, _transaction, _entries}} <-
           process_ledger_payment(ticket_order, payment_intent),
         :ok <- attach_ledger_payment_to_order(completed_order.id, payment.id) do
      reloaded_order =
        if completion_status == :newly_completed do
          get_ticket_order_for_email(completed_order.id) || completed_order
        else
          completed_order
        end

      if completion_status == :newly_completed do
        send_ticket_confirmation_email(reloaded_order)
      end

      {:ok, reloaded_order}
    else
      {:error, reason} = error ->
        maybe_refund_unfulfilled_ticket_payment(
          ticket_order,
          payment_intent,
          reason
        )

        error
    end
  end

  # A waitlist order also takes the seats over from their previous owners. That
  # is one transaction, so nobody ends up without a valid ticket or with two
  # valid ones for the same seat.
  defp complete_and_confirm(ticket_order, opts \\ []) do
    if Waitlist.Checkout.waitlist_order?(ticket_order),
      do: complete_waitlist_order(ticket_order, opts),
      else: do_complete_and_confirm(ticket_order, opts)
  end

  defp do_complete_and_confirm(ticket_order, opts) do
    with {:ok, order, status} <-
           complete_ticket_order_if_pending(ticket_order, nil, opts),
         :ok <- confirm_tickets(order) do
      {:ok, order, status}
    end
  end

  defp complete_waitlist_order(ticket_order, opts) do
    # Checked first so the usual refusal doesn't roll back a transaction the
    # caller may have open. The refund that follows still has to use it.
    with :ok <- Waitlist.Checkout.ensure_completable(ticket_order),
         {:ok, {order, status}} <-
           Repo.transaction(fn ->
             Waitlist.Allocator.lock_event(ticket_order.event_id)

             case do_complete_and_confirm(ticket_order, opts) do
               {:ok, order, :newly_completed} ->
                 Waitlist.Checkout.complete!(order)
                 {order, :newly_completed}

               {:ok, order, status} ->
                 {order, status}

               {:error, reason} ->
                 Repo.rollback(reason)
             end
           end) do
      broadcast_ticket_availability_update(ticket_order.event_id)

      # Tickets changed hands: door lists must show the new holder at once. A
      # caller with its own open transaction repeats this after it commits (see
      # `broadcast_availability_for_order/1`).
      if status == :newly_completed,
        do: broadcast_tickets_changed(ticket_order.event_id)

      {:ok, order, status}
    end
  end

  defp complete_ticket_order_if_pending(ticket_order, payment_id, opts) do
    from_statuses = Keyword.get(opts, :from_statuses, [:pending, :expired])
    now = DateTime.utc_now()

    # Allow :expired so a succeeded Stripe payment can still fulfill tickets when
    # TimeoutWorker wins the race against payment_intent.succeeded / redirect return.
    {count, _} =
      from(to in TicketOrder,
        where: to.id == ^ticket_order.id and to.status in ^from_statuses
      )
      |> Repo.update_all(
        set: [
          status: :completed,
          payment_id: payment_id,
          completed_at: now,
          updated_at: now
        ]
      )

    cond do
      count == 1 ->
        # The hold is only consumed once the order is paid for. An expired
        # order completed by a late payment gets its restored holds back here.
        Events.consume_reservations_for_order(ticket_order.id)

        {:ok,
         %{
           ticket_order
           | status: :completed,
             payment_id: payment_id,
             completed_at: now,
             updated_at: now
         }, :newly_completed}

      ticket_order.status == :completed ->
        {:ok, ticket_order, :already_completed}

      true ->
        case get_ticket_order_for_checkout(ticket_order.id) do
          %{status: :completed} = order ->
            {:ok, order, :already_completed}

          _ ->
            {:error, :cannot_complete_order}
        end
    end
  end

  defp ensure_ticket_order_for_payment(%TicketOrder{} = ticket_order) do
    if ticket_order_ready_for_payment?(ticket_order) do
      ticket_order
    else
      get_ticket_order_for_checkout(ticket_order.id)
    end
  end

  defp ticket_order_completed?(%TicketOrder{status: :completed}), do: true

  defp ticket_order_completed?(%TicketOrder{id: id}) do
    TicketOrder
    |> where([t], t.id == ^id and t.status == :completed)
    |> Repo.exists?()
  end

  defp ticket_order_expired?(%{expires_at: expires_at})
       when not is_nil(expires_at) do
    DateTime.compare(DateTime.utc_now(), expires_at) == :gt
  end

  defp ticket_order_expired?(_), do: false

  defp ticket_order_fully_finalized?(%TicketOrder{} = ticket_order) do
    ticket_order.status == :completed and not is_nil(ticket_order.payment_id) and
      tickets_all_confirmed?(ticket_order)
  end

  defp tickets_all_confirmed?(%TicketOrder{tickets: tickets})
       when is_list(tickets) and tickets != [] do
    Enum.all?(tickets, &(&1.status == :confirmed))
  end

  defp tickets_all_confirmed?(%TicketOrder{id: id}) do
    case Repo.one(tickets_confirmed_stats_query(id)) do
      %{total: total, unconfirmed: unconfirmed} ->
        total > 0 and unconfirmed == 0

      _ ->
        false
    end
  end

  defp tickets_confirmed_stats_query(ticket_order_id) do
    from(t in Ticket,
      where: t.ticket_order_id == ^ticket_order_id,
      select: %{
        total: count(t.id),
        unconfirmed: count(t.id) |> filter(t.status != :confirmed)
      }
    )
  end

  defp completed_ticket_order_for_return(
         %TicketOrder{status: :completed} = ticket_order
       ) do
    ticket_order
  end

  defp completed_ticket_order_for_return(%TicketOrder{id: id}) do
    get_ticket_order_for_checkout(id)
  end

  # Idempotent recovery when the order row is already :completed but ticket
  # confirmation and/or ledger recording did not finish.
  defp finalize_already_completed_ticket_order(ticket_order, payment_intent) do
    with :ok <- confirm_tickets(ticket_order),
         {:ok, {payment, _transaction, _entries}} <-
           process_ledger_payment(ticket_order, payment_intent),
         :ok <- attach_ledger_payment_to_order(ticket_order.id, payment.id) do
      {:ok, completed_ticket_order_for_return(ticket_order)}
    end
  end

  defp attach_ledger_payment_to_order(ticket_order_id, payment_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    from(to in TicketOrder,
      where: to.id == ^ticket_order_id and is_nil(to.payment_id)
    )
    |> Repo.update_all(set: [payment_id: payment_id, updated_at: now])

    :ok
  end

  defp ticket_order_ready_for_payment?(%TicketOrder{} = ticket_order) do
    Ecto.assoc_loaded?(ticket_order.user) and
      Ecto.assoc_loaded?(ticket_order.tickets) and
      Enum.all?(ticket_order.tickets, &Ecto.assoc_loaded?(&1.ticket_tier))
  end

  defp emit_payment_processed_telemetry(
         start_time,
         ticket_order,
         payment_intent_id,
         result
       ) do
    duration = System.monotonic_time() - start_time
    duration_ms = System.convert_time_unit(duration, :native, :millisecond)

    :telemetry.execute(
      [:ysc, :tickets, :payment_processed],
      %{duration: duration_ms, count: 1},
      %{
        ticket_order_id: ticket_order.id,
        event_id: ticket_order.event_id,
        user_id: ticket_order.user_id,
        status: if(match?({:ok, _}, result), do: "success", else: "failure"),
        payment_intent_id: payment_intent_id
      }
    )
  end

  @doc """
  Builds tier selection counts/amounts from a ticket order for pricing lookups.
  """
  def ticket_selections_from_order(%TicketOrder{} = ticket_order) do
    ticket_order
    |> ensure_ticket_order_for_payment()
    |> Map.update!(:tickets, fn tickets ->
      Enum.filter(tickets, &(&1.status == :pending))
    end)
    |> do_ticket_selections_from_order()
  end

  @doc """
  Recalculates a pending order total using current tier prices and reservations.
  """
  def recalculate_pending_order_total(%TicketOrder{} = ticket_order) do
    {:ok, total, _discount} = recalculate_pending_order_pricing(ticket_order)
    {:ok, total}
  end

  @doc """
  Recalculates pending order pricing using current tier prices and reservations.

  Returns `{:ok, total, discount}`.
  """
  def recalculate_pending_order_pricing(ticket_order, opts \\ [])

  # Waitlist orders keep the price they were offered at, whatever the tier
  # costs now.
  def recalculate_pending_order_pricing(
        %TicketOrder{waitlist_offer_id: offer_id} = ticket_order,
        _opts
      )
      when not is_nil(offer_id) do
    {total, discount} = Waitlist.Checkout.order_pricing(ticket_order)
    {:ok, total, discount}
  end

  def recalculate_pending_order_pricing(
        %TicketOrder{status: :expired} = ticket_order,
        _opts
      ) do
    selections = expired_ticket_selections(ticket_order.id)

    if map_size(selections) == 0 do
      {:ok, ticket_order.total_amount,
       ticket_order.discount_amount || Money.new(0, :USD)}
    else
      BookingLocker.estimate_order_total(
        ticket_order.user_id,
        ticket_order.event_id,
        selections,
        include_fulfilled_for_order_id: ticket_order.id
      )
    end
  end

  def recalculate_pending_order_pricing(%TicketOrder{} = ticket_order, opts) do
    selections = ticket_selections_from_order(ticket_order)

    BookingLocker.estimate_order_total(
      ticket_order.user_id,
      ticket_order.event_id,
      selections,
      Keyword.merge(
        [include_fulfilled_for_order_id: ticket_order.id],
        Keyword.take(opts, [:tiers])
      )
    )
  end

  @doc """
  Persists recalculated pricing for a pending or expired ticket order.

  Mirrors booking hold checkout pricing sync so Stripe PaymentIntents and
  payment verification use current tier prices instead of the snapshot taken
  when the order was created.

  ## Options

    * `:tiers` - ticket tier structs already loaded for the selection. Skips
      the estimate-time tier SELECT. Pass rows loaded in the same request
      (door sale). Do not pass associations cached on a LiveView socket.
  """
  def sync_pending_order_pricing(ticket_order, opts \\ [])

  def sync_pending_order_pricing(
        %TicketOrder{status: status} = ticket_order,
        opts
      )
      when status in [:pending, :expired] do
    ticket_order = ensure_ticket_order_for_payment(ticket_order)

    if CheckoutCancel.checkout_payment_in_flight?(ticket_order,
         context: "sync_pending_order_pricing"
       ) do
      {:ok, ticket_order}
    else
      do_sync_pending_order_pricing(ticket_order, opts)
    end
  end

  def sync_pending_order_pricing(%TicketOrder{} = ticket_order, _opts) do
    {:ok, ensure_ticket_order_for_payment(ticket_order)}
  end

  @doc """
  Persists recalculated pricing immediately before ticket fulfillment.

  Unlike `sync_pending_order_pricing/1`, this always reprices even when a
  payment intent is in flight. Checkout UI uses the guarded variant so 3DS
  is not interrupted; fulfillment must verify against current tier prices.
  """
  def sync_pending_order_pricing_for_fulfillment(
        %TicketOrder{status: status} = ticket_order
      )
      when status in [:pending, :expired] do
    ticket_order
    |> ensure_ticket_order_for_payment()
    |> do_sync_pending_order_pricing()
  end

  def sync_pending_order_pricing_for_fulfillment(%TicketOrder{} = ticket_order) do
    {:ok, ensure_ticket_order_for_payment(ticket_order)}
  end

  defp do_sync_pending_order_pricing(ticket_order, opts \\ []) do
    with {:ok, total, discount} <-
           recalculate_pending_order_pricing(ticket_order, opts) do
      attrs = pending_order_pricing_attrs(total, discount)

      if pending_order_pricing_unchanged?(ticket_order, attrs) do
        {:ok, ticket_order}
      else
        ticket_order
        |> Ecto.Changeset.change(attrs)
        |> Repo.update()
        |> case do
          {:ok, updated} -> {:ok, ensure_ticket_order_for_payment(updated)}
          {:error, _} = error -> error
        end
      end
    end
  end

  @doc """
  Returns true when a pending order is still complimentary at current tier prices.
  """
  def pending_order_still_complimentary?(%TicketOrder{} = ticket_order) do
    {:ok, total} = recalculate_pending_order_total(ticket_order)
    Money.zero?(total)
  end

  @doc """
  Processes a free ticket order (no payment required).

  Any attached Stripe PaymentIntent is cancelled first. Completing as
  complimentary while a paid Intent can still capture leaves a succeeded
  charge that `maybe_refund_unfulfilled_ticket_payment/3` will not refund
  (`:completed` is outside that helper's pending/expired guard).
  """
  def process_free_ticket_order(%TicketOrder{} = ticket_order) do
    cond do
      ticket_order.status != :pending ->
        {:error, :order_not_pending}

      ticket_order_expired?(ticket_order) ->
        {:error, :order_expired}

      not pending_order_still_complimentary?(ticket_order) ->
        {:error, :payment_required}

      true ->
        complete_free_ticket_order_after_stripe_reconcile(ticket_order)
    end
  end

  def process_free_ticket_order(_ticket_order), do: {:error, :order_not_pending}

  # Same Stripe-first abandon as `cancel_ticket_order/3` / TimeoutWorker:
  # cancel the Intent, then complete. `already_succeeded` / in-flight / Stripe
  # errors refuse free-complete so the pending cart stays available for
  # webhook / TimeoutWorker fulfill-or-refund. Completing first would skip
  # that refund (`maybe_refund_unfulfilled_ticket_payment/3` ignores
  # `:completed`).
  defp complete_free_ticket_order_after_stripe_reconcile(ticket_order) do
    require Ysc.Logging

    case CheckoutCancel.cancel_payment_intent_for_abandoned_checkout(
           ticket_order,
           "process_free_ticket_order"
         ) do
      {:cancel, _payment_intent} ->
        do_complete_free_ticket_order(ticket_order)

      {:already_succeeded, _payment_intent} ->
        Ysc.Logging.info(
          "Skipped free ticket completion because checkout payment already succeeded",
          ticket_order_id: ticket_order.id,
          payment_intent_id: ticket_order.payment_intent_id
        )

        {:error, :checkout_payment_in_progress}

      {:in_progress, _payment_intent} ->
        Ysc.Logging.info(
          "Skipped free ticket completion while checkout payment is in flight",
          ticket_order_id: ticket_order.id,
          payment_intent_id: ticket_order.payment_intent_id
        )

        {:error, :checkout_payment_in_progress}

      {:error, stripe_error} ->
        Ysc.Logging.warning(
          "Could not reconcile checkout payment with Stripe, not completing free ticket order",
          ticket_order_id: ticket_order.id,
          payment_intent_id: ticket_order.payment_intent_id,
          error: inspect(stripe_error)
        )

        {:error, :checkout_payment_in_progress}
    end
  end

  defp do_complete_free_ticket_order(ticket_order) do
    case complete_and_confirm(ticket_order, from_statuses: [:pending]) do
      {:ok, completed_order, :newly_completed} ->
        reloaded_order =
          get_ticket_order_for_email(completed_order.id) || completed_order

        send_ticket_confirmation_email(reloaded_order)
        {:ok, reloaded_order}

      {:ok, completed_order, :already_completed} ->
        {:ok, completed_order}

      {:error, _} = error ->
        error
    end
  end

  defp do_ticket_selections_from_order(%TicketOrder{tickets: []}), do: %{}

  defp do_ticket_selections_from_order(%TicketOrder{} = ticket_order) do
    tickets = ticket_order.tickets

    tickets
    |> Enum.group_by(& &1.ticket_tier_id)
    |> Enum.reduce(%{}, fn {tier_id, tier_tickets}, acc ->
      first_ticket = List.first(tier_tickets)
      tier = first_ticket.ticket_tier
      quantity = length(tier_tickets)

      if TicketTierHelpers.donation_tier?(tier) do
        {_gross_event_amount, donation_amount, _discount_amount} =
          calculate_event_and_donation_amounts(ticket_order)

        donation_tickets_count =
          Enum.count(tickets, fn t ->
            TicketTierHelpers.donation_tier?(t.ticket_tier)
          end)

        if donation_tickets_count > 0 do
          case Money.div(donation_amount, donation_tickets_count) do
            {:ok, amount_per_ticket} ->
              {:ok, tier_donation_total} =
                Money.mult(amount_per_ticket, quantity)

              Map.put(
                acc,
                tier_id,
                MoneyHelper.money_to_cents(tier_donation_total)
              )

            _ ->
              acc
          end
        else
          acc
        end
      else
        Map.put(acc, tier_id, quantity)
      end
    end)
  end

  defp pending_order_pricing_attrs(total, discount) do
    zero = Money.new(0, :USD)

    %{
      total_amount: total,
      discount_amount:
        if(discount && Money.positive?(discount), do: discount, else: zero)
    }
  end

  defp pending_order_pricing_unchanged?(ticket_order, attrs) do
    money_equal?(ticket_order.total_amount, attrs.total_amount) and
      money_equal?(ticket_order.discount_amount, attrs.discount_amount)
  end

  defp money_equal?(%Money{} = left, %Money{} = right),
    do: Money.equal?(left, right)

  defp money_equal?(nil, %Money{} = right), do: Money.zero?(right)
  defp money_equal?(%Money{} = left, nil), do: Money.zero?(left)
  defp money_equal?(nil, nil), do: true

  ## Timeout Management

  @doc """
  Finds and expires ticket orders that have exceeded the payment timeout.

  Note: expires_at is already set to (now + timeout) when the order is created,
  so we just need to check if expires_at < now (not now - timeout).
  """
  def expire_timed_out_orders do
    now = DateTime.utc_now()

    expired_orders =
      TicketOrder
      |> where([to], to.status == :pending and to.expires_at < ^now)
      |> preload(:tickets)
      |> Repo.all()

    count = length(expired_orders)

    Enum.each(expired_orders, &expire_ticket_order/1)

    # Emit telemetry event for expired orders
    if count > 0 do
      :telemetry.execute(
        [:ysc, :tickets, :timeout_expired],
        %{count: count},
        %{}
      )
    end
  end

  @doc """
  Utility function to expire all current pending checkout sessions.

  This is useful for:
  - Admin operations
  - Testing scenarios
  - Maintenance tasks
  - Emergency situations

  ## Returns:
  - `{:ok, count}` where count is the number of expired sessions
  - `{:error, reason}` if there was an error
  """
  def expire_all_pending_checkout_sessions do
    require Ysc.Logging

    try do
      pending_orders =
        TicketOrder
        |> where([to], to.status == :pending)
        |> preload(:tickets)
        |> Repo.all()

      count = length(pending_orders)

      if count > 0 do
        Ysc.Logging.info("Manually expiring all pending checkout sessions",
          total_sessions: count
        )

        Enum.each(pending_orders, fn ticket_order ->
          expire_ticket_order(ticket_order)
        end)

        Ysc.Logging.info("Successfully expired all pending checkout sessions",
          expired_count: count
        )
      else
        Ysc.Logging.info("No pending checkout sessions found to expire")
      end

      {:ok, count}
    rescue
      error ->
        require Ysc.Logging

        Ysc.Logging.error("Failed to expire pending checkout sessions",
          error: error
        )

        {:error, error}
    end
  end

  @doc """
  Utility function to expire pending checkout sessions for a specific user.

  ## Parameters:
  - `user_id`: The user ID to expire sessions for

  ## Returns:
  - `{:ok, count}` where count is the number of expired sessions
  - `{:error, reason}` if there was an error
  """
  def expire_user_pending_checkout_sessions(user_id) do
    require Ysc.Logging

    try do
      pending_orders =
        TicketOrder
        |> where([to], to.user_id == ^user_id and to.status == :pending)
        |> preload(:tickets)
        |> Repo.all()

      count = length(pending_orders)

      if count > 0 do
        Ysc.Logging.info("Manually expiring pending checkout sessions for user",
          user_id: user_id,
          total_sessions: count
        )

        Enum.each(pending_orders, fn ticket_order ->
          expire_ticket_order(ticket_order)
        end)

        Ysc.Logging.info(
          "Successfully expired user's pending checkout sessions",
          user_id: user_id,
          expired_count: count
        )
      else
        Ysc.Logging.info("No pending checkout sessions found for user",
          user_id: user_id
        )
      end

      {:ok, count}
    rescue
      error ->
        require Ysc.Logging

        Ysc.Logging.error("Failed to expire user's pending checkout sessions",
          user_id: user_id,
          error: error
        )

        {:error, error}
    end
  end

  @doc """
  Utility function to expire pending checkout sessions for a specific event.

  ## Parameters:
  - `event_id`: The event ID to expire sessions for

  ## Returns:
  - `{:ok, count}` where count is the number of expired sessions
  - `{:error, reason}` if there was an error
  """
  def expire_event_pending_checkout_sessions(event_id) do
    require Ysc.Logging

    try do
      pending_orders =
        TicketOrder
        |> where([to], to.event_id == ^event_id and to.status == :pending)
        |> preload(:tickets)
        |> Repo.all()

      count = length(pending_orders)

      if count > 0 do
        Ysc.Logging.info(
          "Manually expiring pending checkout sessions for event",
          event_id: event_id,
          total_sessions: count
        )

        Enum.each(pending_orders, fn ticket_order ->
          expire_ticket_order(ticket_order)
        end)

        Ysc.Logging.info(
          "Successfully expired event's pending checkout sessions",
          event_id: event_id,
          expired_count: count
        )
      else
        Ysc.Logging.info("No pending checkout sessions found for event",
          event_id: event_id
        )
      end

      {:ok, count}
    rescue
      error ->
        require Ysc.Logging

        Ysc.Logging.error("Failed to expire event's pending checkout sessions",
          event_id: event_id,
          error: error
        )

        {:error, error}
    end
  end

  @doc """
  Gets the expiration time for a new ticket order.
  """
  def get_order_expiration_time do
    DateTime.add(DateTime.utc_now(), @payment_timeout_minutes, :minute)
  end

  @doc """
  Gets statistics about pending checkout sessions.

  ## Returns:
  - Map with statistics about pending sessions
  """
  def get_pending_checkout_statistics do
    pending_orders =
      TicketOrder
      |> where([to], to.status == :pending)
      |> preload([:tickets, :user, :event])
      |> Repo.all()

    total_sessions = length(pending_orders)

    total_tickets =
      Enum.reduce(pending_orders, 0, fn order, acc ->
        acc + length(order.tickets)
      end)

    # Group by event
    event_stats =
      pending_orders
      |> Enum.group_by(& &1.event_id)
      |> Enum.map(fn {event_id, orders} ->
        event = hd(orders).event

        %{
          event_id: event_id,
          event_title: event.title,
          pending_sessions: length(orders),
          pending_tickets:
            Enum.reduce(orders, 0, fn order, acc ->
              acc + length(order.tickets)
            end)
        }
      end)

    # Group by user
    user_stats =
      pending_orders
      |> Enum.group_by(& &1.user_id)
      |> Enum.map(fn {user_id, orders} ->
        user = hd(orders).user

        %{
          user_id: user_id,
          user_email: user.email,
          pending_sessions: length(orders),
          pending_tickets:
            Enum.reduce(orders, 0, fn order, acc ->
              acc + length(order.tickets)
            end)
        }
      end)

    %{
      total_pending_sessions: total_sessions,
      total_pending_tickets: total_tickets,
      by_event: event_stats,
      by_user: user_stats,
      generated_at: DateTime.utc_now()
    }
  end

  ## Private Functions

  defp prepare_new_checkout_session(user_id, event_id) do
    require Ysc.Logging

    # Same cheap pre-check EventDetailsLive uses before teardown cancel: skip
    # orders whose PaymentIntent is already in 3DS / processing / succeeded.
    # Stripe accepts cancelling a requires_action PaymentIntent instead of
    # refusing it, so without this, starting a second checkout could cancel
    # a payment the user is actively completing elsewhere. Orders that look
    # safe here still go through cancel_ticket_order/3's atomic cancel below,
    # which can still discover the payment succeeded moments later (the same
    # TOCTOU race the atomic cancel closes) - that's what
    # fulfilled_during_cleanup? catches. Orders filtered out here are left
    # pending, caught below by blocking_pending_orders/2.
    fulfilled_during_cleanup? =
      from(to in TicketOrder,
        where:
          to.user_id == ^user_id and to.event_id == ^event_id and
            to.status == :pending
      )
      |> Repo.all()
      |> Enum.filter(
        &CheckoutCancel.pending_order_safe_to_cancel?(&1,
          context: "create_ticket_order"
        )
      )
      |> Enum.map(fn order ->
        cancel_ticket_order(order, "Superseded by new checkout",
          context: "create_ticket_order"
        )
      end)
      |> Enum.any?(fn
        {:ok, %TicketOrder{status: :completed}} -> true
        _ -> false
      end)

    cond do
      fulfilled_during_cleanup? ->
        # A stale pending order's payment turned out to have already
        # succeeded with Stripe, and cancel_ticket_order/3 just fulfilled it
        # instead of orphaning that charge. Block starting a brand-new
        # checkout for this event so the user doesn't pay twice - they
        # already have tickets from the order we just completed.
        Ysc.Logging.info(
          "Blocked new ticket checkout: an abandoned order for this event was fulfilled during cleanup",
          user_id: user_id,
          event_id: event_id
        )

        {:error, :checkout_payment_in_progress}

      true ->
        case CheckoutCancel.blocking_pending_orders(user_id, event_id) do
          [] ->
            :ok

          orders ->
            Ysc.Logging.info(
              "Blocked new ticket checkout while another payment is in flight",
              user_id: user_id,
              event_id: event_id,
              pending_order_ids: Enum.map(orders, & &1.id)
            )

            {:error, :checkout_payment_in_progress}
        end
    end
  end

  @doc """
  Caps non-donation ticket counts for web, guest, and door-sale checkout.

  Donation amounts are cents on a single ticket row and are not counted.
  Unknown or missing tier ids are treated as admission so a forged id cannot
  skip the cap.
  """
  def validate_checkout_quantities(ticket_selections, ticket_tiers)
      when is_map(ticket_selections) and is_list(ticket_tiers) do
    quantities = admission_quantities(ticket_selections, ticket_tiers)

    cond do
      quantities == [] ->
        :ok

      Enum.any?(quantities, &(not checkout_quantity_per_tier?(&1))) ->
        {:error, :ticket_quantity_exceeds_limit}

      Enum.sum(quantities) > @max_checkout_tickets ->
        {:error, :ticket_quantity_exceeds_limit}

      true ->
        :ok
    end
  end

  defp admission_quantities(ticket_selections, ticket_tiers) do
    tiers_by_id = Map.new(ticket_tiers, &{&1.id, &1})

    Enum.flat_map(ticket_selections, fn {tier_id, quantity} ->
      if TicketTierHelpers.donation_tier?(Map.get(tiers_by_id, tier_id)) do
        []
      else
        [quantity]
      end
    end)
  end

  defp checkout_quantity_per_tier?(quantity)
       when is_integer(quantity) and quantity >= 0 and
              quantity <= @max_checkout_quantity_per_tier,
       do: true

  defp checkout_quantity_per_tier?(_), do: false

  # Buying needs an active membership unless every selected tier is sold to
  # the public (`TierAudience`). A mixed selection still needs one, because it
  # includes a member tier.
  defp membership_user(user_id, ticket_tiers, opts) do
    # Door sales (`:bypass_guards`) keep the membership requirement: the
    # public-sale exemption is for self-service checkout only.
    if TierAudience.all_public?(ticket_tiers) and
         not Keyword.get(opts, :bypass_guards, false) do
      public_sale_user(user_id, opts)
    else
      membership_user(user_id, opts)
    end
  end

  defp membership_user(user_id, opts) do
    case Keyword.get(opts, :user) do
      %User{id: id} = user when id == user_id ->
        check_loaded_membership(user)

      _ ->
        validate_user_membership(user_id)
    end
  end

  defp public_sale_user(user_id, opts) do
    case Keyword.get(opts, :user) do
      %User{id: id} = user when id == user_id -> {:ok, user}
      _ -> fetch_user(user_id)
    end
  end

  defp fetch_user(user_id) do
    case Accounts.get_user(user_id) do
      nil -> {:error, :user_not_found}
      user -> {:ok, user}
    end
  end

  defp check_loaded_membership(user) do
    user = preload_subscriptions_for_membership(user)

    if has_active_membership?(user) do
      {:ok, user}
    else
      {:error, :membership_required}
    end
  end

  defp preload_subscriptions_for_membership(user) do
    cond do
      Accounts.has_lifetime_membership?(user) ->
        user

      match?(%Ecto.Association.NotLoaded{}, user.subscriptions) ->
        Repo.preload(user, [:subscriptions])

      true ->
        user
    end
  end

  defp validate_user_membership(user_id) do
    case Accounts.get_user!(user_id, [:subscriptions]) do
      nil ->
        {:error, :user_not_found}

      user ->
        if has_active_membership?(user) do
          {:ok, user}
        else
          {:error, :membership_required}
        end
    end
  end

  defp has_active_membership?(user) do
    Accounts.has_active_membership?(user)
  end

  # Enforces the "member only" ticket-tier rules for this checkout.
  #
  # `ticket_tiers` carries only `id` / `member_only` / `max_per_buyer` / `type`
  # for the selected tiers (see `selection_tier_attrs/2`: PK lookup, no
  # sold-count aggregation). The owned-ticket COUNT runs only when a
  # finite per-event limit applies — Single members buying a member-only
  # tier. Family/lifetime (unlimited) and regular-tier checkouts skip it.
  # See `Ysc.Events.MemberOnlyTickets` for the per-plan rules.
  defp validate_member_only_selection(
         user,
         event_id,
         ticket_selections,
         ticket_tiers
       ) do
    if MemberOnlyTickets.any_member_only?(ticket_tiers) do
      plan_type = MembershipCache.get_membership_plan_type(user)
      limit = MemberOnlyTickets.event_limit(plan_type)

      already_owned =
        if needs_owned_member_only_count?(limit) do
          count_owned_member_only_tickets(user.id, event_id)
        else
          0
        end

      MemberOnlyTickets.validate_selection(
        ticket_selections,
        ticket_tiers,
        limit,
        already_owned
      )
    else
      :ok
    end
  end

  defp selection_tier_attrs(ticket_selections, opts) do
    selected_ids = Map.keys(ticket_selections)

    case member_only_attrs_from_preloaded_tiers(opts, selected_ids) do
      {:ok, attrs} ->
        attrs

      :miss ->
        Ysc.Events.list_ticket_tier_member_only_attrs(selected_ids)
    end
  end

  defp member_only_attrs_from_preloaded_tiers(opts, selected_ids) do
    selected = MapSet.new(selected_ids)

    case Keyword.get(opts, :tiers) do
      tiers when is_list(tiers) ->
        attrs =
          Enum.flat_map(tiers, fn tier ->
            if MapSet.member?(selected, tier.id) do
              [
                %{
                  id: tier.id,
                  member_only: tier.member_only,
                  sale_audience: Map.get(tier, :sale_audience),
                  max_per_buyer: tier.max_per_buyer,
                  type: tier.type
                }
              ]
            else
              []
            end
          end)

        if length(attrs) == MapSet.size(selected) do
          {:ok, attrs}
        else
          :miss
        end

      _ ->
        :miss
    end
  end

  # Only Single (limit 1) needs to know how many member-only tickets the buyer
  # already holds. Unlimited plans and ineligible buyers don't.
  defp needs_owned_member_only_count?(limit)
       when is_integer(limit) and limit > 0,
       do: true

  defp needs_owned_member_only_count?(_), do: false

  defp count_owned_member_only_tickets(user_id, event_id) do
    user_id
    |> owned_member_only_tickets_count_query(event_id)
    |> Repo.one()
  end

  defp owned_member_only_tickets_counts([], _event_id), do: %{}

  defp owned_member_only_tickets_counts(user_ids, event_id) do
    user_ids
    |> owned_member_only_tickets_counts_query(event_id)
    |> Repo.all()
    |> Map.new()
  end

  defp owned_member_only_tickets_count_query(user_id, event_id) do
    from(t in Ticket,
      join: tt in TicketTier,
      on: tt.id == t.ticket_tier_id,
      where:
        t.user_id == ^user_id and t.event_id == ^event_id and
          t.status == :confirmed and tt.member_only == true and
          tt.type != :donation,
      select: count(t.id)
    )
  end

  defp owned_member_only_tickets_counts_query(user_ids, event_id) do
    from(t in Ticket,
      join: tt in TicketTier,
      on: tt.id == t.ticket_tier_id,
      where:
        t.user_id in ^user_ids and t.event_id == ^event_id and
          t.status == :confirmed and tt.member_only == true and
          tt.type != :donation,
      group_by: t.user_id,
      select: {t.user_id, count(t.id)}
    )
  end

  @doc """
  Enforces per-tier `max_per_buyer` limits for this buyer: tickets they
  already hold (confirmed) for the tier plus the selected quantity may not
  exceed the limit.

  Finding 103: guest checkout on the same canonical mailbox counts toward
  the same cap, including unexpired guest holds.

  The owned-ticket COUNT only runs when a selected tier actually has a limit.
  See `Ysc.Events.TierPurchaseLimits`. Used by web/card checkout and by
  in-person cash/check door sales; complimentary admin grants skip this on
  purpose.
  """
  def validate_tier_purchase_limits(
        user,
        event_id,
        ticket_selections,
        ticket_tiers
      ) do
    if TierPurchaseLimits.any_limited?(ticket_tiers) do
      owned_by_tier =
        owned_tickets_by_tier(
          user.id,
          event_id,
          TierPurchaseLimits.limited_tier_ids(ticket_tiers),
          email: user.email
        )

      TierPurchaseLimits.validate_selection(
        ticket_selections,
        ticket_tiers,
        owned_by_tier
      )
    else
      :ok
    end
  end

  # Finding 103: count confirmed tickets on this account plus guest orders
  # (confirmed or still-held) for the same canonical mailbox. Member pending
  # carts are superseded by `prepare_new_checkout_session/2`, so they are
  # excluded here — counting them would block a second tab from replacing the
  # first cart. Pass `include_user_pending: true` from guest checkout so a
  # member's in-flight cart still consumes the limit.
  @doc false
  def owned_tickets_by_tier(user_id, event_id, tier_ids, opts \\ []) do
    user_id
    |> owned_tickets_by_tier_query(event_id, tier_ids, opts)
    |> Repo.all()
    |> Map.new()
  end

  defp owned_tickets_by_tier_for_users(users, event_id, tier_ids) do
    users
    |> owned_tickets_by_tier_for_users_query(event_id, tier_ids)
    |> Repo.all()
    |> attribute_owned_tickets_to_users(users)
  end

  defp attribute_owned_tickets_to_users(rows, users) do
    users_by_id = Map.new(users, &{&1.id, true})

    user_ids_by_email =
      users
      |> Enum.flat_map(fn user ->
        case user.email do
          email when is_binary(email) and email != "" ->
            [{Ysc.Accounts.Email.normalize(email), user.id}]

          _ ->
            []
        end
      end)
      |> Map.new()

    Enum.reduce(rows, %{}, fn {user_id, guest_email, tier_id, count}, acc ->
      ids =
        [
          Map.has_key?(users_by_id, user_id) && user_id,
          user_ids_by_email[guest_email]
        ]
        |> Enum.filter(& &1)
        |> Enum.uniq()

      Enum.reduce(ids, acc, fn id, acc ->
        tiers = Map.get(acc, id, %{})
        Map.put(acc, id, Map.update(tiers, tier_id, count, &(&1 + count)))
      end)
    end)
  end

  defp owned_tickets_by_tier_query(user_id, event_id, tier_ids, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    include_user_pending? = Keyword.get(opts, :include_user_pending, false)

    email =
      case Keyword.get(opts, :email) do
        email when is_binary(email) and email != "" ->
          Ysc.Accounts.Email.normalize(email)

        _ ->
          nil
      end

    pending_hold =
      dynamic(
        [t, o],
        t.status == :pending and o.status == :pending and o.expires_at > ^now
      )

    user_clause =
      cond do
        is_nil(user_id) ->
          dynamic([_t, _o], false)

        include_user_pending? ->
          dynamic(
            [t, o],
            t.user_id == ^user_id and
              (t.status == :confirmed or ^pending_hold)
          )

        true ->
          dynamic([t, _o], t.user_id == ^user_id and t.status == :confirmed)
      end

    guest_clause =
      if email do
        # `guest_email` is canonicalized on write (`TicketOrder.guest_create_changeset/2`
        # / `Email.normalize/1`), and `email` is already normalized above. Equality
        # can use `ticket_orders (guest_email, event_id)` instead of wrapping the
        # column in CASE/regexp, which forced a seq scan. Finding 103 still holds:
        # Gmail dots, plus-tags, and googlemail.com collapse before this query.
        dynamic(
          [t, o],
          not is_nil(o.guest_email) and o.guest_email == ^email and
            (t.status == :confirmed or ^pending_hold)
        )
      else
        dynamic([_t, _o], false)
      end

    buyer_clause = dynamic([t, o], ^user_clause or ^guest_clause)

    from(t in Ticket,
      join: o in TicketOrder,
      on: o.id == t.ticket_order_id,
      where: t.event_id == ^event_id and t.ticket_tier_id in ^tier_ids,
      where: ^buyer_clause,
      group_by: t.ticket_tier_id,
      select: {t.ticket_tier_id, count(t.id)}
    )
  end

  defp owned_tickets_by_tier_for_users_query(
         users,
         event_id,
         tier_ids,
         opts \\ []
       ) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    user_ids = Enum.map(users, & &1.id)

    emails =
      users
      |> Enum.flat_map(fn user ->
        case user.email do
          email when is_binary(email) and email != "" ->
            [Ysc.Accounts.Email.normalize(email)]

          _ ->
            []
        end
      end)
      |> Enum.uniq()

    pending_hold =
      dynamic(
        [t, o],
        t.status == :pending and o.status == :pending and o.expires_at > ^now
      )

    user_clause =
      dynamic(
        [t, _o],
        t.user_id in ^user_ids and t.status == :confirmed
      )

    guest_clause =
      if emails == [] do
        dynamic([_t, _o], false)
      else
        dynamic(
          [t, o],
          not is_nil(o.guest_email) and o.guest_email in ^emails and
            (t.status == :confirmed or ^pending_hold)
        )
      end

    buyer_clause = dynamic([t, o], ^user_clause or ^guest_clause)

    from(t in Ticket,
      join: o in TicketOrder,
      on: o.id == t.ticket_order_id,
      where: t.event_id == ^event_id and t.ticket_tier_id in ^tier_ids,
      where: ^buyer_clause,
      group_by: [t.user_id, o.guest_email, t.ticket_tier_id],
      select: {t.user_id, o.guest_email, t.ticket_tier_id, count(t.id)}
    )
  end

  defp validate_tier_capacity(
         tier_id,
         requested_quantity,
         tiers_by_id,
         sold_counts
       ) do
    case Map.get(tiers_by_id, tier_id) do
      nil ->
        :error

      tier ->
        if TicketTierHelpers.donation_tier?(tier) do
          :ok
        else
          available = get_available_tier_quantity(tier, sold_counts)

          if available == :unlimited or requested_quantity <= available do
            :ok
          else
            :error
          end
        end
    end
  end

  defp non_donation_ticket_quantity(ticket_selections, tiers_by_id) do
    Enum.reduce(ticket_selections, 0, fn {tier_id, quantity}, acc ->
      tier = Map.get(tiers_by_id, tier_id)

      if TicketTierHelpers.donation_tier?(tier) do
        acc
      else
        acc + quantity
      end
    end)
  end

  defp get_available_tier_quantity(%TicketTier{quantity: nil}, _sold_counts),
    do: :unlimited

  defp get_available_tier_quantity(%TicketTier{quantity: 0}, _sold_counts),
    do: :unlimited

  defp get_available_tier_quantity(
         %TicketTier{id: tier_id, quantity: total_quantity},
         sold_counts
       ) do
    sold_count = Map.get(sold_counts, tier_id, 0)
    max(0, total_quantity - sold_count)
  end

  defp batch_load_tiers_for_capacity([]), do: %{}

  defp batch_load_tiers_for_capacity(tier_ids) do
    from(tt in TicketTier, where: tt.id in ^tier_ids)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp batch_count_sold_tickets_for_tiers([]), do: %{}

  defp batch_count_sold_tickets_for_tiers(tier_ids) do
    from(t in Ticket,
      where:
        t.ticket_tier_id in ^tier_ids and t.status in [:confirmed, :pending],
      group_by: t.ticket_tier_id,
      select: {t.ticket_tier_id, count(t.id)}
    )
    |> Ysc.Waitlist.Holds.where_takes_seat()
    |> Repo.all()
    |> Map.new()
  end

  defp within_event_capacity?(%Event{max_attendees: nil}, _), do: true

  defp within_event_capacity?(
         %Event{max_attendees: max_attendees} = event,
         requested_quantity
       ) do
    current_attendees = count_confirmed_tickets_for_event(event.id)
    current_attendees + requested_quantity <= max_attendees
  end

  defp validate_fulfillable_order_status(ticket_order) do
    case Repo.get(TicketOrder, ticket_order.id) do
      %{status: status} when status in [:pending, :expired] ->
        :ok

      _ ->
        {:error, :cannot_complete_order}
    end
  end

  defp validate_expired_order_fulfillment_capacity(ticket_order) do
    case Repo.get(TicketOrder, ticket_order.id) do
      # The seats are the offer's, checked when the tickets are swapped.
      %{waitlist_offer_id: offer_id} when not is_nil(offer_id) ->
        :ok

      %{status: :expired, user_id: user_id, event_id: event_id} = expired_order ->
        ticket_selections = expired_ticket_selections(expired_order.id)

        if map_size(ticket_selections) == 0 do
          :ok
        else
          BookingLocker.validate_fulfillment_capacity(
            user_id,
            event_id,
            ticket_selections,
            expired_fulfillment_capacity_opts(event_id)
          )
        end

      _ ->
        :ok
    end
  end

  # Door sales (#1186) create pending tickets *after* the event has started
  # (`bypass_guards: true`). If TimeoutWorker expires that cart and Stripe
  # later reports a succeeded PaymentIntent, late-payment recovery must not
  # re-apply the web-checkout "event in past" / capacity guards — those
  # reject a charge that already went through, and
  # `maybe_refund_unfulfilled_ticket_payment/3` only auto-refunds
  # `:amount_mismatch`. Web checkout cannot create pending tickets for an
  # in-progress event, and the public UI closes sales at start, so skipping
  # here does not reopen self-service overbooking.
  defp expired_fulfillment_capacity_opts(event_id) do
    case Repo.get(Event, event_id) do
      %Event{} = event ->
        if EventDateTime.in_past?(event) do
          [skip_sale_guards: true, skip_capacity: true]
        else
          []
        end

      _ ->
        []
    end
  end

  defp expired_ticket_selections(ticket_order_id) do
    from(t in Ticket,
      where: t.ticket_order_id == ^ticket_order_id and t.status == :expired,
      select: {t.ticket_tier_id, count(t.id)},
      group_by: t.ticket_tier_id
    )
    |> Repo.all()
    |> Map.new()
  end

  defp validate_payment_intent(payment_intent, ticket_order) do
    metadata = payment_intent.metadata || %{}

    metadata_order_id =
      Map.get(metadata, "ticket_order_id") ||
        Map.get(metadata, :ticket_order_id)

    metadata_user_id =
      Map.get(metadata, "user_id") || Map.get(metadata, :user_id)

    expected_amount = fulfillment_expected_amount_cents(ticket_order)

    cond do
      payment_intent.status != "succeeded" ->
        {:error, :payment_not_succeeded}

      to_string(metadata_order_id || "") != to_string(ticket_order.id) ->
        {:error, :payment_metadata_mismatch}

      to_string(metadata_user_id || "") != to_string(ticket_order.user_id) ->
        {:error, :payment_metadata_mismatch}

      payment_intent.amount != expected_amount ->
        {:error, :amount_mismatch}

      true ->
        :ok
    end
  end

  defp fulfillment_expected_amount_cents(ticket_order) do
    {:ok, total, _} = recalculate_pending_order_pricing(ticket_order)
    MoneyHelper.money_to_cents(total)
  end

  @refundable_unfulfilled_ticket_errors ~w(amount_mismatch waitlist_ticket_gone)a

  @doc """
  Refunds a captured Stripe payment when ticket fulfillment fails and the
  order remains uncompleted (for example, tier prices changed during checkout).

  On a successful refund the pending/expired order is cancelled locally
  (`reconcile_with_stripe: false`): the PaymentIntent has already succeeded, so
  Stripe-first cancel would try to fulfill again instead of releasing seats.
  """
  def maybe_refund_unfulfilled_ticket_payment(
        %TicketOrder{} = ticket_order,
        %Stripe.PaymentIntent{} = payment_intent,
        reason
      ) do
    require Ysc.Logging

    normalized_reason = normalize_ticket_fulfillment_failure_reason(reason)

    if refund_unfulfilled_ticket_payment?(
         ticket_order,
         payment_intent,
         normalized_reason
       ) do
      case Refunds.refund_captured_payment(
             payment_intent,
             "ticket",
             normalized_reason,
             ticket_order_id: ticket_order.id
           ) do
        {:ok, refund} ->
          _ =
            release_unfulfilled_refunded_ticket_order(
              ticket_order,
              normalized_reason
            )

          {:ok, refund}

        {:error, _} = error ->
          error
      end
    else
      :skipped
    end
  end

  defp refund_unfulfilled_ticket_payment?(
         %TicketOrder{} = ticket_order,
         %Stripe.PaymentIntent{} = payment_intent,
         reason
       ) do
    payment_intent.status == "succeeded" and
      ticket_order.status in [:pending, :expired] and
      reason in @refundable_unfulfilled_ticket_errors
  end

  # Stripe will not cancel a succeeded PaymentIntent. After the captured charge
  # is refunded the pending seats must be released locally so they stop counting
  # toward capacity and the member can start a new cart. Cabin HoldExpiry
  # already refunds *and* releases on payment_amount_mismatch.
  defp release_unfulfilled_refunded_ticket_order(
         %TicketOrder{} = ticket_order,
         reason
       ) do
    cancel_ticket_order(
      ticket_order,
      unfulfilled_ticket_release_reason(reason),
      reconcile_with_stripe: false
    )
  end

  defp unfulfilled_ticket_release_reason(:amount_mismatch),
    do: "Payment amount mismatch"

  defp unfulfilled_ticket_release_reason(:waitlist_ticket_gone),
    do: "Waitlist ticket no longer available"

  defp unfulfilled_ticket_release_reason(reason) when is_atom(reason),
    do: "Unfulfilled ticket:#{reason}"

  defp normalize_ticket_fulfillment_failure_reason({:error, reason}),
    do: normalize_ticket_fulfillment_failure_reason(reason)

  defp normalize_ticket_fulfillment_failure_reason(reason) when is_atom(reason),
    do: reason

  defp normalize_ticket_fulfillment_failure_reason(_), do: :unknown

  defp process_ledger_payment(ticket_order, payment_intent) do
    # Use consolidated fee extraction from Stripe.WebhookHandler
    stripe_fee =
      Ysc.Stripe.WebhookHandler.extract_stripe_fee_from_payment_intent(
        payment_intent
      )

    ticket_order = ensure_ticket_order_for_payment(ticket_order)

    # Calculate donation vs regular ticket amounts (returns gross amount, donation, discount)
    {gross_event_amount, donation_amount, discount_amount} =
      calculate_event_and_donation_amounts(ticket_order)

    # If there are donations or discounts, use the mixed payment processor
    if Money.positive?(donation_amount) || Money.positive?(discount_amount) do
      Ledgers.process_event_payment_with_donations_and_discounts(%{
        user_id: ticket_order.user_id,
        total_amount: ticket_order.total_amount,
        gross_event_amount: gross_event_amount,
        event_amount: gross_event_amount,
        donation_amount: donation_amount,
        discount_amount: discount_amount,
        event_id: ticket_order.event_id,
        external_payment_id: payment_intent.id,
        stripe_fee: stripe_fee,
        description: "Event tickets - Order #{ticket_order.reference_id}",
        payment_method_id:
          extract_payment_method_id(payment_intent, ticket_order.user_id),
        ticket_order_id: ticket_order.id
      })
    else
      # No donations or discounts, use regular event payment processing
      Ledgers.process_payment(%{
        user_id: ticket_order.user_id,
        amount: ticket_order.total_amount,
        entity_type: :event,
        entity_id: ticket_order.event_id,
        external_payment_id: payment_intent.id,
        stripe_fee: stripe_fee,
        description: "Event tickets - Order #{ticket_order.reference_id}",
        property: nil,
        payment_method_id:
          extract_payment_method_id(payment_intent, ticket_order.user_id)
      })
    end
  end

  # Calculate event revenue amount and donation amount from ticket order
  # Returns {gross_event_amount, donation_amount, discount_amount}
  # gross_event_amount is the amount before discounts (for ledger tracking)
  def calculate_event_and_donation_amounts(ticket_order) do
    if ticket_order && Ecto.assoc_loaded?(ticket_order.tickets) &&
         ticket_order.tickets do
      # Calculate non-donation ticket costs (regular event revenue) - gross amount before discounts
      gross_event_amount =
        ticket_order.tickets
        |> Enum.filter(fn t ->
          tier_type = t.ticket_tier.type

          tier_type != "donation" && tier_type != :donation &&
            tier_type != "free" &&
            tier_type != :free
        end)
        |> Enum.reduce(Money.new(0, :USD), fn ticket, acc ->
          case Ticket.list_price(ticket) do
            nil ->
              acc

            price when is_struct(price, Money) ->
              case Money.add(acc, price) do
                {:ok, new_total} -> new_total
                _ -> acc
              end

            _ ->
              acc
          end
        end)

      # Calculate discount amount from fulfilled reservations and discounts
      # returned to the buyer after selling a ticket on the waitlist
      discount_amount = calculate_order_discount(ticket_order)

      # Calculate donation amount (total - event amount after discounts)
      net_event_amount =
        case Money.sub(gross_event_amount, discount_amount) do
          {:ok, amount} -> amount
          _ -> gross_event_amount
        end

      donation_amount =
        case Money.sub(ticket_order.total_amount, net_event_amount) do
          {:ok, amount} -> amount
          _ -> Money.new(0, :USD)
        end

      {gross_event_amount, donation_amount, discount_amount}
    else
      # If we can't load tickets, assume all is event revenue
      {ticket_order.total_amount, Money.new(0, :USD), Money.new(0, :USD)}
    end
  end

  defp calculate_order_discount(ticket_order) do
    if Waitlist.Checkout.waitlist_order?(ticket_order) do
      {_total, discount} = Waitlist.Checkout.order_pricing(ticket_order)
      discount
    else
      Money.add!(
        calculate_discount_from_reservations(ticket_order),
        Waitlist.Discounts.amount_for_order(
          ticket_order.id,
          ticket_order.tickets
        )
      )
    end
  end

  # Calculate total discount amount from fulfilled reservations for a ticket order
  defp calculate_discount_from_reservations(ticket_order) do
    import Ecto.Query
    alias Ysc.Events.TicketReservation

    # Get all fulfilled reservations for this ticket order
    fulfilled_reservations =
      TicketReservation
      |> where(
        [tr],
        tr.ticket_order_id == ^ticket_order.id and tr.status == "fulfilled"
      )
      |> preload([:ticket_tier])
      |> Repo.all()

    # Calculate total discount amount
    fulfilled_reservations
    |> Enum.reduce(Money.new(0, :USD), fn reservation, acc ->
      discount_amount =
        ReservationDiscount.amount(
          reservation.ticket_tier.price,
          reservation.quantity,
          reservation.discount_percentage
        )

      case Money.add(acc, discount_amount) do
        {:ok, new_total} -> new_total
        {:error, _} -> acc
      end
    end)
  end

  # Guest orders have no account to save a payment method to.
  defp extract_payment_method_id(_payment_intent, nil), do: nil

  defp extract_payment_method_id(payment_intent, user_id) do
    require Ysc.Logging

    case payment_intent.payment_method do
      nil ->
        Ysc.Logging.info("No payment method found in payment intent",
          payment_intent_id: payment_intent.id
        )

        nil

      payment_method_id when is_binary(payment_method_id) ->
        # Retrieve the full payment method from Stripe
        case Ysc.Stripe.RetryHelper.stripe_retry(fn ->
               stripe_payment_method_module().retrieve(payment_method_id)
             end) do
          {:ok, stripe_payment_method} ->
            user = Ysc.Accounts.get_user!(user_id)

            # Sync the payment method to our database
            case Ysc.Payments.sync_payment_method_from_stripe(
                   user,
                   stripe_payment_method
                 ) do
              {:ok, payment_method} ->
                Ysc.Logging.info(
                  "Successfully synced payment method for ticket payment",
                  payment_method_id: payment_method.id,
                  stripe_payment_method_id: payment_method_id,
                  user_id: user_id
                )

                payment_method.id

              {:error, reason} ->
                Ysc.Logging.warning(
                  "Failed to sync payment method for ticket payment",
                  stripe_payment_method_id: payment_method_id,
                  user_id: user_id,
                  error: inspect(reason)
                )

                nil
            end

          {:error, error} ->
            Ysc.Logging.warning("Failed to retrieve payment method from Stripe",
              payment_method_id: payment_method_id,
              payment_intent_id: payment_intent.id,
              error: error.message
            )

            nil
        end

      _ ->
        nil
    end
  end

  # Signals the new sold counts here rather than in each caller: an order can be
  # finished by a second fulfiller, or fail later at the ledger step, with the
  # tickets already confirmed.
  defp confirm_tickets(ticket_order) do
    now = DateTime.utc_now()

    {count, _} =
      from(t in Ticket,
        where:
          t.ticket_order_id == ^ticket_order.id and
            t.status in [:pending, :expired]
      )
      |> Repo.update_all(set: [status: :confirmed, updated_at: now])

    PricePaid.record_for_order(ticket_order.id)

    if count > 0 do
      Waitlist.event_changed(ticket_order.event_id)
      broadcast_ticket_availability_update(ticket_order.event_id)
    end

    :ok
  end

  ## PubSub Functions

  @doc """
  Subscribe to ticket-related events.
  """
  def subscribe do
    Phoenix.PubSub.subscribe(Ysc.PubSub, topic())
  end

  @doc """
  Subscribe to ticket events for a specific user.
  """
  def subscribe(user_id) do
    Phoenix.PubSub.subscribe(Ysc.PubSub, topic(user_id))
  end

  @doc """
  Subscribe to ticket events for a specific event.
  """
  def subscribe_event(event_id) do
    Phoenix.PubSub.subscribe(Ysc.PubSub, topic_event(event_id))
  end

  defp topic do
    "tickets"
  end

  defp topic(user_id) do
    "tickets:user:#{user_id}"
  end

  defp topic_event(event_id) do
    "tickets:event:#{event_id}"
  end

  defp broadcast_to_user(user_id, event) do
    topic_name = topic(user_id)
    require Ysc.Logging

    Ysc.Logging.info("Broadcasting to user topic",
      user_id: user_id,
      topic: topic_name,
      event_type: event.__struct__,
      event_data: inspect(event, limit: :infinity)
    )

    result =
      Phoenix.PubSub.broadcast(Ysc.PubSub, topic_name, {__MODULE__, event})

    Ysc.Logging.info("PubSub broadcast result",
      user_id: user_id,
      topic: topic_name,
      result: result
    )

    result
  end

  defp broadcast_to_event(event_id, event) do
    topic_name = topic_event(event_id)
    require Ysc.Logging

    Ysc.Logging.info("Broadcasting to event topic",
      event_id: event_id,
      topic: topic_name,
      event_type: event.__struct__
    )

    Phoenix.PubSub.broadcast(Ysc.PubSub, topic_name, {__MODULE__, event})
  end

  @doc false
  def broadcast_availability(event_id),
    do: broadcast_ticket_availability_update(event_id)

  # For callers that finish an order inside their own transaction. The signal
  # sent from in there can be read before the commit, so they send it again.
  @doc false
  def broadcast_availability_for_order(ticket_order_id) do
    case Repo.get(TicketOrder, ticket_order_id) do
      %TicketOrder{event_id: event_id} = order ->
        broadcast_availability(event_id)

        if order.waitlist_offer_id && order.status == :completed,
          do: broadcast_tickets_changed(event_id)

        :ok

      nil ->
        :ok
    end
  end

  # Cleanup in a blocked checkout may have fulfilled a paid order, which for a
  # waitlist order is a swap the door list has to show.
  defp broadcast_after_blocked_checkout(event_id) do
    broadcast_ticket_availability_update(event_id)
    broadcast_tickets_changed(event_id)
  end

  defp broadcast_tickets_changed(event_id) do
    Ysc.Scanning.broadcast_checkin(
      event_id,
      %Ysc.MessagePassingEvents.TicketsChanged{event_id: event_id}
    )
  end

  defp broadcast_ticket_availability_update(event_id) do
    Ysc.Events.invalidate_event_caches()

    # Broadcast a simple event to notify all viewers that ticket availability has changed
    event = %Ysc.MessagePassingEvents.TicketAvailabilityUpdated{
      event_id: event_id
    }

    broadcast_to_event(event_id, event)
  end

  @doc """
  Test function to manually broadcast a CheckoutSessionCancelled event.
  This is useful for debugging PubSub connectivity.
  """
  def test_broadcast_checkout_cancelled(user_id) do
    require Ysc.Logging

    Ysc.Logging.info(
      "TEST: Manually broadcasting CheckoutSessionCancelled event",
      user_id: user_id,
      topic: topic(user_id)
    )

    event = %Ysc.MessagePassingEvents.CheckoutSessionCancelled{
      ticket_order: nil,
      user_id: user_id,
      event_id: nil,
      reason: "Manual test broadcast"
    }

    broadcast_to_user(user_id, event)

    Ysc.Logging.info("TEST: Broadcast completed")
    :ok
  end

  @doc """
  Sends a ticket purchase confirmation email for a completed ticket order.
  """
  def send_ticket_confirmation_email(ticket_order) do
    require Ysc.Logging

    ticket_order = ensure_ticket_order_for_email(ticket_order)

    Ysc.Logging.info("Starting ticket confirmation email process",
      ticket_order_id: ticket_order.id,
      user_id: ticket_order.user_id,
      user_email: TicketOrder.buyer_email(ticket_order),
      completed_at: ticket_order.completed_at
    )

    try do
      # Prepare email data
      Ysc.Logging.info(
        "Preparing email data for ticket order #{ticket_order.id}"
      )

      email_data =
        YscWeb.Emails.TicketPurchaseConfirmation.prepare_email_data(
          ticket_order
        )

      Ysc.Logging.info("Email data prepared successfully",
        email_data_keys: Map.keys(email_data)
      )

      # Generate idempotency key
      idempotency_key = "ticket_confirmation_#{ticket_order.id}"

      Ysc.Logging.info("Generated idempotency key: #{idempotency_key}")

      # Schedule the email
      Ysc.Logging.info("Scheduling email with Oban")

      result =
        YscWeb.Emails.Notifier.schedule_email(
          TicketOrder.buyer_email(ticket_order),
          idempotency_key,
          YscWeb.Emails.TicketPurchaseConfirmation.get_subject(email_data),
          "ticket_purchase_confirmation",
          email_data,
          "",
          ticket_order.user_id
        )

      case result do
        %Oban.Job{} = job ->
          Ysc.Logging.info("Ticket confirmation email scheduled successfully",
            ticket_order_id: ticket_order.id,
            user_id: ticket_order.user_id,
            user_email: TicketOrder.buyer_email(ticket_order),
            job_id: job.id,
            idempotency_key: idempotency_key
          )

          send_ticket_recipient_emails(ticket_order)

          :ok

        {:error, reason} ->
          Ysc.Logging.error("Failed to schedule email",
            ticket_order_id: ticket_order.id,
            user_id: ticket_order.user_id,
            error: reason
          )

          :error
      end
    rescue
      error ->
        Ysc.Logging.error("Failed to send ticket confirmation email",
          ticket_order_id: ticket_order.id,
          user_id: ticket_order.user_id,
          user_email: TicketOrder.buyer_email(ticket_order),
          error: error,
          stacktrace: __STACKTRACE__
        )

        :error
    end
  end

  # Everyone whose email was given for a ticket (other than the purchaser)
  # gets their own copy: who it's from, plus the QR code and wallet buttons.
  # Best effort; a failure here must not fail the purchaser's confirmation.
  defp send_ticket_recipient_emails(ticket_order) do
    require Ysc.Logging

    alias YscWeb.Emails.TicketRecipientNotification

    Enum.each(TicketRecipientNotification.recipients(ticket_order), fn
      %{email: email} = recipient ->
        try do
          email_data =
            TicketRecipientNotification.prepare_email_data(
              ticket_order,
              recipient
            )

          result =
            YscWeb.Emails.Notifier.schedule_email(
              email,
              "ticket_recipient_#{ticket_order.id}_#{email_hash(email)}",
              TicketRecipientNotification.get_subject(email_data),
              "ticket_recipient_notification",
              email_data,
              "",
              nil
            )

          case result do
            %Oban.Job{} ->
              :ok

            {:error, reason} ->
              Ysc.Logging.error("Failed to schedule ticket recipient email",
                ticket_order_id: ticket_order.id,
                error: reason
              )
          end
        rescue
          error ->
            Ysc.Logging.error("Failed to send ticket recipient email",
              ticket_order_id: ticket_order.id,
              error: error,
              stacktrace: __STACKTRACE__
            )
        end
    end)
  end

  defp email_hash(email) do
    :crypto.hash(:sha256, email) |> Base.url_encode64(padding: false)
  end

  defp stripe_payment_method_module do
    Application.get_env(
      :ysc,
      :stripe_payment_method_module,
      Stripe.PaymentMethod
    )
  end

  defp event_summary_preload_query do
    from(e in Event, select: struct(e, ^Event.summary_fields()))
  end

  @doc false
  def ci_query_explain_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    list_user_upcoming_ticket_orders_query(
      Fixtures.ulid(),
      Fixtures.now(),
      50
    )
  end

  @doc false
  def ci_query_explain_list_user_past_memory_gallery_ticket_orders_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    list_user_past_memory_gallery_ticket_orders_query(
      Fixtures.ulid(),
      Fixtures.now(),
      12
    )
  end

  @doc false
  def ci_query_explain_list_user_tickets_for_event_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    ulid = Fixtures.ulid()
    list_user_tickets_for_event_query(ulid, ulid)
  end

  @doc false
  def ci_query_explain_list_user_event_tickets_for_page_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    ulid = Fixtures.ulid()
    list_user_event_tickets_for_page_query(ulid, ulid)
  end

  @doc false
  def ci_query_explain_list_user_ticket_orders_paginated_query do
    list_user_ticket_orders_paginated_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_list_tickets_for_admin_query do
    list_tickets_for_admin_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_list_orders_for_event_refund_query do
    list_orders_for_event_refund_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_order_tickets_for_refund_query do
    order_tickets_for_refund_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_refundable_tickets_on_order_query do
    refundable_tickets_on_order_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_cancel_refundable_tickets_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()
    cancel_refundable_tickets_query(ulid, [ulid])
  end

  @doc false
  def ci_query_explain_payment_refunds_count_query do
    payment_refunds_count_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_owned_member_only_tickets_count_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()
    owned_member_only_tickets_count_query(ulid, ulid)
  end

  @doc false
  def ci_query_explain_owned_member_only_tickets_counts_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()
    owned_member_only_tickets_counts_query([ulid], ulid)
  end

  @doc false
  def ci_query_explain_owned_tickets_by_tier_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()

    owned_tickets_by_tier_query(ulid, ulid, [ulid],
      email: Ysc.Ci.QueryExplain.Fixtures.email(),
      now: Ysc.Ci.QueryExplain.Fixtures.now()
    )
  end

  @doc false
  def ci_query_explain_owned_tickets_by_tier_for_users_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()

    owned_tickets_by_tier_for_users_query(
      [%User{id: ulid, email: Ysc.Ci.QueryExplain.Fixtures.email()}],
      ulid,
      [ulid],
      now: Ysc.Ci.QueryExplain.Fixtures.now()
    )
  end

  @doc false
  def ci_query_explain_ticket_order_by_payment_id_query do
    ticket_order_by_payment_id_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_ticket_order_for_checkout_query do
    ticket_order_for_checkout_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_ticket_order_for_confirmation_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()

    dynamic([to], to.id == ^ulid and to.user_id == ^ulid)
    |> ticket_order_for_confirmation_query()
  end

  @doc false
  def ci_query_explain_guest_ticket_order_for_confirmation_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()

    dynamic([to], to.id == ^ulid and is_nil(to.user_id))
    |> ticket_order_for_confirmation_query()
  end

  @doc false
  def ci_query_explain_ticket_order_for_qr_query do
    ulid = Ysc.Ci.QueryExplain.Fixtures.ulid()
    ticket_order_for_qr_query(ulid, ulid)
  end

  @doc false
  def ci_query_explain_ticket_order_for_email_query do
    ticket_order_for_email_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  defp stripe_client do
    Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)
  end
end
