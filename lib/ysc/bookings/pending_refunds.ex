defmodule Ysc.Bookings.PendingRefunds do
  @moduledoc false
  import Ecto.Query, warn: false
  require Ysc.Logging

  alias Ysc.Accounts.User
  alias Ysc.Repo
  alias Stripe
  alias Ysc.Ledgers
  alias Ysc.Refunds
  alias Ysc.Bookings.Booking
  alias Ysc.Bookings.PendingRefund

  # Pending-refunds table: reference, stay dates, total, guest email.
  # Skip rooms, payments, booking JSON, and user hashes/bios.
  @admin_pending_refund_booking_fields [
    :id,
    :reference_id,
    :property,
    :checkin_date,
    :checkout_date,
    :total_price,
    :user_id,
    :status
  ]

  @admin_pending_refund_user_fields [:id, :email]

  @doc """
  Lists pending refunds that require admin review.

  Booking is a slim `select: struct` preload (reference, dates, total,
  property). Member is email-only. Rooms, payments, booking JSON, and
  password hashes are not loaded — the pending-refunds table never shows them.
  """
  def list_pending_refunds do
    list_pending_refunds_query()
    |> Repo.all()
  end

  @doc """
  Pending refunds for one cabin property, used by `AdminBookingsLive`.
  """
  def list_pending_refunds_for_admin(property) do
    property
    |> list_pending_refunds_for_admin_query()
    |> Repo.all()
  end

  @doc """
  Number of pending refunds for one cabin property (admin tab badge).
  """
  def count_pending_refunds_for_property(property) do
    property
    |> pending_refunds_count_for_property_query()
    |> Repo.one() || 0
  end

  @doc """
  Pending refund counts keyed by property, for the admin property tab badges.
  Properties with none pending are absent.
  """
  def pending_refunds_counts_by_property do
    pending_refunds_counts_by_property_query()
    |> Repo.all()
    |> Map.new()
  end

  defp pending_refunds_count_for_property_query(property) do
    from(pr in PendingRefund,
      join: b in assoc(pr, :booking),
      where: pr.status == :pending,
      where: b.property == ^property,
      select: count(pr.id)
    )
  end

  defp pending_refunds_counts_by_property_query do
    from(pr in PendingRefund,
      join: b in assoc(pr, :booking),
      where: pr.status == :pending,
      group_by: b.property,
      select: {b.property, count(pr.id)}
    )
  end

  @doc false
  def ci_query_explain_count_for_property_query do
    pending_refunds_count_for_property_query(:tahoe)
  end

  @doc false
  def ci_query_explain_counts_by_property_query do
    pending_refunds_counts_by_property_query()
  end

  defp list_pending_refunds_query do
    from(pr in PendingRefund,
      where: pr.status == :pending,
      order_by: [asc: pr.inserted_at],
      preload: [booking: ^admin_pending_refund_booking_preload_query()]
    )
  end

  @doc false
  def list_pending_refunds_for_admin_query(property) do
    from(pr in PendingRefund,
      join: b in assoc(pr, :booking),
      where: pr.status == :pending,
      where: b.property == ^property,
      order_by: [asc: pr.inserted_at],
      preload: [booking: ^admin_pending_refund_booking_preload_query()]
    )
  end

  defp admin_pending_refund_booking_preload_query do
    from(b in Booking,
      select: struct(b, ^@admin_pending_refund_booking_fields),
      preload: [user: ^admin_pending_refund_user_preload_query()]
    )
  end

  defp admin_pending_refund_user_preload_query do
    from(u in User, select: struct(u, ^@admin_pending_refund_user_fields))
  end

  @doc """
  Returns pending refund counts for the admin dashboard: total and per property.
  """
  def pending_refunds_dashboard_summary do
    counts =
      from(pr in PendingRefund,
        join: b in assoc(pr, :booking),
        where: pr.status == :pending,
        group_by: b.property,
        select: {b.property, count(pr.id)}
      )
      |> Repo.all()
      |> Map.new()

    tahoe = Map.get(counts, :tahoe, 0)
    clear_lake = Map.get(counts, :clear_lake, 0)

    %{
      total: tahoe + clear_lake,
      tahoe: tahoe,
      clear_lake: clear_lake
    }
  end

  @doc """
  Gets a pending refund by ID with all associations preloaded.
  """
  def get_pending_refund!(id) do
    import Ecto.Query

    from(pr in PendingRefund,
      where: pr.id == ^id,
      preload: [:booking, :payment, :reviewed_by]
    )
    |> Repo.one!()
  end

  @doc """
  Approves and processes a pending refund.

  The admin can specify a different refund amount than the policy amount.
  If no admin_refund_amount is provided, the policy_refund_amount is used.

  ## Parameters
  - `pending_refund`: The pending refund to approve
  - `admin_refund_amount`: Optional custom refund amount (defaults to policy amount)
  - `admin_notes`: Optional notes from the admin
  - `reviewed_by`: The admin user approving the refund

  ## Returns
  - `{:ok, pending_refund, stripe_refund_id}` if successful. When the approved
    amount rounds to **zero** cents, Stripe is not called and the third value is
    `nil` (ledger refund records are not created).
  - `{:error, :invalid_refund_amount}` when the approved amount is negative.
  - `{:error, {:exceeds_refundable, remaining}}` when the approved amount is
    more than is left on the payment; nothing is claimed or sent to Stripe.
  - `{:error, reason}` if processing fails
  """
  def approve_pending_refund(
        pending_refund,
        admin_refund_amount \\ nil,
        admin_notes \\ nil,
        reviewed_by
      ) do
    alias Ysc.MoneyHelper

    pending_refund = Repo.get!(PendingRefund, pending_refund.id)

    # Use admin amount if provided, otherwise use policy amount (rounded to USD cents)
    refund_amount = admin_refund_amount || pending_refund.policy_refund_amount

    refund_amount =
      case Money.round(refund_amount) do
        %Money{} = rounded -> rounded
        {:error, _} -> refund_amount
      end

    refund_reason =
      if admin_notes do
        "Booking cancellation refund (admin approved): #{admin_notes}. Policy amount: #{MoneyHelper.format_money!(pending_refund.policy_refund_amount)}, Refunded amount: #{MoneyHelper.format_money!(refund_amount)}."
      else
        "Booking cancellation refund (admin approved). Policy amount: #{MoneyHelper.format_money!(pending_refund.policy_refund_amount)}, Refunded amount: #{MoneyHelper.format_money!(refund_amount)}."
      end

    # Get the payment to find the payment intent ID
    payment = Repo.get!(Ysc.Ledgers.Payment, pending_refund.payment_id)

    if payment.external_payment_id && payment.external_provider == :stripe do
      refund_amount_cents = Ysc.MoneyHelper.money_to_cents(refund_amount)

      cond do
        refund_amount_cents < 0 ->
          Ysc.Logging.error(
            "Negative pending refund amount rejected",
            pending_refund_id: pending_refund.id,
            payment_id: payment.id,
            refund_amount_cents: refund_amount_cents
          )

          {:error, :invalid_refund_amount}

        refund_amount_cents == 0 ->
          if pending_refund.status != :pending do
            {:error,
             {:refund_failed, "Pending refund is not awaiting approval"}}
          else
            # Policy or admin amount is $0.00 — approve administratively; no Stripe charge-back.
            Ysc.Logging.info(
              "Pending refund approved with no Stripe refund (zero approved amount)",
              pending_refund_id: pending_refund.id,
              payment_id: payment.id
            )

            updated_pending_refund =
              pending_refund
              |> PendingRefund.changeset(%{
                status: :approved,
                admin_refund_amount: refund_amount,
                admin_notes: admin_notes,
                reviewed_by_id: reviewed_by.id,
                reviewed_at: DateTime.utc_now()
              })
              |> Repo.update!()

            {:ok, updated_pending_refund, nil}
          end

        true ->
          with :ok <- ensure_refundable(pending_refund, payment, refund_amount) do
            approve_pending_refund_with_stripe(
              pending_refund,
              payment,
              refund_amount,
              refund_amount_cents,
              refund_reason,
              admin_notes,
              reviewed_by
            )
          end
      end
    else
      {:error,
       {:refund_failed,
        "Payment does not have a valid Stripe payment intent ID"}}
    end
  end

  # Refuse before claiming the pending refund or calling Stripe when the amount
  # is more than is left on the payment, as `Ysc.Refunds.issue/4` does for
  # direct refunds. Only a first attempt is checked. A refund that is
  # `:processing` or `:approved`, or that was already sent to Stripe once
  # (`stripe_attempted_at`) and reset to `:pending` after an error, is a retry
  # whose own refund may already be booked (the webhook records it even when the
  # response was lost), so it would be refused against itself. Retries go to
  # Stripe with the same idempotency key, which replays the original refund,
  # and the ledger books it once by its external id.
  defp ensure_refundable(
         %PendingRefund{status: :pending, stripe_attempted_at: nil},
         payment,
         %Money{} = refund_amount
       ) do
    remaining = Ledgers.refundable_amount(payment)

    if refund_amount.currency == remaining.currency and
         Money.compare!(refund_amount, remaining) == :gt do
      Ysc.Logging.warning(
        "Pending refund approval exceeds the refundable amount",
        payment_id: payment.id,
        refund_amount: Money.to_string!(refund_amount),
        remaining: Money.to_string!(remaining)
      )

      {:error, {:exceeds_refundable, remaining}}
    else
      :ok
    end
  end

  defp ensure_refundable(_pending_refund, _payment, _refund_amount), do: :ok

  defp approve_pending_refund_with_stripe(
         pending_refund,
         payment,
         refund_amount,
         refund_amount_cents,
         refund_reason,
         admin_notes,
         reviewed_by
       ) do
    pending_refund = Repo.get!(PendingRefund, pending_refund.id)

    case pending_refund.status do
      :approved ->
        {:ok, pending_refund,
         latest_stripe_refund_external_id_for_payment(payment.id)}

      :pending ->
        case claim_pending_refund_processing(pending_refund.id) do
          {:claimed, pr} ->
            finalize_stripe_pending_refund_approval(
              pr,
              payment,
              refund_amount,
              refund_amount_cents,
              refund_reason,
              admin_notes,
              reviewed_by
            )

          {:skipped, pr} ->
            case pr.status do
              :approved ->
                {:ok, pr,
                 latest_stripe_refund_external_id_for_payment(payment.id)}

              :processing ->
                finalize_stripe_pending_refund_approval(
                  pr,
                  payment,
                  refund_amount,
                  refund_amount_cents,
                  refund_reason,
                  admin_notes,
                  reviewed_by
                )

              :pending ->
                {:error,
                 {:refund_failed,
                  "Could not claim pending refund for processing"}}

              _ ->
                {:error, {:refund_failed, "Invalid pending refund status"}}
            end
        end

      :processing ->
        finalize_stripe_pending_refund_approval(
          pending_refund,
          payment,
          refund_amount,
          refund_amount_cents,
          refund_reason,
          admin_notes,
          reviewed_by
        )

      _ ->
        {:error, {:refund_failed, "Pending refund is not awaiting approval"}}
    end
  end

  defp claim_pending_refund_processing(pending_refund_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)
    attempted_at = DateTime.truncate(now, :second)

    {count, _} =
      from(pr in PendingRefund,
        where: pr.id == ^pending_refund_id and pr.status == :pending
      )
      |> Repo.update_all(
        set: [
          status: :processing,
          updated_at: now,
          stripe_attempted_at: attempted_at
        ]
      )

    pr = Repo.get!(PendingRefund, pending_refund_id)

    if count == 1 do
      {:claimed, pr}
    else
      {:skipped, pr}
    end
  end

  defp reset_pending_refund_after_stripe_failure(pending_refund_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    Repo.update_all(
      from(pr in PendingRefund,
        where: pr.id == ^pending_refund_id and pr.status == :processing
      ),
      set: [status: :pending, updated_at: now]
    )
  end

  defp finalize_stripe_pending_refund_approval(
         pending_refund,
         payment,
         refund_amount,
         refund_amount_cents,
         refund_reason,
         admin_notes,
         reviewed_by
       ) do
    pending_refund = Repo.get!(PendingRefund, pending_refund.id)

    cond do
      pending_refund.status == :approved ->
        {:ok, pending_refund,
         latest_stripe_refund_external_id_for_payment(payment.id)}

      pending_refund.status != :processing ->
        {:error, {:refund_failed, "Pending refund is not in processing state"}}

      true ->
        idempotency_key = "approve_pending_refund_#{pending_refund.id}"

        case Refunds.create_stripe_refund(
               payment.external_payment_id,
               refund_amount_cents,
               refund_reason,
               idempotency_key: idempotency_key
             ) do
          {:ok, stripe_refund} ->
            ledger_result =
              Ledgers.process_refund(%{
                payment_id: payment.id,
                refund_amount: refund_amount,
                reason: refund_reason,
                external_refund_id: stripe_refund.id
              })

            changes =
              PendingRefund.changeset(pending_refund, %{
                status: :approved,
                admin_refund_amount: refund_amount,
                admin_notes: admin_notes,
                reviewed_by_id: reviewed_by.id,
                reviewed_at: DateTime.utc_now()
              })

            case Repo.update(changes) do
              {:ok, updated_pending_refund} ->
                log_ledger_result(
                  ledger_result,
                  pending_refund,
                  payment,
                  stripe_refund
                )

                {:ok, updated_pending_refund, stripe_refund.id}

              {:error, _} ->
                reloaded = Repo.get!(PendingRefund, pending_refund.id)

                if reloaded.status == :approved do
                  log_ledger_result(
                    ledger_result,
                    pending_refund,
                    payment,
                    stripe_refund
                  )

                  {:ok, reloaded, stripe_refund.id}
                else
                  {:error,
                   {:refund_failed,
                    "Could not finalize approved pending refund"}}
                end
            end

          {:error, reason} ->
            _ = reset_pending_refund_after_stripe_failure(pending_refund.id)
            {:error, {:refund_failed, reason}}
        end
    end
  end

  defp latest_stripe_refund_external_id_for_payment(payment_id) do
    from(r in Ysc.Ledgers.Refund,
      where: r.payment_id == ^payment_id,
      where: r.external_provider == :stripe,
      where: not is_nil(r.external_refund_id),
      order_by: [desc: r.inserted_at],
      limit: 1,
      select: r.external_refund_id
    )
    |> Repo.one()
  end

  @doc """
  Rejects a pending refund.

  ## Parameters
  - `pending_refund`: The pending refund to reject
  - `admin_notes`: Optional notes explaining why the refund was rejected
  - `reviewed_by`: The admin user rejecting the refund

  ## Returns
  - `{:ok, pending_refund}` if successful
  - `{:error, reason}` if update fails
  """
  def reject_pending_refund(pending_refund, admin_notes \\ nil, reviewed_by) do
    pending_refund
    |> PendingRefund.changeset(%{
      status: :rejected,
      admin_notes: admin_notes,
      reviewed_by_id: reviewed_by.id,
      reviewed_at: DateTime.utc_now()
    })
    |> Repo.update()
  end

  defp log_ledger_result(ledger_result, pending_refund, payment, stripe_refund) do
    case ledger_result do
      {:ok, _} ->
        Ysc.Logging.info("Refund processed successfully in ledger",
          pending_refund_id: pending_refund.id,
          payment_id: payment.id,
          stripe_refund_id: stripe_refund.id
        )

      {:error, {:already_processed, _, _}} ->
        # Refund was already processed (likely by webhook) - this is fine
        Ysc.Logging.info("Refund already processed in ledger (idempotency)",
          pending_refund_id: pending_refund.id,
          payment_id: payment.id,
          stripe_refund_id: stripe_refund.id
        )

      {:error, reason} ->
        # Log error but don't fail - refund was created in Stripe
        Ysc.Logging.warning(
          "Failed to process refund in ledger (refund created in Stripe)",
          pending_refund_id: pending_refund.id,
          payment_id: payment.id,
          stripe_refund_id: stripe_refund.id,
          error: inspect(reason)
        )
    end
  end

  @doc false
  def ci_query_explain_query do
    list_pending_refunds_query()
  end
end
