defmodule Ysc.Stripe.WebhookHandler do
  @moduledoc """
  Handles incoming webhook events from Stripe.

  Processes various Stripe webhook event types including subscriptions,
  payments, invoices, and customer updates.

  ## Critical Guarantees

  This module provides the following guarantees for webhook processing:

  ### 1. Event Storage Guarantee
  - Webhooks are ALWAYS stored in the database before Stripe receives a success response
  - If storage fails, Stripe receives an error and will retry
  - Duplicate webhooks are detected and handled idempotently

  ### 2. Transactional Processing
  - All webhook handlers run inside database transactions
  - If processing succeeds, the webhook is marked as :processed atomically
  - If processing fails, ALL database changes are rolled back
  - Partial success is impossible - either everything succeeds or everything fails

  ### 3. External API Call Safety
  - Stripe API calls are made BEFORE entering transactions when possible
  - This prevents long-running transactions from holding database locks
  - Email sending is moved to async jobs to prevent failures from affecting processing

  ### 4. Nested Transactions
  - Many operations use nested transactions (e.g., Ledgers.process_payment)
  - Ecto handles these as savepoints, which is safe
  - If an inner transaction fails, the outer transaction also rolls back

  ## Error Handling

  - Network/API errors: Webhook marked as failed, can be retried
  - Data validation errors: Webhook marked as failed, logged to Sentry
  - Duplicate events: Idempotent handling based on external IDs

  ## Stripe payout webhooks (`payout.paid`)

  When application config `:process_stripe_payout_webhooks` is `false` (set at
  runtime via `STRIPE_PROCESS_PAYOUT_WEBHOOKS` in `config/runtime.exs` outside `:test`),
  payout webhooks are acknowledged without creating ledger payouts or QuickBooks jobs.
  In `:test`, that env var is ignored and `config/test.exs` keeps processing enabled unless
  a test temporarily overrides `Application.get_env/3`.

  The webhook only records the payout in the ledger. Linking its payments and
  refunds (one Stripe call per balance transaction) and the QuickBooks sync
  check run afterwards in `YscWeb.Workers.StripePayoutLinkWorker`, outside the
  webhook transaction.

  ## Important Notes

  - Never return success (:ok) unless the webhook event is stored in the database
  - Always use transactions for multi-step database operations
  - External API calls should be minimized within transactions
  - Email sending must be async to prevent cascading failures
  """
  require Ysc.Logging

  import Ecto.Query, warn: false

  alias Ysc.Customers
  alias Ysc.Subscriptions
  alias Ysc.Ledgers
  alias Ysc.MoneyHelper
  alias Ysc.Repo
  alias Ysc.Accounts
  alias Ysc.Bookings.MembershipFreeNight
  alias Ysc.Stripe.PaymentIntentHelpers

  # Maximum age for webhook events (5 minutes in seconds)
  @webhook_max_age_seconds 300

  defp stripe_client do
    Application.get_env(:ysc, :stripe_client, Ysc.StripeClient)
  end

  # Optional override for tests: when set, get_webhook_event_by_provider_and_event_id
  # in the duplicate-rescue path uses this module (e.g. to simulate "not found").
  defp webhooks_context do
    Application.get_env(:ysc, :webhooks_context, Ysc.Webhooks)
  end

  @doc """
  Handles a Stripe event.

  Live deliveries are rejected when older than #{@webhook_max_age_seconds}
  seconds (replay protection). Pass `replay: true` for an event we already
  stored and verified, as `YscWeb.Workers.WebhookRetryWorker` does; the age check
  is skipped, since a retry is by definition older than that.
  """
  def handle_event(event, opts \\ []) do
    require Ysc.Logging

    if wordpress_originated_event?(event) do
      Ysc.Logging.info("Skipping WordPress-originated Stripe webhook",
        event_id: event.id,
        event_type: event.type
      )

      :ok
    else
      Ysc.Logging.info("Processing Stripe webhook event",
        event_id: event.id,
        event_type: event.type
      )

      # Emit telemetry event for webhook received
      :telemetry.execute(
        [:ysc, :payments, :stripe_webhook_received],
        %{count: 1},
        %{
          event_id: event.id,
          event_type: event.type
        }
      )

      start_time = System.monotonic_time()

      # Check for replay attacks - reject webhooks older than 5 minutes
      result =
        case check_webhook_age(event, Keyword.get(opts, :replay, false)) do
          :ok ->
            process_webhook(event)

          {:error, :webhook_too_old} = error ->
            Ysc.Logging.warning(
              "Rejecting old webhook event (possible replay attack)",
              event_id: event.id,
              event_type: event.type,
              event_created: event.created,
              age_seconds:
                DateTime.diff(
                  DateTime.utc_now(),
                  DateTime.from_unix!(event.created)
                )
            )

            error
        end

      # Emit telemetry event for webhook processing duration
      duration = System.monotonic_time() - start_time
      duration_ms = System.convert_time_unit(duration, :native, :millisecond)

      :telemetry.execute(
        [:ysc, :payments, :stripe_webhook_processing_duration],
        %{duration: duration_ms},
        %{
          event_id: event.id,
          event_type: event.type,
          status: if(match?(:ok, result), do: "success", else: "failure")
        }
      )

      result
    end
  end

  # Normalizes currency strings to atoms safely, preventing atom exhaustion
  # Supports common Stripe currencies
  defp normalize_currency("usd"), do: :USD
  defp normalize_currency("eur"), do: :EUR
  defp normalize_currency("gbp"), do: :GBP
  defp normalize_currency("cad"), do: :CAD
  defp normalize_currency("aud"), do: :AUD
  defp normalize_currency("jpy"), do: :JPY
  defp normalize_currency("sek"), do: :SEK
  defp normalize_currency("nok"), do: :NOK
  defp normalize_currency("dkk"), do: :DKK
  defp normalize_currency("nzd"), do: :NZD
  defp normalize_currency("chf"), do: :CHF
  defp normalize_currency("mxn"), do: :MXN
  defp normalize_currency("brl"), do: :BRL
  defp normalize_currency("ars"), do: :ARS
  defp normalize_currency("clp"), do: :CLP

  defp normalize_currency(currency) when is_binary(currency) do
    # For unknown currencies, try to use existing atom
    # This will raise if the atom doesn't exist, which is safer than creating new atoms
    String.to_existing_atom(String.upcase(currency))
  rescue
    # Default to USD if currency atom doesn't exist
    ArgumentError -> :USD
  end

  # Only put datetime in map when value is present. Used to avoid overwriting
  # existing subscription period dates with nil when Stripe sends null
  # (e.g. when subscription is attached to a schedule for scheduled downgrades).
  defp maybe_put_datetime(map, _key, nil), do: map

  defp maybe_put_datetime(map, key, unix_ts) when is_integer(unix_ts) do
    Map.put(map, key, DateTime.from_unix!(unix_ts))
  end

  # Check if webhook is within acceptable age
  defp check_webhook_age(_event, true), do: :ok

  defp check_webhook_age(event, false) do
    event_timestamp = DateTime.from_unix!(event.created)
    current_time = DateTime.utc_now()
    age_seconds = DateTime.diff(current_time, event_timestamp)

    if age_seconds > @webhook_max_age_seconds do
      {:error, :webhook_too_old}
    else
      :ok
    end
  end

  # Returns true for events that originated from the WordPress/WooCommerce site.
  # WooCommerce injects site_url and order_key (with a "wc_order_" prefix) into
  # payment intent metadata. These fields are never set by this application, so
  # they are reliable discriminators regardless of which domain this site uses.
  defp wordpress_originated_event?(event) do
    metadata =
      case event do
        %{data: %{object: %{metadata: m}}} when is_map(m) -> m
        _ -> %{}
      end

    Map.get(metadata, "site_url") == "https://ysc.org" or
      String.starts_with?(Map.get(metadata, "order_key", ""), "wc_order_")
  end

  # Process webhook after age validation
  defp process_webhook(event) do
    require Ysc.Logging

    # CRITICAL: Write the webhook event to the database first
    # This ensures we ALWAYS have a record of the webhook, even if processing fails
    # We only return :ok to Stripe if we successfully store the event
    try do
      Ysc.Webhooks.create_webhook_event!(%{
        provider: "stripe",
        event_id: event.id,
        event_type: event.type,
        payload: stripe_event_to_map(event)
      })

      # Lock and process the newly created event
      case Ysc.Webhooks.lock_webhook_event_by_provider_and_event_id(
             "stripe",
             event.id
           ) do
        {:ok, webhook_event} ->
          Ysc.Logging.info("Locked newly created webhook event for processing",
            event_id: event.id,
            event_type: event.type
          )

          # Process in a separate function that handles its own errors
          # The webhook is stored, so we can safely return :ok to Stripe
          # even if processing fails (we'll mark it as failed for retry)
          process_webhook_event(webhook_event, event)

          :ok

        {:error, :already_processing} ->
          # Another process locked it first, that's fine - event is stored
          Ysc.Logging.info(
            "Newly created webhook event already being processed by another process",
            event_id: event.id,
            event_type: event.type
          )

          :ok

        {:error, :not_found} ->
          # This should never happen - we just created it!
          # This is a critical error, but event is stored so we return :ok
          Ysc.Logging.error(
            "Newly created webhook event not found after creation",
            event_id: event.id,
            event_type: event.type,
            extra: %{
              event_id: event.id,
              event_type: event.type
            },
            tags: %{
              webhook_provider: "stripe",
              event_type: event.type,
              error_type: "webhook_not_found"
            }
          )

          {:error, :webhook_not_found}
      end
    rescue
      Ysc.Webhooks.DuplicateWebhookEventError ->
        # Event already exists - this is a duplicate webhook delivery from Stripe
        # Check if it's already processed or being processed
        case webhooks_context().get_webhook_event_by_provider_and_event_id(
               "stripe",
               event.id
             ) do
          nil ->
            # Race condition: event was just deleted or something very wrong happened.
            # Return error so Stripe retries - we cannot be sure the event was processed.
            Ysc.Logging.error(
              "Webhook event not found after duplicate error - race condition",
              event_id: event.id,
              event_type: event.type,
              extra: %{
                event_id: event.id,
                event_type: event.type
              },
              tags: %{
                webhook_provider: "stripe",
                event_type: event.type,
                error_type: "webhook_not_found_after_duplicate"
              }
            )

            {:error, :webhook_not_found_after_duplicate}

          webhook_event ->
            # Event exists, check its state
            case webhook_event.state do
              :processed ->
                # Already processed successfully
                Ysc.Logging.info("Duplicate webhook already processed",
                  event_id: event.id,
                  event_type: event.type
                )

                :ok

              :failed ->
                # Previous processing failed, try to lock and reprocess
                Ysc.Logging.info(
                  "Duplicate webhook previously failed, attempting reprocessing",
                  event_id: event.id,
                  event_type: event.type
                )

                case Ysc.Webhooks.lock_webhook_event_by_provider_and_event_id(
                       "stripe",
                       event.id
                     ) do
                  {:ok, locked_webhook_event} ->
                    process_webhook_event(locked_webhook_event, event)
                    :ok

                  {:error, :already_processing} ->
                    Ysc.Logging.info("Failed webhook already being reprocessed",
                      event_id: event.id
                    )

                    :ok

                  {:error, :not_found} ->
                    # State changed, assume another process handled it
                    :ok
                end

              :processing ->
                # Currently being processed by another process
                Ysc.Logging.info("Duplicate webhook currently being processed",
                  event_id: event.id,
                  event_type: event.type
                )

                :ok

              :pending ->
                # Still pending, try to lock and process
                Ysc.Logging.info(
                  "Duplicate webhook still pending, attempting to process",
                  event_id: event.id,
                  event_type: event.type
                )

                case Ysc.Webhooks.lock_webhook_event_by_provider_and_event_id(
                       "stripe",
                       event.id
                     ) do
                  {:ok, locked_webhook_event} ->
                    process_webhook_event(locked_webhook_event, event)
                    :ok

                  {:error, :already_processing} ->
                    Ysc.Logging.info(
                      "Pending webhook locked by another process",
                      event_id: event.id
                    )

                    :ok

                  {:error, :not_found} ->
                    # State changed, assume processed
                    :ok
                end
            end
        end
    end
  end

  # CRITICAL: Processes a webhook event with transactional guarantees
  #
  # This function wraps the entire webhook handling in a database transaction to ensure:
  # 1. If handler succeeds, webhook state is marked as :processed (atomic)
  # 2. If handler fails, all database changes are rolled back AND webhook state is marked as :failed
  # 3. Partial success is impossible - either everything succeeds or everything fails
  #
  # IMPORTANT NOTES:
  # - Many handler functions also use transactions (e.g., Ledgers.process_payment)
  # - Ecto treats nested transactions as savepoints, which is safe
  # - External API calls (Stripe) should happen BEFORE database operations when possible
  #   to avoid holding transactions open during slow API calls
  # - Email sending has been moved to async jobs to prevent failures from affecting processing
  #
  # Used by the live webhook endpoint and by Ysc.Stripe.WebhookReconciliationWorker.
  @doc false
  def process_webhook_event(webhook_event, event) do
    require Ysc.Logging

    # Stripe reads happen before the webhook transaction so a slow Payment Link
    # or fee lookup does not hold a database connection.
    Ysc.Stripe.DonationPaymentLink.prefetch_paid_session(event)

    # CRITICAL: Use a transaction to ensure atomicity
    # Either the handler succeeds AND state is marked processed, or both rollback
    result =
      Repo.transaction(fn ->
        try do
          # Fetch fresh webhook_event within transaction by ID to avoid stale entry errors
          # Note: webhook_event passed in may have stale state (:pending) from before lock
          case Repo.get(Ysc.Webhooks.WebhookEvent, webhook_event.id) do
            nil ->
              # Webhook was deleted or doesn't exist - this shouldn't happen
              Ysc.Logging.error(
                "Webhook event not found within transaction",
                webhook_event_id: webhook_event.id,
                event_id: event.id,
                event_type: event.type
              )

              Repo.rollback(:webhook_not_found)

            webhook_event_fresh ->
              # Process the webhook event
              # The handle function should return {:ok, result} or :ok
              handle_result = handle(event.type, event.data.object)

              # If we get here, processing succeeded
              # Now mark as processed in the same transaction
              case Ysc.Webhooks.update_webhook_state(
                     webhook_event_fresh,
                     :processed
                   ) do
                {:ok, _updated_webhook} ->
                  Ysc.Logging.info("Webhook event processed successfully",
                    event_id: event.id,
                    event_type: event.type
                  )

                  handle_result

                {:error, changeset} ->
                  # Failed to mark as processed - rollback everything
                  Ysc.Logging.error(
                    "Failed to mark webhook as processed after successful handling",
                    event_id: event.id,
                    event_type: event.type,
                    errors: inspect(changeset.errors)
                  )

                  # Rollback the transaction
                  Repo.rollback(:failed_to_mark_processed)
              end
          end
        rescue
          error ->
            # Processing failed - rollback the transaction
            Ysc.Logging.warning(
              "Webhook event processing failed, rolling back transaction",
              event_id: event.id,
              event_type: event.type,
              error: Exception.message(error)
            )

            # Rollback everything that happened in the handler
            Repo.rollback({:handler_error, error, __STACKTRACE__})
        end
      end)

    # Handle transaction result
    case result do
      {:ok, _handle_result} ->
        # Success - webhook processed and marked as such. Tell the Tahoe page
        # now that the transaction is committed, so its fund progress bar
        # re-reads the new donation.
        Ysc.Stripe.DonationPaymentLink.broadcast_after_commit(event)
        broadcast_ticket_availability_after_commit(event)
        :ok

      {:error, :webhook_not_found} ->
        # Webhook disappeared during processing - mark as failed if we can find it
        Ysc.Logging.error("Webhook disappeared during transaction",
          event_id: event.id,
          webhook_event_id: webhook_event.id
        )

        # Try to find and mark as failed
        case Repo.get(Ysc.Webhooks.WebhookEvent, webhook_event.id) do
          nil ->
            # Can't find it - just log and return ok
            Ysc.Logging.error("Cannot mark webhook as failed - not found",
              event_id: event.id
            )

            raise "Webhook not found after transaction rollback"

          webhook_event_fresh ->
            Ysc.Webhooks.update_webhook_state(webhook_event_fresh, :failed)
        end

        :ok

      {:error, {:handler_error, error, stacktrace}} ->
        # Handler failed - mark webhook as failed (outside transaction)
        # After transaction rollback, fetch fresh webhook state by provider+event_id
        case Ysc.Webhooks.get_webhook_event_by_provider_and_event_id(
               "stripe",
               event.id
             ) do
          nil ->
            # Webhook not found - may have been deleted or transaction fully rolled back
            # This shouldn't happen in normal operation
            Ysc.Logging.error(
              "Cannot mark webhook as failed - webhook record not found after transaction rollback",
              event_id: event.id,
              event_type: event.type,
              error: Exception.message(error),
              note:
                "Webhook was stored initially but not found after rollback - check database constraints",
              extra: %{
                event_id: event.id,
                event_type: event.type,
                webhook_event_id: webhook_event.id,
                error_message: Exception.message(error),
                note: "Original webhook_event.id: #{webhook_event.id}"
              },
              tags: %{
                webhook_provider: "stripe",
                event_type: event.type,
                error_type: "webhook_not_found_after_rollback"
              }
            )

            raise "Webhook not found after transaction rollback"

          webhook_event_fresh ->
            # Mark as failed so it can be retried
            Ysc.Webhooks.update_webhook_state(webhook_event_fresh, :failed)

            Ysc.Logging.warning(
              "Webhook event processing failed, marked as failed",
              event_id: event.id,
              event_type: event.type,
              webhook_state: webhook_event_fresh.state,
              error: Exception.message(error)
            )

            # Report to Sentry with full context
            Ysc.Logging.error(
              "Webhook event processing failed, marked as failed",
              event_id: event.id,
              event_type: event.type,
              webhook_state: webhook_event_fresh.state,
              error: Exception.message(error),
              stacktrace: stacktrace
            )
        end

        :ok

      {:error, :failed_to_mark_processed} ->
        # Couldn't mark as processed - mark as failed
        # Fetch fresh version by provider and event_id (safer after rollback)
        case Ysc.Webhooks.get_webhook_event_by_provider_and_event_id(
               "stripe",
               event.id
             ) do
          nil ->
            Ysc.Logging.error(
              "Cannot mark webhook as failed - not found after mark-processed failure",
              event_id: event.id,
              event_type: event.type
            )

            raise "Webhook not found after mark-processed failure"

          webhook_event_fresh ->
            Ysc.Webhooks.update_webhook_state(webhook_event_fresh, :failed)

            Ysc.Logging.error(
              "Webhook processing succeeded but failed to mark as processed",
              event_id: event.id,
              event_type: event.type,
              extra: %{
                event_id: event.id,
                event_type: event.type,
                webhook_event_id: webhook_event.id
              }
            )
        end

        :ok

      {:error, other_error} ->
        # Unknown error - mark as failed
        # Fetch fresh version by provider and event_id
        case Ysc.Webhooks.get_webhook_event_by_provider_and_event_id(
               "stripe",
               event.id
             ) do
          nil ->
            Ysc.Logging.error(
              "Cannot mark webhook as failed - not found after unknown error",
              event_id: event.id,
              event_type: event.type,
              error: inspect(other_error),
              extra: %{
                event_id: event.id,
                event_type: event.type,
                webhook_event_id: webhook_event.id,
                error: inspect(other_error)
              }
            )

            raise "Webhook not found after unknown error"

          webhook_event_fresh ->
            Ysc.Webhooks.update_webhook_state(webhook_event_fresh, :failed)

            Ysc.Logging.error("Webhook transaction failed with unknown error",
              event_id: event.id,
              event_type: event.type,
              error: inspect(other_error),
              extra: %{
                event_id: event.id,
                event_type: event.type,
                webhook_event_id: webhook_event.id,
                error: inspect(other_error)
              }
            )
        end

        :ok
    end
  end

  defp handle("customer.deleted", %Stripe.Customer{} = event) do
    user = Ysc.Accounts.get_user_from_stripe_id(event.id)

    if user do
      # CRITICAL: Wrap subscription cancellations in transaction
      # Either all subscriptions are cancelled, or none are
      Repo.transaction(fn ->
        subscriptions = Customers.subscriptions(user)

        Enum.each(subscriptions, fn subscription ->
          case Subscriptions.mark_as_cancelled(subscription) do
            {:ok, _} ->
              :ok

            {:error, reason} ->
              Ysc.Logging.error(
                "Failed to cancel subscription in customer.deleted",
                subscription_id: subscription.id,
                user_id: user.id,
                customer_id: event.id,
                error: inspect(reason)
              )

              # Rollback all cancellations if any fail
              Repo.rollback(:failed_to_cancel_subscription)
          end
        end)

        Ysc.Logging.info("All subscriptions cancelled for deleted customer",
          user_id: user.id,
          customer_id: event.id,
          subscriptions_count: length(subscriptions)
        )
      end)
    end

    :ok
  end

  defp handle("customer.created", %Stripe.Customer{} = event) do
    # Try to find user by user_id in metadata first, then by email
    user =
      case event.metadata do
        %{"user_id" => user_id_str} when is_binary(user_id_str) ->
          Ysc.Accounts.get_user(user_id_str)

        _ ->
          # Fallback to finding by email
          case event.email do
            nil -> nil
            email -> Ysc.Accounts.get_user_by_email(email)
          end
      end

    if user do
      if is_nil(user.stripe_id) do
        # User doesn't have stripe_id set, update it
        changeset =
          Ysc.Accounts.User.update_user_changeset(user, %{stripe_id: event.id})

        case Repo.update(changeset) do
          {:ok, updated_user} ->
            Ysc.Logging.info("Successfully linked Stripe customer to user",
              user_id: user.id,
              stripe_customer_id: event.id,
              method:
                if(event.metadata["user_id"],
                  do: "user_id_metadata",
                  else: "email"
                )
            )

            {:ok, updated_user}

          {:error, changeset} ->
            Ysc.Logging.error("Failed to update user with stripe_id",
              user_id: user.id,
              stripe_customer_id: event.id,
              changeset_errors: inspect(changeset.errors)
            )

            # Return :error instead of {:error, changeset} as Stripe webhook plug expects
            # {:ok, term}, :ok, {:error, reason}, or :error
            :error
        end
      else
        # User already has stripe_id set
        Ysc.Logging.info("User already has Stripe customer ID, skipping update",
          user_id: user.id,
          existing_stripe_id: user.stripe_id,
          webhook_stripe_id: event.id
        )

        :ok
      end
    else
      Ysc.Logging.warning("No user found for customer.created webhook",
        stripe_customer_id: event.id,
        email: event.email,
        user_id_metadata: event.metadata["user_id"]
      )

      :ok
    end
  end

  defp handle("customer.updated", %Stripe.Customer{} = event) do
    user = Ysc.Accounts.get_user_from_stripe_id(event.id)

    if user do
      # Sync default payment method from Stripe so our DB matches. When the user
      # adds a new PM we set default in Stripe; this webhook ensures we also have
      # it as default locally (avoids "none selected" if LiveView and other webhooks
      # race).
      stripe_default_pm = get_stripe_customer_default_payment_method(event)

      if stripe_default_pm do
        case Ysc.Payments.get_payment_method_by_provider(
               :stripe,
               stripe_default_pm
             ) do
          nil ->
            Ysc.Logging.warning(
              "customer.updated: Stripe default payment method not found locally",
              user_id: user.id,
              stripe_payment_method_id: stripe_default_pm
            )

          local_pm ->
            case Ysc.Payments.set_default_payment_method(user, local_pm) do
              {:ok, _} -> :ok
              {:error, _} -> :ok
            end
        end
      end
    end

    :ok
  end

  defp handle("customer.subscription.created", %Stripe.Subscription{} = event) do
    if event.metadata["wp_migration"] == "true" do
      :ok
    else
      if event.status in ["active", "trialing"] do
        customer =
          resolve_user_for_customer(event.customer, event.metadata["user_id"])

        if customer do
          case Subscriptions.create_subscription_from_stripe(customer, event) do
            {:ok, _subscription} ->
              :ok

            {:error, reason} ->
              Ysc.Logging.error(
                "Failed to create subscription from customer.subscription.created",
                stripe_customer_id: event.customer,
                stripe_subscription_id: event.id,
                error: inspect(reason)
              )

              # Raise to mark webhook as failed and rollback - a silently
              # dropped subscription create is the same class of bug this
              # module exists to prevent (see the nil-customer raise below).
              raise "Failed to create subscription: #{inspect(reason)}"
          end
        else
          Ysc.Logging.error(
            "No user found for customer.subscription.created (checked customer_id and metadata.user_id)",
            stripe_customer_id: event.customer,
            stripe_subscription_id: event.id
          )

          # Raise to mark webhook as failed and rollback - missing user is a critical error
          raise "No user found for customer_id: #{event.customer}"
        end
      end

      :ok
    end
  end

  defp handle("customer.subscription.deleted", %Stripe.Subscription{} = event) do
    subscription = Subscriptions.get_subscription_by_stripe_id(event.id)

    if subscription do
      # Schedule the re-engagement email in the same DB transaction as
      # mark_as_cancelled so a transient Oban insert failure rolls back and
      # Stripe retries the webhook (idempotent by membership_ended key).
      user = Ysc.Accounts.get_user_email_identity(subscription.user_id)

      result =
        Ecto.Multi.new()
        |> YscWeb.Emails.MembershipEnded.maybe_schedule_email_multi(
          :membership_ended_email,
          user,
          subscription
        )
        |> Ecto.Multi.run(:cancelled, fn _repo, _changes ->
          Subscriptions.mark_as_cancelled(subscription)
        end)
        |> Repo.transaction()

      case result do
        {:ok, _} ->
          :ok

        {:error, _op, reason, _changes} ->
          Ysc.Logging.error(
            "Failed to cancel subscription / schedule membership ended email",
            subscription_id: subscription.id,
            error: inspect(reason)
          )

          Repo.rollback(reason)
      end
    end

    :ok
  end

  defp handle("customer.subscription.updated", %Stripe.Subscription{} = event) do
    subscription = Subscriptions.get_subscription_by_stripe_id(event.id)

    # If we don't have the subscription locally (e.g. we deleted it when it went
    # incomplete_expired, then it was reactivated in Stripe), create it when status
    # is now active or trialing so the user gets their membership back.
    subscription =
      if subscription do
        subscription
      else
        maybe_recreate_subscription_from_updated_event(event)
      end

    if subscription do
      status = event.status

      if status == "incomplete_expired" do
        # CRITICAL: Wrap in transaction to ensure cache invalidation and deletion are atomic
        Repo.transaction(fn ->
          # Invalidate cache before deleting
          if subscription.user_id do
            Ysc.Accounts.MembershipCache.invalidate_user(subscription.user_id)
          end

          case Subscriptions.delete_subscription(subscription) do
            {:ok, _} ->
              :ok

            {:error, reason} ->
              Ysc.Logging.error(
                "Failed to delete incomplete_expired subscription",
                subscription_id: subscription.id,
                error: inspect(reason)
              )

              Repo.rollback(:failed_to_delete_subscription)
          end
        end)
      else
        # CRITICAL: Do not resurrect a locally-terminal subscription from a
        # stale/out-of-order subscription.updated (status still active/etc.).
        # Admin cancel-and-refund (`CancelAndRefund` / `cancel_immediately`)
        # marks the row cancelled while Stripe is already canceled; a delayed
        # or retried "active" update within the 5-minute webhook age window
        # would otherwise restore membership access for the rest of the period
        # even though Stripe will never charge again. A real new membership is
        # always a new Stripe subscription id (created/recreate paths).
        if terminal_local_subscription_status?(subscription.stripe_status) and
             non_terminal_stripe_subscription_status?(event.status) do
          Ysc.Logging.warning(
            "Skipping subscription.updated that would resurrect a terminal subscription",
            subscription_id: subscription.id,
            stripe_subscription_id: event.id,
            local_stripe_status: subscription.stripe_status,
            event_status: event.status
          )

          :ok
        else
          apply_subscription_updated(subscription, event)
        end
      end
    end

    :ok
  end

  # Grouped subscription_schedule handlers
  defp handle(
         "subscription_schedule.created",
         %Stripe.SubscriptionSchedule{} = _schedule
       ),
       do: :ok

  defp handle(
         "subscription_schedule.updated",
         %Stripe.SubscriptionSchedule{} = _schedule
       ),
       do: :ok

  defp handle(
         "subscription_schedule.released",
         %Stripe.SubscriptionSchedule{} = _schedule
       ),
       do: :ok

  defp handle(
         "subscription_schedule.canceled",
         %Stripe.SubscriptionSchedule{} = _schedule
       ),
       do: :ok

  defp handle(
         "payment_method.attached",
         %Stripe.PaymentMethod{} = payment_method
       ) do
    user = Ysc.Accounts.get_user_from_stripe_id(payment_method.customer)

    if user do
      case Ysc.Payments.sync_payment_method_from_stripe(user, payment_method) do
        {:ok, payment_method_record} ->
          # If LiveView tagged this PM as "set as default", ensure it is default
          # (handles webhook arriving before/after LiveView and avoids race)
          maybe_set_default_from_metadata(
            user,
            payment_method,
            payment_method_record
          )

          :ok

        {:error, _} ->
          # Still log the error but don't fail the webhook
          Ysc.Logging.warning(
            "Failed to upsert payment method from Stripe webhook",
            user_id: user.id,
            payment_method_id: payment_method.id
          )
      end
    end

    :ok
  end

  defp handle(
         "payment_method.detached",
         %Stripe.PaymentMethod{} = payment_method
       ) do
    case Ysc.Payments.get_payment_method_by_provider(:stripe, payment_method.id) do
      nil ->
        :ok

      existing_payment_method ->
        Ysc.Payments.delete_payment_method(existing_payment_method)
    end

    :ok
  end

  defp handle(
         "payment_method.updated",
         %Stripe.PaymentMethod{} = payment_method
       ) do
    user = Ysc.Accounts.get_user_from_stripe_id(payment_method.customer)

    if user do
      case Ysc.Payments.sync_payment_method_from_stripe(user, payment_method) do
        {:ok, payment_method_record} ->
          maybe_set_default_from_metadata(
            user,
            payment_method,
            payment_method_record
          )

          :ok

        {:error, _} ->
          :ok
      end
    end

    :ok
  end

  defp handle("setup_intent.created", %Stripe.SetupIntent{} = setup_intent) do
    require Ysc.Logging

    Ysc.Logging.info("Setup intent created",
      setup_intent_id: setup_intent.id,
      user_id: setup_intent.customer
    )

    :ok
  end

  defp handle("setup_intent.succeeded", %Stripe.SetupIntent{} = setup_intent) do
    user = Ysc.Accounts.get_user_from_stripe_id(setup_intent.customer)

    if user && setup_intent.payment_method do
      # When setup intent succeeds, the payment method should already be handled by payment_method.attached
      # If it's not found, it will be handled when payment_method.attached is received
      case Ysc.Payments.get_payment_method_by_provider(
             :stripe,
             setup_intent.payment_method
           ) do
        nil ->
          # Payment method not found in our system yet, it will be handled by payment_method.attached
          :ok

        _payment_method_record ->
          # Payment method exists, default setting is already handled by upsert_payment_method_from_stripe
          :ok
      end
    end

    :ok
  end

  defp handle("invoice.payment_action_required", %Stripe.Invoice{} = _invoice) do
    :ok
  end

  # Handle invoice.payment.failed (with dots) - newer Stripe API format
  defp handle("invoice.payment.failed", %Stripe.Invoice{} = invoice) do
    # Convert Stripe struct to map and call the map handler
    invoice_map = %{
      id: invoice.id,
      customer: invoice.customer,
      subscription: invoice.subscription,
      billing_reason: Map.get(invoice, :billing_reason),
      collection_method: Map.get(invoice, :collection_method),
      lines: invoice.lines
    }

    handle("invoice.payment.failed", invoice_map)
  end

  # Handle invoice.payment_failed (with underscore) - older Stripe API format
  defp handle("invoice.payment_failed", %Stripe.Invoice{} = invoice) do
    # Convert Stripe struct to map and call the map handler
    invoice_map = %{
      id: invoice.id,
      customer: invoice.customer,
      subscription: invoice.subscription,
      billing_reason: Map.get(invoice, :billing_reason),
      collection_method: Map.get(invoice, :collection_method),
      lines: invoice.lines
    }

    handle("invoice.payment.failed", invoice_map)
  end

  # Handle invoice.payment_failed (with underscore) - map format
  defp handle("invoice.payment_failed", invoice) when is_map(invoice) do
    # Route to the same handler as invoice.payment.failed
    handle("invoice.payment.failed", invoice)
  end

  defp handle("invoice.payment.failed", invoice) when is_map(invoice) do
    require Ysc.Logging

    invoice_id = invoice[:id] || invoice["id"]
    customer_id = invoice[:customer] || invoice["customer"]
    subscription_id_raw = invoice[:subscription] || invoice["subscription"]
    billing_reason = invoice[:billing_reason] || invoice["billing_reason"]

    Ysc.Logging.info("Handling invoice.payment.failed webhook",
      invoice_id: invoice_id,
      customer_id: customer_id,
      subscription_id: subscription_id_raw,
      billing_reason: billing_reason,
      invoice_keys: Map.keys(invoice)
    )

    # Check if this is a subscription invoice (membership)
    subscription_id = resolve_subscription_id(invoice)

    case subscription_id do
      nil ->
        # Not a subscription invoice, skip
        Ysc.Logging.info(
          "Invoice payment failed is not for a subscription, skipping",
          invoice_id: invoice_id,
          customer_id: customer_id,
          subscription_id_from_invoice: subscription_id_raw,
          billing_reason: billing_reason
        )

        :ok

      subscription_id ->
        user = Accounts.get_user_from_stripe_id(customer_id)

        if user do
          # Determine if this is a renewal (not the initial subscription creation)
          # subscription_create = initial payment, subscription_cycle = renewal payment
          is_renewal =
            billing_reason == "subscription_cycle" ||
              billing_reason == "subscription_update"

          # Get membership type from subscription
          membership_type =
            get_membership_type_from_subscription_id(subscription_id)

          Ysc.Logging.info("Processing membership payment failure",
            invoice_id: invoice_id,
            user_id: user.id,
            subscription_id: subscription_id,
            membership_type: membership_type,
            is_renewal: is_renewal,
            billing_reason: billing_reason
          )

          if !wp_migration_event?(subscription_id) do
            enqueue_membership_payment_failure_email(
              user,
              membership_type,
              is_renewal,
              invoice_id,
              billing_reason,
              invoice[:collection_method] || invoice["collection_method"]
            )
          end

          # If this is a renewal payment failure, check if subscription should be expired
          # and immediately invalidate cache to revoke access
          if is_renewal do
            subscription =
              Subscriptions.get_subscription_by_stripe_id(subscription_id)

            if subscription do
              # Check if subscription is expired or should be expired
              if Subscriptions.cancelled?(subscription) or
                   not Subscriptions.active?(subscription) do
                # Invalidate membership cache to ensure immediate access revocation
                Ysc.Accounts.MembershipCache.invalidate_user(user.id)

                Ysc.Logging.info(
                  "Renewal payment failed and subscription expired, cache invalidated",
                  user_id: user.id,
                  subscription_id: subscription_id,
                  invoice_id: invoice_id
                )
              end
            end
          end

          :ok
        else
          Ysc.Logging.warning("No user found for invoice payment failure",
            invoice_id: invoice_id,
            customer_id: customer_id,
            subscription_id: subscription_id
          )

          :ok
        end
    end
  end

  defp handle("invoice.payment_succeeded", %Stripe.Invoice{} = invoice) do
    # Convert Stripe struct to map and call the map handler
    invoice_map = %{
      id: invoice.id,
      customer: invoice.customer,
      subscription: invoice.subscription,
      amount_paid: invoice.amount_paid,
      description: invoice.description,
      number: invoice.number,
      charge: Ysc.Stripe.InvoiceHelpers.charge_id(invoice),
      metadata: invoice.metadata,
      billing_reason: Map.get(invoice, :billing_reason),
      collection_method: Map.get(invoice, :collection_method),
      status_transitions: Map.get(invoice, :status_transitions),
      created: Map.get(invoice, :created)
    }

    handle("invoice.payment_succeeded", invoice_map)
  end

  defp handle("invoice.payment_succeeded", invoice) when is_map(invoice) do
    require Ysc.Logging

    # This webhook is specifically for subscription payments
    # It's more reliable than payment_intent.succeeded for subscription billing
    # Handle both atom and string keys for compatibility
    subscription_id = resolve_subscription_id(invoice)

    case subscription_id do
      nil ->
        # Not a subscription invoice, skip
        :ok

      subscription_id ->
        # Get the user from the customer ID. Falls back to the local
        # subscription's user_id when the customer_id doesn't match any
        # user's stripe_id (e.g. the user has a stray duplicate Stripe
        # customer) - the subscription's user_id FK is authoritative
        # regardless of which customer Stripe happens to have billed.
        customer_id = invoice[:customer] || invoice["customer"]
        invoice_id = invoice[:id] || invoice["id"]

        user =
          resolve_user_for_customer(
            customer_id,
            subscription_id
            |> Subscriptions.get_subscription_by_stripe_id()
            |> case do
              %{user_id: user_id} -> user_id
              nil -> nil
            end
          )

        if user do
          # Ahead of the "already recorded" check below: granting is idempotent,
          # and must happen even if another path wrote the ledger payment first.
          free_night? =
            grant_membership_free_night(user, subscription_id, invoice)

          # Check if we already have a payment record for this invoice
          existing_payment = Ledgers.get_payment_by_external_id(invoice_id)

          if existing_payment do
            Ysc.Logging.info("Payment already exists for invoice",
              invoice_id: invoice_id,
              payment_id: existing_payment.id
            )

            :ok
          else
            if wp_migration_event?(subscription_id) do
              Ysc.Logging.info(
                "Skipping payment processing for WP migration subscription",
                invoice_id: invoice_id,
                subscription_id: subscription_id,
                user_id: user.id
              )

              :ok
            else
              # CRITICAL: Pre-fetch data from Stripe BEFORE transaction
              # This avoids holding database transaction open during slow API calls

              # Find or create subscription reference (may fetch from Stripe)
              entity_id =
                find_or_create_subscription_reference(subscription_id, user)

              # Extract stripe fee (may fetch from Stripe)
              stripe_fee = extract_stripe_fee_from_invoice(invoice)

              # Extract payment method (may fetch from Stripe)
              payment_method_id = extract_payment_method_from_invoice(invoice)

              # Now process payment with pre-fetched data
              amount_paid = invoice[:amount_paid] || invoice["amount_paid"]

              billing_reason =
                invoice[:billing_reason] || invoice["billing_reason"]

              description = invoice[:description] || invoice["description"]
              number = invoice[:number] || invoice["number"]

              # For subscription_update (proration), build a clear description so it shows in payment history
              membership_type =
                get_membership_type_from_subscription_id(subscription_id)

              payment_description =
                if billing_reason == "subscription_update" do
                  proration_details =
                    extract_proration_details(invoice, membership_type)

                  build_proration_payment_description(
                    proration_details,
                    membership_type
                  )
                else
                  "Membership payment - #{description || "Invoice #{number}"}"
                end

              payment_attrs = %{
                user_id: user.id,
                amount:
                  Money.new(MoneyHelper.cents_to_dollars(amount_paid), :USD),
                entity_type: :membership,
                entity_id: entity_id,
                external_payment_id: invoice_id,
                stripe_fee: stripe_fee,
                description: payment_description,
                property: nil,
                payment_method_id: payment_method_id
              }

              case Ledgers.process_payment(payment_attrs) do
                {:ok, {payment, _transaction, _entries}} ->
                  Ysc.Logging.info(
                    "Subscription payment processed successfully in ledger",
                    invoice_id: invoice_id,
                    user_id: user.id,
                    subscription_id: subscription_id,
                    entity_id: entity_id
                  )

                  # CRITICAL: Enqueue email sending asynchronously
                  # This ensures email failures don't cause webhook processing to fail
                  billing_reason =
                    invoice[:billing_reason] || invoice["billing_reason"]

                  is_renewal =
                    billing_reason == "subscription_cycle" ||
                      billing_reason == "subscription_update"

                  membership_type =
                    get_membership_type_from_subscription_id(subscription_id)

                  payment_date =
                    case payment.payment_date do
                      %Date{} = date -> date
                      %DateTime{} = datetime -> DateTime.to_date(datetime)
                      _ -> Date.utc_today()
                    end

                  # For subscription updates (upgrades/downgrades), extract proration details
                  proration_details =
                    if billing_reason == "subscription_update" do
                      extract_proration_details(invoice, membership_type)
                    else
                      nil
                    end

                  if !wp_migration_event?(subscription_id) do
                    if is_renewal do
                      enqueue_membership_renewal_success_email(
                        user,
                        membership_type,
                        payment.amount,
                        payment_date,
                        billing_reason,
                        proration_details,
                        free_night?
                      )
                    else
                      paid_elsewhere = false

                      enqueue_membership_payment_confirmation_email(
                        user,
                        membership_type,
                        payment.amount,
                        payment_date,
                        paid_elsewhere,
                        free_night?
                      )
                    end
                  end

                  :ok

                {:error, reason} ->
                  Ysc.Logging.error(
                    "Failed to process subscription payment in ledger",
                    invoice_id: invoice_id,
                    user_id: user.id,
                    subscription_id: subscription_id,
                    error: reason
                  )

                  # Raise error to mark webhook as failed and rollback transaction
                  raise "Failed to process payment: #{inspect(reason)}"
              end
            end
          end
        else
          Ysc.Logging.warning(
            "No user found for invoice payment",
            invoice_id: invoice_id,
            customer_id: customer_id
          )

          # Raise error to mark webhook as failed - missing customer is a critical error
          raise "No user found for customer_id: #{customer_id}"
        end
    end
  end

  defp handle(
         "payment_intent.succeeded",
         %Stripe.PaymentIntent{} = payment_intent
       ) do
    # Convert Stripe struct to map and call the map handler
    payment_intent_map = %{
      id: payment_intent.id,
      status: payment_intent.status,
      customer: payment_intent.customer,
      amount: payment_intent.amount,
      description: payment_intent.description,
      metadata: payment_intent.metadata,
      # latest_charge might not exist on all PaymentIntent structs
      latest_charge: Map.get(payment_intent, :latest_charge)
    }

    handle("payment_intent.succeeded", payment_intent_map)
  end

  defp handle("payment_intent.succeeded", payment_intent)
       when is_map(payment_intent) do
    payment_intent_id = payment_intent_id_from_map(payment_intent)

    cond do
      ticket_order_id_from_payment_intent(payment_intent) ->
        Ysc.Tickets.WebhookHandler.handle_webhook_event(
          "payment_intent.succeeded",
          %{"id" => payment_intent_id}
        )

      merch_order_id_from_payment_intent(payment_intent) ->
        Ysc.Merch.WebhookHandler.handle_webhook_event(
          "payment_intent.succeeded",
          %{"id" => payment_intent_id}
        )

      true ->
        require Ysc.Logging

        Ysc.Logging.info("Payment intent succeeded",
          payment_intent_id: payment_intent_id,
          payment_intent_status:
            Map.get(payment_intent, :status) ||
              Map.get(payment_intent, "status"),
          customer_id:
            Map.get(payment_intent, :customer) ||
              Map.get(payment_intent, "customer")
        )

        :ok
    end
  end

  defp handle("payment_intent.payment_failed", payment_intent)
       when is_map(payment_intent) do
    maybe_handle_ticket_payment_webhook(
      "payment_intent.payment_failed",
      payment_intent
    )
  end

  defp handle("payment_intent.canceled", payment_intent)
       when is_map(payment_intent) do
    maybe_handle_ticket_payment_webhook(
      "payment_intent.canceled",
      payment_intent
    )
  end

  defp handle("payout.paid", %Stripe.Payout{} = payout) do
    # Convert Stripe struct to map and call the map handler
    payout_map = %{
      id: payout.id,
      amount: payout.amount,
      currency: payout.currency,
      status: payout.status,
      arrival_date: payout.arrival_date,
      description: payout.description,
      metadata: payout.metadata
    }

    handle("payout.paid", payout_map)
  end

  defp handle("payout.paid", payout) when is_map(payout) do
    require Ysc.Logging

    payout_id = payout[:id] || payout["id"]

    if Application.get_env(:ysc, :process_stripe_payout_webhooks, true) do
      Ysc.Logging.info("Processing Stripe payout",
        payout_id: payout_id,
        amount: payout[:amount] || payout["amount"],
        currency: payout[:currency] || payout["currency"],
        status: payout[:status] || payout["status"]
      )

      # Check if payout already exists (idempotency)
      case Ledgers.get_payout_by_stripe_id(payout_id) do
        nil ->
          # Payout doesn't exist, process it
          process_new_payout(payout)

        existing_payout ->
          # Payout already exists, skip processing
          Ysc.Logging.info("Payout already processed, skipping (idempotency)",
            payout_id: payout_id,
            existing_payout_id: existing_payout.id
          )

          :ok
      end
    else
      Ysc.Logging.info(
        "Stripe payout webhook processing disabled (STRIPE_PROCESS_PAYOUT_WEBHOOKS), acknowledging only",
        payout_id: payout_id
      )

      :ok
    end
  end

  defp handle("charge.dispute.created", %Stripe.Dispute{} = dispute) do
    require Ysc.Logging

    # Handle chargeback/dispute - you may want to create a liability entry
    Ysc.Logging.info("Chargeback/dispute created",
      dispute_id: dispute.id,
      charge_id: dispute.charge
    )

    # You could add logic here to create ledger entries for disputes
    :ok
  end

  defp handle("charge.refunded", %Stripe.Charge{} = charge) do
    require Ysc.Logging

    Ysc.Logging.info("Charge refunded event received",
      charge_id: charge.id,
      payment_intent_id: charge.payment_intent
    )

    # Note: We prefer to handle refunds via the refund.created webhook
    # which fires for each individual refund. This event can contain
    # multiple refunds, making it harder to track individual refund IDs.
    # However, we'll process it as a fallback in case refund.created is missed.

    # Process each refund individually to ensure proper idempotency
    case charge.refunds do
      %Stripe.List{data: refunds} when is_list(refunds) and refunds != [] ->
        Enum.each(refunds, fn refund ->
          result = process_refund_from_refund_object(refund)

          case result do
            {:error, {:already_processed, _, _}} ->
              Ysc.Logging.debug(
                "Refund already processed (from charge.refunded event)",
                refund_id: Map.get(refund, :id),
                charge_id: charge.id
              )

            _ ->
              :ok
          end
        end)

      _ ->
        Ysc.Logging.warning("No refunds data in charge.refunded event",
          charge_id: charge.id
        )
    end

    :ok
  end

  defp handle("refund.created", %Stripe.Refund{} = refund) do
    require Ysc.Logging

    Ysc.Logging.info("Refund created",
      refund_id: refund.id,
      charge_id: refund.charge,
      amount: refund.amount
    )

    # Process refund in ledger
    result = process_refund_from_refund_object(refund)

    # Handle idempotency case
    case result do
      {:error, {:already_processed, _, _}} ->
        Ysc.Logging.info("Refund already processed, skipping (idempotency)",
          refund_id: refund.id,
          charge_id: refund.charge
        )

      _ ->
        :ok
    end

    :ok
  end

  defp handle("refund.created", refund) when is_map(refund) do
    require Ysc.Logging

    refund_id = refund[:id] || refund["id"]
    charge_id = refund[:charge] || refund["charge"]

    Ysc.Logging.info("Refund created (map)",
      refund_id: refund_id,
      charge_id: charge_id,
      amount: refund[:amount] || refund["amount"]
    )

    # Process refund in ledger
    result = process_refund_from_refund_object(refund)

    # Handle idempotency case
    case result do
      {:error, {:already_processed, _, _}} ->
        Ysc.Logging.info("Refund already processed, skipping (idempotency)",
          refund_id: refund_id,
          charge_id: charge_id
        )

      _ ->
        :ok
    end

    :ok
  end

  defp handle("refund.updated", %Stripe.Refund{} = refund) do
    require Ysc.Logging

    Ysc.Logging.info("Refund updated",
      refund_id: refund.id,
      charge_id: refund.charge,
      amount: refund.amount,
      status: refund.status
    )

    # You could add logic here to update refund status in ledger
    :ok
  end

  defp handle("refund.updated", refund) when is_map(refund) do
    require Ysc.Logging

    refund_id = refund[:id] || refund["id"]
    charge_id = refund[:charge] || refund["charge"]

    Ysc.Logging.info("Refund updated (map)",
      refund_id: refund_id,
      charge_id: charge_id,
      amount: refund[:amount] || refund["amount"],
      status: refund[:status] || refund["status"]
    )

    # You could add logic here to update refund status in ledger
    :ok
  end

  # Stripe Payment Links (donate.stripe.com) complete as Checkout Sessions.
  # Book configured donation links into the ledger; payout linking and refunds
  # then find the payment by its PaymentIntent id.
  defp handle(event_name, session)
       when event_name in [
              "checkout.session.completed",
              "checkout.session.async_payment_succeeded"
            ] and is_map(session) do
    Ysc.Stripe.DonationPaymentLink.book_paid_session(session)
  end

  # A new or edited Payment Link: create its QuickBooks income account up front.
  defp handle(event_name, payment_link)
       when event_name in ["payment_link.created", "payment_link.updated"] and
              is_map(payment_link) do
    Ysc.Stripe.DonationPaymentLink.enqueue_account_setup(payment_link)
  end

  defp handle(event_name, event_object) when is_binary(event_name) do
    # Log unhandled invoice-related events for debugging
    if String.starts_with?(event_name, "invoice.") do
      require Ysc.Logging

      Ysc.Logging.debug("Unhandled invoice webhook event",
        event_type: event_name,
        event_object_type: Map.get(event_object, "object")
      )
    end

    :ok
  end

  defp handle(_event_name, _event_object), do: :ok

  defp get_stripe_customer_default_payment_method(%{invoice_settings: inv})
       when is_map(inv) or is_struct(inv) do
    Map.get(inv, :default_payment_method) ||
      Map.get(inv, "default_payment_method")
  end

  defp get_stripe_customer_default_payment_method(_), do: nil

  # When the LiveView adds a payment method it sets metadata set_as_default: "true"
  # on the PaymentMethod in Stripe. When we receive attached/updated with that
  # metadata, set this PM as default so webhook order cannot overwrite it.
  defp maybe_set_default_from_metadata(
         user,
         stripe_payment_method,
         local_payment_method
       ) do
    metadata = Map.get(stripe_payment_method, :metadata) || %{}

    set_as_default =
      metadata["set_as_default"] == "true" or
        metadata[:set_as_default] == "true"

    if set_as_default do
      case Ysc.Payments.set_default_payment_method(user, local_payment_method) do
        {:ok, _} -> :ok
        {:error, _} -> :ok
      end
    else
      :ok
    end
  end

  # Helper function to process a new payout
  defp process_new_payout(payout) do
    require Ysc.Logging

    payout_id = payout[:id] || payout["id"]
    amount_cents = payout[:amount] || payout["amount"]
    currency_str = payout[:currency] || payout["currency"]
    currency = normalize_currency(String.downcase(currency_str))

    description =
      payout[:description] || payout["description"] || "Stripe payout"

    status = payout[:status] || payout["status"]
    metadata = payout[:metadata] || payout["metadata"] || %{}

    # Extract fee information from Stripe payout
    # Stripe payouts have a 'fees' object with 'amount' field
    fee_cents =
      case payout[:fees] || payout["fees"] do
        nil -> 0
        fees when is_map(fees) -> fees[:amount] || fees["amount"] || 0
        _ -> 0
      end

    # Parse arrival_date if present
    arrival_date =
      case payout[:arrival_date] || payout["arrival_date"] do
        nil ->
          nil

        unix_timestamp when is_integer(unix_timestamp) ->
          DateTime.from_unix!(unix_timestamp) |> DateTime.truncate(:second)

        _ ->
          nil
      end

    # Convert amount from cents to Money struct
    payout_amount =
      Money.new(MoneyHelper.cents_to_dollars(amount_cents), currency)

    fee_total = Money.new(MoneyHelper.cents_to_dollars(fee_cents), currency)

    Ysc.Logging.debug("Processing Stripe payout with fees",
      payout_id: payout_id,
      amount: Money.to_string!(payout_amount),
      fee_total: Money.to_string!(fee_total),
      fee_cents: fee_cents
    )

    # Record the payout in the ledger and queue its linking in one
    # transaction, so the job only runs once the payout row is committed and
    # a failed insert rolls the payout back for a retry. The reprocessor calls
    # this outside the webhook transaction, so it needs its own.
    #
    # Linking makes Stripe calls for every balance transaction in the payout,
    # so it runs in that job rather than in this transaction: a busy week's
    # payout took longer than the transaction's 15s connection timeout, which
    # dropped the connection and rolled back the whole payout.
    recorded =
      Repo.transaction(fn ->
        with {:ok, {_payout_payment, _transaction, _entries, payout}} = ok <-
               Ledgers.process_stripe_payout(%{
                 payout_amount: payout_amount,
                 fee_total: fee_total,
                 stripe_payout_id: payout_id,
                 description: description,
                 currency: currency_str,
                 status: status,
                 arrival_date: arrival_date,
                 metadata: metadata
               }) do
          enqueue_payout_linking!(payout)
          ok
        end
      end)
      |> case do
        {:ok, result} -> result
        {:error, reason} -> {:error, reason}
      end

    case recorded do
      {:ok, {_payout_payment, _transaction, _entries, _payout}} ->
        Ysc.Logging.info("Stripe payout processed successfully in ledger",
          payout_id: payout_id,
          amount: Money.to_string!(payout_amount),
          fee_total: Money.to_string!(fee_total)
        )

        :ok

      {:error, reason} ->
        Ysc.Logging.error("Failed to process Stripe payout in ledger",
          payout_id: payout_id,
          amount: Money.to_string!(payout_amount),
          error: reason,
          extra: %{
            payout_id: payout_id,
            amount: Money.to_string!(payout_amount),
            error: inspect(reason)
          },
          tags: %{
            webhook_provider: "stripe",
            event_type: "payout.paid",
            error_type: "payout_processing_failed"
          }
        )

        :ok
    end
  end

  @doc """
  Public function to handle webhook events by type and data object.
  This is used by the webhook reprocessor to re-process failed webhooks.
  """
  def handle_webhook_event(event_type, event_object) do
    handle(event_type, event_object)
  end

  @doc """
  Debug function to inspect balance transactions for a payout without processing them.
  Useful for troubleshooting issues with payout linking.

  ## Examples
      iex> Ysc.Stripe.WebhookHandler.debug_payout_transactions("po_1SYFlzREiftrEncLDHTuRysd")
  """
  def debug_payout_transactions(stripe_payout_id)
      when is_binary(stripe_payout_id) do
    require Ysc.Logging

    Ysc.Logging.info("Debugging payout transactions",
      stripe_payout_id: stripe_payout_id
    )

    case list_payout_transactions(stripe_payout_id) do
      {:ok, balance_transactions} when is_list(balance_transactions) ->
        IO.puts("\n=== Balance Transactions Debug ===")
        IO.puts("Total transactions: #{length(balance_transactions)}\n")

        Enum.each(balance_transactions, fn bt ->
          IO.puts("Transaction:")
          IO.puts("  ID: #{extract_balance_transaction_id(bt)}")
          IO.puts("  Type: #{extract_field(bt, :type)}")

          IO.puts(
            "  Reporting Category: #{extract_field(bt, :reporting_category)}"
          )

          IO.puts("  Fee: #{extract_field(bt, :fee)}")
          IO.puts("  Amount: #{extract_field(bt, :amount)}")

          IO.puts(
            "  Source Type: #{if is_map(extract_source(bt)), do: extract_source(bt).__struct__ || "map", else: "ID: #{extract_source_id(extract_source(bt))}"}"
          )

          IO.puts("")
        end)

        {:ok, balance_transactions}

      {:error, reason} ->
        log_stripe_fetch_failure("Error fetching balance transactions",
          stripe_payout_id: stripe_payout_id,
          error: inspect(reason)
        )

        {:error, reason}
    end
  end

  defp extract_field(balance_transaction, field) do
    cond do
      is_struct(balance_transaction) ->
        # For structs, use Map.get to safely access fields
        try do
          value =
            Map.get(balance_transaction, field) ||
              Map.get(balance_transaction, to_string(field))

          inspect(value)
        rescue
          _ -> "unknown"
        end

      is_map(balance_transaction) ->
        (balance_transaction[field] || balance_transaction[to_string(field)] ||
           "nil")
        |> inspect()

      true ->
        "unknown"
    end
  end

  # Helper to safely extract a field from a balance transaction (struct or map)
  defp get_balance_transaction_field(balance_transaction, field, default \\ nil) do
    cond do
      is_struct(balance_transaction) ->
        # For structs, use Map.get to safely access fields
        try do
          Map.get(balance_transaction, field) ||
            Map.get(balance_transaction, to_string(field)) ||
            default
        rescue
          _ -> default
        end

      is_map(balance_transaction) ->
        balance_transaction[field] || balance_transaction[to_string(field)] ||
          default

      true ->
        default
    end
  end

  @doc """
  Extracts a string ID from a Stripe field that may be either:
    - a plain string ID (`"pi_..."`, `"in_..."`, etc.)
    - an expanded Stripe struct (`%Stripe.PaymentIntent{id: "pi_..."}`)
    - an expanded map (`%{"id" => "pi_..."}` or `%{id: "pi_..."}`)

  Returns `nil` for any other value (including `nil` itself, integers, atoms).
  This is used when reading fields such as `charge.payment_intent` or `refund.charge`
  that Stripe may return as either a plain ID string or a fully-expanded object.
  """
  def extract_id_from_expandable(nil), do: nil
  def extract_id_from_expandable(id) when is_binary(id), do: id

  def extract_id_from_expandable(expandable) when is_struct(expandable) do
    try do
      case expandable.id do
        id when is_binary(id) -> id
        _ -> nil
      end
    rescue
      _ -> nil
    end
  end

  def extract_id_from_expandable(expandable) when is_map(expandable) do
    case expandable[:id] || expandable["id"] do
      id when is_binary(id) -> id
      _ -> nil
    end
  end

  def extract_id_from_expandable(_), do: nil

  @doc """
  Links a payout's payments and refunds and enqueues its QuickBooks sync when
  ready. `YscWeb.Workers.StripePayoutLinkWorker` runs it for each new payout,
  and it can be called from IEx to fix payout linking issues. It makes Stripe
  calls per balance transaction, so don't call it inside a database
  transaction.

  This will:
  1. Fetch all balance transactions for the payout from Stripe (with pagination)
  2. Link all payments and refunds to the payout
  3. Update fee_total from balance transactions
  4. Check if QuickBooks sync should be triggered (if all conditions are met)

  ## Examples
      iex> payout = Ysc.Ledgers.get_payout_by_stripe_id("po_1SYFlzREiftrEncLDHTuRysd")
      iex> updated_payout = Ysc.Stripe.WebhookHandler.relink_payout_transactions(payout)
      iex> # Check the results
      iex> updated_payout = Ysc.Repo.preload(updated_payout, [:payments, :refunds])
      iex> IO.inspect(length(updated_payout.payments), label: "Linked payments")
      iex> IO.inspect(length(updated_payout.refunds), label: "Linked refunds")
      iex> IO.inspect(updated_payout.fee_total, label: "Fee total")

  ## Returns
  - `%Ysc.Ledgers.Payout{}` - The updated payout with linked payments/refunds.
    Use `link_payout/1` to also learn whether linking succeeded.
  """
  def relink_payout_transactions(%Ledgers.Payout{} = payout) do
    case link_payout(payout) do
      {:ok, updated_payout} -> updated_payout
      {:error, _reason, updated_payout} -> updated_payout
    end
  end

  @doc """
  Same as `relink_payout_transactions/1`, but returns `{:ok, payout}` once the
  payout's balance transactions were fetched and linked (setting
  `linked_at`), or `{:error, reason, payout}` when fetching or linking them
  failed. A failed payout is left unlinked and gets no QuickBooks sync check.
  """
  def link_payout(%Ledgers.Payout{} = payout) do
    require Ysc.Logging

    Ysc.Logging.info("Linking payout transactions",
      payout_id: payout.id,
      stripe_payout_id: payout.stripe_payout_id
    )

    case link_payout_transactions(payout, payout.stripe_payout_id) do
      {:ok, updated_payout} ->
        enqueue_quickbooks_sync_payout_if_ready(updated_payout)
        {:ok, updated_payout}

      {:error, reason, updated_payout} ->
        {:error, reason, updated_payout}
    end
  end

  # Raises when the job can't be inserted so the webhook transaction rolls
  # back and the event is retried, rather than leaving a payout that is never
  # linked.
  defp enqueue_payout_linking!(%Ledgers.Payout{id: payout_id}) do
    case %{"payout_id" => to_string(payout_id)}
         |> YscWeb.Workers.StripePayoutLinkWorker.new()
         |> Oban.insert() do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        raise "Failed to enqueue payout linking: #{inspect(reason)}"
    end
  end

  # Returns the payload map for storing a Stripe event in webhook_events.
  # Used by the live webhook endpoint and by Ysc.Stripe.WebhookReconciliationWorker.
  @doc false
  def event_payload_for_storage(%Stripe.Event{} = event),
    do: stripe_event_to_map(event)

  # Convert Stripe.Event struct to a plain map for JSON storage
  defp stripe_event_to_map(%Stripe.Event{} = event) do
    %{
      id: event.id,
      object: event.object,
      api_version: event.api_version,
      created: event.created,
      data: convert_to_map(event.data),
      livemode: event.livemode,
      pending_webhooks: event.pending_webhooks,
      request: convert_to_map(event.request),
      type: event.type,
      account: event.account
    }
  end

  # Recursively convert any Stripe structs to maps
  defp convert_to_map(%{__struct__: _module} = struct) do
    # Convert any struct to a map
    Map.from_struct(struct)
    |> Enum.map(fn {key, value} -> {key, convert_to_map(value)} end)
    |> Enum.into(%{})
  end

  defp convert_to_map(%{} = map) do
    # Convert nested maps
    Enum.map(map, fn {key, value} -> {key, convert_to_map(value)} end)
    |> Enum.into(%{})
  end

  defp convert_to_map(list) when is_list(list) do
    Enum.map(list, &convert_to_map/1)
  end

  defp convert_to_map(value), do: value

  # Helper functions for extracting data from payment intents

  @doc """
  Fetches the actual Stripe fee from a charge by retrieving the balance transaction.

  This is the preferred method for getting accurate fee information.
  Falls back to estimated fee calculation if the charge cannot be retrieved.

  ## Parameters:
  - `charge_id`: Stripe charge ID

  ## Returns:
  - `%Money{}` - The Stripe fee amount
  """
  def fetch_actual_stripe_fee_from_charge(charge_id)
      when is_binary(charge_id) do
    require Ysc.Logging

    try do
      fetch_actual_stripe_fee_from_charge(charge_id, 0)
    rescue
      error ->
        Ysc.Logging.error("Exception while fetching charge for fee calculation",
          charge_id: charge_id,
          error: Exception.message(error)
        )

        # Fallback to estimated fee
        calculate_estimated_fee_from_charge_amount(charge_id)
    end
  end

  def fetch_actual_stripe_fee_from_charge(nil) do
    require Ysc.Logging
    Ysc.Logging.warning("No charge ID provided for fee calculation")
    # Return zero fee if no charge ID
    Money.new(0, :USD)
  end

  # A very fresh charge's balance transaction is sometimes not attached yet
  # when the webhook fires (seen on Stripe Link charges) - Stripe typically
  # settles it within a couple of seconds. Retry a few times before falling
  # back to the (domestic-card-rate) estimate, which understates the real
  # fee for foreign-card charges - a real gap for a club whose members often
  # pay with non-US cards.
  @balance_transaction_max_retries 3
  @balance_transaction_retry_delay_ms 1_000

  defp fetch_actual_stripe_fee_from_charge(charge_id, attempt) do
    require Ysc.Logging

    # Fetch the charge with expanded balance transaction to get actual fees
    case stripe_client().retrieve_charge(charge_id,
           expand: ["balance_transaction"]
         ) do
      {:ok,
       %Stripe.Charge{
         balance_transaction: %Stripe.BalanceTransaction{fee: fee}
       }} ->
        # fee is already in cents, convert to dollars
        # Log the fee for debugging
        Ysc.Logging.info("Extracted Stripe fee from balance transaction",
          charge_id: charge_id,
          fee_cents: fee,
          fee_dollars: MoneyHelper.cents_to_dollars(fee)
        )

        Money.new(MoneyHelper.cents_to_dollars(fee), :USD)

      {:ok, %Stripe.Charge{}} when attempt < @balance_transaction_max_retries ->
        Ysc.Logging.info(
          "Balance transaction not yet attached to charge, retrying",
          charge_id: charge_id,
          attempt: attempt + 1
        )

        unless Ysc.Env.test?() do
          Process.sleep(@balance_transaction_retry_delay_ms)
        end

        fetch_actual_stripe_fee_from_charge(charge_id, attempt + 1)

      {:ok, %Stripe.Charge{}} ->
        Ysc.Logging.warning(
          "Charge retrieved but no balance transaction fee found after retries",
          charge_id: charge_id
        )

        # Fallback to estimated fee
        calculate_estimated_fee_from_charge_amount(charge_id)

      {:error, reason} ->
        log_stripe_fetch_failure("Failed to fetch charge for fee calculation",
          charge_id: charge_id,
          error: reason
        )

        # Fallback to estimated fee
        calculate_estimated_fee_from_charge_amount(charge_id)
    end
  end

  @doc """
  Calculates an estimated Stripe fee when we can't fetch the actual fee.

  Uses the charge amount to estimate: 2.9% + $0.30

  ## Parameters:
  - `charge_id`: Stripe charge ID

  ## Returns:
  - `%Money{}` - The estimated Stripe fee amount
  """
  def calculate_estimated_fee_from_charge_amount(charge_id) do
    require Ysc.Logging

    try do
      # Try to get the charge amount to calculate estimated fee
      case stripe_client().retrieve_charge(charge_id, []) do
        {:ok, %Stripe.Charge{amount: amount}} ->
          # amount is in cents, convert to dollars for calculation
          amount_dollars = MoneyHelper.cents_to_dollars(amount)
          calculate_estimated_fee(amount_dollars)

        {:error, reason} ->
          log_stripe_fetch_failure(
            "Failed to fetch charge amount for fee estimation",
            charge_id: charge_id,
            error: reason
          )

          # Return zero fee as last resort
          Money.new(0, :USD)
      end
    rescue
      error ->
        Ysc.Logging.error(
          "Exception while fetching charge amount for fee estimation",
          charge_id: charge_id,
          error: Exception.message(error)
        )

        # Return zero fee as last resort
        Money.new(0, :USD)
    end
  end

  @doc """
  Calculates an estimated Stripe fee based on payment amount.

  Formula: 2.9% + $0.30

  ## Parameters:
  - `amount`: Payment amount as a Decimal (in dollars)

  ## Returns:
  - `%Money{}` - The estimated Stripe fee amount
  """
  def calculate_estimated_fee(amount) do
    # 2.9% + 30¢ for domestic cards
    # amount is a Decimal from cents_to_dollars, so 30¢ = 0.30
    estimated_fee =
      Decimal.add(
        Decimal.mult(amount, Decimal.new("0.029")),
        Decimal.new("0.30")
      )

    # Return Money directly with the fee in dollars (no need to convert back to cents)
    Money.new(estimated_fee, :USD)
  end

  # Looks up a user by Stripe customer_id, falling back to a known user_id
  # (from Stripe object metadata, or from a local record like a subscription)
  # when the customer_id doesn't match any user. A user should only ever
  # have one Stripe customer, but if that ever drifts (see
  # Customers.ensure_stripe_customer/1), the fallback keeps webhook
  # processing working instead of hard-failing on a lookup we know how to
  # route around.
  defp resolve_user_for_customer(customer_id, fallback_user_id) do
    case Ysc.Accounts.get_user_from_stripe_id(customer_id) do
      nil when is_binary(fallback_user_id) ->
        Ysc.Accounts.get_user(fallback_user_id)

      nil ->
        nil

      user ->
        user
    end
  end

  # Helper function to resolve subscription ID from invoice
  # Sometimes the initial subscription invoice has subscription: null but billing_reason: subscription_create
  defp resolve_subscription_id(invoice) do
    subscription_id = invoice[:subscription] || invoice["subscription"]

    if subscription_id do
      subscription_id
    else
      billing_reason = invoice[:billing_reason] || invoice["billing_reason"]
      customer_id = invoice[:customer] || invoice["customer"]

      # CRITICAL: Proration invoices from subscription upgrades/downgrades have subscription: null
      # but billing_reason: "subscription_update". We must resolve the subscription from the customer.
      # Same for subscription_create which can have race conditions.
      if (billing_reason == "subscription_create" ||
            billing_reason == "subscription_update") &&
           customer_id do
        require Ysc.Logging

        Ysc.Logging.info(
          "Subscription ID missing in invoice, attempting to resolve from customer",
          customer_id: customer_id,
          billing_reason: billing_reason
        )

        user = Ysc.Accounts.get_user_from_stripe_id(customer_id)

        if user do
          case Ysc.Subscriptions.list_subscriptions(user) do
            [] ->
              Ysc.Logging.warning(
                "No subscriptions found for user when resolving invoice",
                user_id: user.id
              )

              nil

            subscriptions ->
              # For subscription_update, get the most recently updated subscription.
              # Include both "active" and "past_due" because invoice.payment_succeeded can fire
              # before subscription.updated, so the subscription may still be past_due when we
              # process the proration invoice (the payment we're recording is what clears past_due).
              # For subscription_create, get the most recently created subscription.
              subscription =
                if billing_reason == "subscription_update" do
                  subscriptions
                  |> Enum.filter(&(&1.stripe_status in ["active", "past_due"]))
                  |> Enum.sort_by(& &1.updated_at, {:desc, DateTime})
                  |> List.first()
                else
                  subscriptions
                  |> Enum.sort_by(& &1.inserted_at, {:desc, DateTime})
                  |> List.first()
                end

              if subscription do
                Ysc.Logging.info(
                  "Resolved subscription ID from user subscriptions",
                  resolved_subscription_id: subscription.stripe_id,
                  billing_reason: billing_reason
                )

                subscription.stripe_id
              else
                nil
              end
          end
        else
          Ysc.Logging.warning(
            "User not found when resolving invoice subscription",
            stripe_customer_id: customer_id
          )

          nil
        end
      else
        nil
      end
    end
  end

  # Builds the payment/ledger description for proration invoices so payment history shows it clearly
  defp build_proration_payment_description(proration_details, membership_type) do
    case proration_details do
      %{old_membership_type: old_type, is_upgrade: true}
      when not is_nil(old_type) ->
        old_str = YscWeb.MembershipHelpers.membership_type_name(old_type)
        new_str = YscWeb.MembershipHelpers.membership_type_name(membership_type)
        "Prorated upgrade (#{old_str} to #{new_str})"

      %{old_membership_type: old_type, is_upgrade: false}
      when not is_nil(old_type) ->
        old_str = YscWeb.MembershipHelpers.membership_type_name(old_type)
        new_str = YscWeb.MembershipHelpers.membership_type_name(membership_type)
        "Prorated change (#{old_str} to #{new_str})"

      _ ->
        "Prorated membership update"
    end
  end

  # Helper function to extract proration details from a subscription_update invoice
  # This analyzes the line items to determine if it's an upgrade or downgrade
  # and extracts information about what changed
  defp extract_proration_details(invoice, new_membership_type) do
    require Ysc.Logging

    # Get line items from invoice - handle both map and struct formats
    lines =
      case invoice do
        %{lines: %{data: data}} when is_list(data) -> data
        %{"lines" => %{"data" => data}} when is_list(data) -> data
        _ -> []
      end

    # Look for proration line items (they have "Unused time" or "Remaining time" in description)
    proration_lines =
      Enum.filter(lines, fn line ->
        description = line[:description] || line["description"] || ""
        String.contains?(description, ["Unused time", "Remaining time"])
      end)

    if length(proration_lines) >= 2 do
      # We have both credit (unused time) and charge (remaining time)
      # Find which one is the credit (negative amount) and which is the charge (positive)
      credit_line =
        Enum.find(proration_lines, fn line ->
          amount = line[:amount] || line["amount"] || 0
          amount < 0
        end)

      charge_line =
        Enum.find(proration_lines, fn line ->
          amount = line[:amount] || line["amount"] || 0
          amount > 0
        end)

      if credit_line && charge_line do
        # Extract membership types from descriptions
        # e.g., "Unused time on Single after 17 Feb 2026"
        # e.g., "Remaining time on Family after 17 Feb 2026"
        old_type = extract_membership_type_from_description(credit_line)

        _new_type_from_charge =
          extract_membership_type_from_description(charge_line)

        # Determine if upgrade or downgrade
        is_upgrade = membership_upgrade?(old_type, new_membership_type)

        Ysc.Logging.info("Extracted proration details from invoice",
          old_membership_type: old_type,
          new_membership_type: new_membership_type,
          is_upgrade: is_upgrade
        )

        %{
          old_membership_type: old_type,
          new_membership_type: new_membership_type,
          is_upgrade: is_upgrade,
          credit_amount:
            abs(credit_line[:amount] || credit_line["amount"] || 0),
          charge_amount: charge_line[:amount] || charge_line["amount"] || 0
        }
      else
        nil
      end
    else
      # No proration lines found or insufficient data
      nil
    end
  end

  # Extract membership type from line item description
  defp extract_membership_type_from_description(line_item) do
    description = line_item[:description] || line_item["description"] || ""

    cond do
      String.contains?(description, "Single") -> :single
      String.contains?(description, "Family") -> :family
      true -> nil
    end
  end

  # Determine if going from old_type to new_type is an upgrade
  defp membership_upgrade?(old_type, new_type) do
    case {old_type, new_type} do
      {:single, :family} -> true
      {:family, :single} -> false
      _ -> nil
    end
  end

  # Local spellings: mark_as_cancelled/1 writes "cancelled"; Stripe webhooks
  # write "canceled". Treat both as terminal.
  defp terminal_local_subscription_status?(status)
       when status in ["cancelled", "canceled"],
       do: true

  defp terminal_local_subscription_status?(_), do: false

  defp non_terminal_stripe_subscription_status?(status)
       when status in [
              "active",
              "trialing",
              "past_due",
              "unpaid",
              "paused",
              "incomplete"
            ],
       do: true

  defp non_terminal_stripe_subscription_status?(_), do: false

  defp apply_subscription_updated(subscription, event) do
    # Build update attrs from Stripe subscription.
    # CRITICAL: When a subscription is attached to a schedule (e.g. scheduled downgrade),
    # Stripe sends null for current_period_start and current_period_end. We must NOT
    # overwrite existing values with nil, or active?/1 will incorrectly return false
    # (nil current_period_end is treated as inactive), causing "no membership" for users.
    #
    # CRITICAL: Don't downgrade an active subscription to "incomplete".
    # This covers (1) upgrade proration invoices and (2) ACH Direct Debit while
    # the PaymentIntent is still processing — we may have persisted local status
    # as active on activate so the member has access before settlement.
    # If we save "incomplete" to the DB, preload_active_subscriptions_for_auth
    # (which filters by stripe_status IN ('active','trialing')) will find nothing
    # and the user will see a "No membership" banner until the follow-up "active"
    # webhook arrives. We still update subscription items so plan changes apply.
    attrs =
      if event.status == "incomplete" and
           subscription.stripe_status in ["active", "trialing"] do
        Ysc.Logging.debug(
          "Skipping incomplete status for active subscription (upgrade or ACH processing)",
          subscription_id: subscription.id,
          stripe_subscription_id: event.id,
          current_stripe_status: subscription.stripe_status
        )

        %{}
      else
        %{stripe_status: event.status}
      end

    attrs = maybe_put_datetime(attrs, :start_date, event.start_date)

    attrs =
      maybe_put_datetime(
        attrs,
        :current_period_start,
        Ysc.Stripe.SubscriptionHelpers.current_period_start(event)
      )

    attrs =
      maybe_put_datetime(
        attrs,
        :current_period_end,
        Ysc.Stripe.SubscriptionHelpers.current_period_end(event)
      )

    attrs = maybe_put_datetime(attrs, :trial_ends_at, event.trial_end)
    attrs = maybe_put_datetime(attrs, :ends_at, event.ended_at)

    attrs =
      if event.cancel_at do
        Map.put(attrs, :ends_at, DateTime.from_unix!(event.cancel_at))
      else
        attrs
      end

    # Sync cancel_at_period_end while the subscription is still active.
    # Once terminal, preserve the local voluntary-lapse marker so Stripe
    # clearing cancel_at_period_end after cancel does not drop it.
    attrs =
      cond do
        event.cancel_at_period_end == true ->
          Map.put(attrs, :cancel_at_period_end, true)

        event.status in ["active", "trialing"] ->
          Map.put(attrs, :cancel_at_period_end, false)

        true ->
          attrs
      end

    result =
      Repo.transaction(fn ->
        case Subscriptions.update_subscription(subscription, attrs) do
          {:ok, updated_subscription} ->
            update_subscription_items(
              updated_subscription,
              event.items.data
            )

            if Subscriptions.cancelled?(updated_subscription) or
                 not Subscriptions.active?(updated_subscription) do
              if updated_subscription.user_id do
                Ysc.Accounts.MembershipCache.invalidate_user(
                  updated_subscription.user_id
                )

                Ysc.Logging.info(
                  "Subscription expired/cancelled via webhook, cache invalidated",
                  subscription_id: updated_subscription.id,
                  user_id: updated_subscription.user_id,
                  stripe_status: updated_subscription.stripe_status,
                  current_period_end: updated_subscription.current_period_end,
                  ends_at: updated_subscription.ends_at
                )
              end
            end

            updated_subscription

          {:error, changeset} ->
            Ysc.Logging.error("Failed to update subscription",
              subscription_id: subscription.id,
              errors: inspect(changeset.errors)
            )

            Repo.rollback(:failed_to_update_subscription)
        end
      end)

    case result do
      {:ok, updated_subscription} ->
        maybe_update_google_wallet_membership(updated_subscription, attrs)
        :ok

      {:error, reason} ->
        Ysc.Logging.error("Subscription update transaction failed",
          subscription_id: subscription.id,
          stripe_subscription_id: event.id,
          error: inspect(reason)
        )

        :ok
    end
  end

  # Recreate local subscription when we receive subscription.updated for a subscription
  # we don't have locally (e.g. we deleted it on incomplete_expired, then it became
  # active again). Only recreates when status is active or trialing.
  defp maybe_recreate_subscription_from_updated_event(
         %Stripe.Subscription{} = event
       ) do
    if event.status in ["active", "trialing"] do
      user = Ysc.Accounts.get_user_from_stripe_id(event.customer)

      if user do
        # Webhook payload may not have expanded items; retrieve from Stripe for full data.
        # Callback allows tests to stub the retrieve without hitting Stripe.
        retrieve_fn =
          Application.get_env(:ysc, :subscription_retrieve_for_webhook_callback) ||
            fn id, opts -> Stripe.Subscription.retrieve(id, opts) end

        case retrieve_fn.(event.id, %{expand: ["items.data.price"]}) do
          {:ok, stripe_subscription} ->
            case Subscriptions.create_subscription_from_stripe(
                   user,
                   stripe_subscription
                 ) do
              {:ok, subscription} ->
                Ysc.Logging.info(
                  "Recreated subscription from subscription.updated (was missing locally)",
                  user_id: user.id,
                  subscription_id: subscription.id,
                  stripe_subscription_id: event.id
                )

                subscription

              {:error, _reason} ->
                nil
            end

          {:error, _} ->
            nil
        end
      else
        nil
      end
    else
      nil
    end
  end

  # Helper function to find or create subscription reference from Stripe
  # This handles the race condition where invoice.payment_succeeded arrives before customer.subscription.created
  # NOTE: This function makes external API calls to Stripe, so it should be called
  # BEFORE entering a transaction to avoid long-running transactions
  defp find_or_create_subscription_reference(stripe_subscription_id, user) do
    require Ysc.Logging

    # Try to find existing subscription
    case Ysc.Subscriptions.get_subscription_by_stripe_id(stripe_subscription_id) do
      nil ->
        # Subscription doesn't exist locally yet
        # Fetch from Stripe and create it to ensure proper entity_id linkage
        Ysc.Logging.info(
          "Subscription not found locally, fetching from Stripe to prevent race condition",
          stripe_subscription_id: stripe_subscription_id,
          user_id: user.id
        )

        # IMPORTANT: Fetch from Stripe BEFORE transaction to avoid long-running transaction
        case Ysc.Stripe.RetryHelper.stripe_retry(fn ->
               Stripe.Subscription.retrieve(stripe_subscription_id)
             end) do
          {:ok, stripe_subscription} ->
            # Now create in database - this will be wrapped in the outer transaction
            case Subscriptions.create_subscription_from_stripe(
                   user,
                   stripe_subscription
                 ) do
              {:ok, subscription} ->
                Ysc.Logging.info(
                  "Created subscription from Stripe before processing payment",
                  subscription_id: subscription.id,
                  stripe_subscription_id: stripe_subscription_id,
                  user_id: user.id
                )

                subscription.id

              {:error, reason} ->
                Ysc.Logging.error("Failed to create subscription from Stripe",
                  stripe_subscription_id: stripe_subscription_id,
                  user_id: user.id,
                  error: inspect(reason)
                )

                # Raise to rollback the transaction
                raise "Failed to create subscription: #{inspect(reason)}"
            end

          {:error, reason} ->
            Ysc.Logging.error("Failed to fetch subscription from Stripe",
              stripe_subscription_id: stripe_subscription_id,
              user_id: user.id,
              error: inspect(reason)
            )

            # Raise to rollback the transaction
            raise "Failed to fetch subscription from Stripe: #{inspect(reason)}"
        end

      subscription ->
        subscription.id
    end
  end

  @doc """
  Extracts Stripe fee from an invoice.

  First checks invoice metadata for a fee, then falls back to fetching from the charge.

  ## Parameters:
  - `invoice`: Stripe invoice (map or struct)

  ## Returns:
  - `%Money{}` - The Stripe fee amount
  """
  def extract_stripe_fee_from_invoice(invoice) do
    # Check if fee is provided in metadata first
    metadata = invoice[:metadata] || invoice["metadata"] || %{}

    charge_id =
      Ysc.Stripe.InvoiceHelpers.charge_id(invoice) ||
        invoice[:charge] || invoice["charge"]

    case metadata do
      %{"stripe_fee" => fee_str} ->
        # Try to parse as integer (cents) first
        case Integer.parse(fee_str) do
          {fee, _} ->
            # If fee seems too large (likely already in dollars), treat as dollars
            # A fee over $1000 would be unusual for most payments
            if fee > 100_000 do
              Ysc.Logging.warning(
                "Fee in metadata seems unusually large, treating as dollars",
                fee_value: fee,
                charge_id: charge_id
              )

              # Treat as dollars (already converted)
              Money.new(Decimal.new(fee_str), :USD)
            else
              # fee is in cents, convert to dollars
              Money.new(MoneyHelper.cents_to_dollars(fee), :USD)
            end

          :error ->
            # Try parsing as decimal (might be in dollars already)
            case Decimal.parse(fee_str) do
              {decimal, _} ->
                Ysc.Logging.info(
                  "Fee in metadata parsed as decimal (treating as dollars)",
                  fee_value: fee_str,
                  charge_id: charge_id
                )

                Money.new(decimal, :USD)

              :error ->
                Ysc.Logging.warning(
                  "Could not parse fee from metadata, fetching from charge",
                  fee_value: fee_str,
                  charge_id: charge_id
                )

                fetch_actual_stripe_fee_from_charge(charge_id)
            end
        end

      _ ->
        fetch_actual_stripe_fee_from_charge(charge_id)
    end
  end

  @doc """
  Extracts Stripe fee from a payment intent.

  Retrieves the charge from the payment intent and fetches the actual fee from the balance transaction.
  Falls back to estimated fee if the charge cannot be retrieved.

  ## Parameters:
  - `payment_intent`: Stripe payment intent (struct or map with :id or "id")

  ## Returns:
  - `%Money{}` - The Stripe fee amount
  """
  @dialyzer {:nowarn_function, extract_stripe_fee_from_payment_intent: 1}
  def extract_stripe_fee_from_payment_intent(payment_intent) do
    require Ysc.Logging

    # Try to get the charge from the payment intent
    case get_charge_from_payment_intent(payment_intent) do
      {:ok, %{id: charge_id}} when is_binary(charge_id) ->
        # We have a charge ID, fetch actual fee
        fetch_actual_stripe_fee_from_charge(charge_id)

      {:ok, charge} when is_map(charge) ->
        # We have a charge struct, extract the ID
        charge_id = Map.get(charge, :id) || Map.get(charge, "id")

        if charge_id do
          fetch_actual_stripe_fee_from_charge(charge_id)
        else
          # No charge ID found, estimate from payment intent
          estimate_fee_from_payment_intent(payment_intent)
        end

      {:error, _reason} ->
        # When callers already passed a payment intent (e.g. after checkout/ticket
        # retrieve), estimate from its amount instead of issuing another expanded
        # retrieve just for fee lookup.
        estimate_fee_from_payment_intent(payment_intent)
    end
  end

  # Helper to get charge from payment intent (latest_charge or legacy charges maps)
  defp get_charge_from_payment_intent(payment_intent) do
    case PaymentIntentHelpers.first_expanded_charge(payment_intent) do
      nil ->
        case PaymentIntentHelpers.charge_id(payment_intent) do
          id when is_binary(id) -> {:ok, %{id: id}}
          _ -> {:error, :no_charge_found}
        end

      charge ->
        {:ok, charge}
    end
  end

  # Helper to estimate fee from payment intent amount
  defp estimate_fee_from_payment_intent(payment_intent) do
    require Ysc.Logging

    amount_cents = get_payment_intent_amount(payment_intent)

    if amount_cents do
      amount_dollars = MoneyHelper.cents_to_dollars(amount_cents)
      calculate_estimated_fee(amount_dollars)
    else
      Ysc.Logging.warning(
        "Could not determine payment intent amount for fee estimation"
      )

      Money.new(0, :USD)
    end
  end

  # Helper to get amount from payment intent
  defp get_payment_intent_amount(%{amount: amount}) when is_integer(amount),
    do: amount

  defp get_payment_intent_amount(%{"amount" => amount}) when is_integer(amount),
    do: amount

  defp get_payment_intent_amount(_), do: nil

  # Helper function to update subscription items
  defp update_subscription_items(subscription, stripe_items) do
    # Create/update subscription items
    subscription_items =
      Subscriptions.subscription_item_structs_from_stripe_items(
        stripe_items,
        subscription
      )

    # Insert new items, update any items that may have changed
    Enum.each(subscription_items, fn item ->
      Ysc.Repo.insert!(item,
        on_conflict: :replace_all,
        conflict_target: [:stripe_id]
      )
    end)

    # Delete any items that may have been removed
    item_ids = Enum.map(stripe_items, & &1.id)

    from(s in Ysc.Subscriptions.SubscriptionItem,
      where: s.subscription_id == ^subscription.id,
      where: s.stripe_id not in ^item_ids
    )
    |> Ysc.Repo.delete_all()
  end

  # Helper function to ensure customer has a default payment method after subscription creation

  # Helper function to extract and sync payment method from Stripe invoice
  # Creates the payment method in our database if it doesn't exist
  defp extract_payment_method_from_invoice(invoice) do
    require Ysc.Logging

    # Get the charge ID from the invoice
    charge_id =
      Ysc.Stripe.InvoiceHelpers.charge_id(invoice) ||
        invoice[:charge] || invoice["charge"]

    invoice_id = invoice[:id] || invoice["id"]
    customer_id = invoice[:customer] || invoice["customer"]

    case charge_id do
      nil ->
        Ysc.Logging.info("No charge found in invoice", invoice_id: invoice_id)
        nil

      charge_id when is_binary(charge_id) ->
        # Retrieve the charge to get payment method details
        case stripe_client().retrieve_charge(charge_id, []) do
          {:ok, charge} ->
            # Get the payment method ID from the charge
            payment_method_id = charge.payment_method

            case payment_method_id do
              nil ->
                Ysc.Logging.info("No payment method found in charge",
                  charge_id: charge_id,
                  invoice_id: invoice_id
                )

                nil

              stripe_payment_method_id
              when is_binary(stripe_payment_method_id) ->
                # Get the user to sync the payment method
                user = Ysc.Accounts.get_user_from_stripe_id(customer_id)

                if user do
                  # Check if payment method already exists in our database
                  case Ysc.Payments.get_payment_method_by_provider(
                         :stripe,
                         stripe_payment_method_id
                       ) do
                    nil ->
                      # Payment method doesn't exist, retrieve from Stripe and create it
                      Ysc.Logging.info(
                        "Payment method not found in local database, creating it",
                        stripe_payment_method_id: stripe_payment_method_id,
                        charge_id: charge_id,
                        invoice_id: invoice_id
                      )

                      case stripe_client().retrieve_payment_method(
                             stripe_payment_method_id
                           ) do
                        {:ok, stripe_payment_method} ->
                          # Sync the payment method to our database
                          case Ysc.Payments.sync_payment_method_from_stripe(
                                 user,
                                 stripe_payment_method
                               ) do
                            {:ok, payment_method} ->
                              Ysc.Logging.info(
                                "Created payment method for invoice",
                                payment_method_id: payment_method.id,
                                stripe_payment_method_id:
                                  stripe_payment_method_id,
                                charge_id: charge_id,
                                invoice_id: invoice_id
                              )

                              payment_method.id

                            {:error, reason} ->
                              Ysc.Logging.error(
                                "Failed to create payment method from Stripe",
                                stripe_payment_method_id:
                                  stripe_payment_method_id,
                                charge_id: charge_id,
                                invoice_id: invoice_id,
                                error: inspect(reason)
                              )

                              nil
                          end

                        {:error, error} ->
                          Ysc.Logging.error(
                            "Failed to retrieve payment method from Stripe",
                            stripe_payment_method_id: stripe_payment_method_id,
                            charge_id: charge_id,
                            invoice_id: invoice_id,
                            error: inspect(error)
                          )

                          nil
                      end

                    existing_payment_method ->
                      # Payment method already exists
                      Ysc.Logging.info(
                        "Found existing payment method for invoice",
                        payment_method_id: existing_payment_method.id,
                        stripe_payment_method_id: stripe_payment_method_id,
                        charge_id: charge_id,
                        invoice_id: invoice_id
                      )

                      existing_payment_method.id
                  end
                else
                  Ysc.Logging.warning(
                    "User not found for customer, cannot create payment method",
                    customer_id: customer_id,
                    invoice_id: invoice_id,
                    stripe_payment_method_id: stripe_payment_method_id
                  )

                  nil
                end
            end

          {:error, error} ->
            Ysc.Logging.warning("Failed to retrieve charge from Stripe",
              charge_id: charge_id,
              error: inspect(error),
              invoice_id: invoice_id
            )

            nil
        end
    end
  end

  # Booking/ticket payments are keyed by payment intent ID; subscription
  # payments are keyed by the invoice the payment intent paid.
  defp find_payment_for_refund(payment_intent_id) do
    Ledgers.get_payment_by_external_id(payment_intent_id) ||
      case Ysc.Stripe.InvoiceHelpers.invoice_id_for_payment_intent(
             payment_intent_id
           ) do
        invoice_id when is_binary(invoice_id) ->
          Ledgers.get_payment_by_external_id(invoice_id)

        nil ->
          nil
      end
  end

  defp default_refund_reason(payment, payment_intent_id) do
    if payment.external_payment_id == payment_intent_id,
      do: "Booking cancellation refund",
      else: "Membership refund"
  end

  # Process refund from Stripe refund object (can be struct or map)
  defp process_refund_from_refund_object(%Stripe.Refund{} = refund) do
    # Convert struct to map for unified processing
    process_refund_from_refund_object(Map.from_struct(refund))
  end

  defp process_refund_from_refund_object(refund) when is_map(refund) do
    require Ysc.Logging

    # Extract fields from refund (handles both struct and map)
    refund_id = Map.get(refund, :id) || Map.get(refund, "id")
    charge_id = Map.get(refund, :charge) || Map.get(refund, "charge")
    amount = Map.get(refund, :amount) || Map.get(refund, "amount")
    metadata = Map.get(refund, :metadata) || Map.get(refund, "metadata") || %{}

    # Get payment intent ID directly from refund object (preferred) or from charge
    payment_intent_id =
      Map.get(refund, :payment_intent) || Map.get(refund, "payment_intent")

    # If payment_intent is not directly available, try to get it from charge
    payment_intent_id =
      if is_nil(payment_intent_id) && charge_id do
        case stripe_client().retrieve_charge(charge_id,
               expand: ["payment_intent"]
             ) do
          {:ok, charge} ->
            charge.payment_intent

          {:error, reason} ->
            Ysc.Logging.warning("Failed to retrieve charge for refund",
              charge_id: charge_id,
              refund_id: refund_id,
              error: inspect(reason)
            )

            nil
        end
      else
        payment_intent_id
      end

    if payment_intent_id do
      payment = find_payment_for_refund(payment_intent_id)

      if payment do
        # Convert refund amount from cents to dollars
        refund_amount = Money.new(MoneyHelper.cents_to_dollars(amount), :USD)

        # Get refund reason from metadata or use default
        reason =
          case metadata do
            %{"reason" => reason} when is_binary(reason) -> reason
            %{reason: reason} when is_binary(reason) -> reason
            _ -> default_refund_reason(payment, payment_intent_id)
          end

        # Process refund in ledger
        case Ledgers.process_refund(%{
               payment_id: payment.id,
               refund_amount: refund_amount,
               reason: reason,
               external_refund_id: refund_id,
               donation_amount: refund_donation_amount(metadata)
             }) do
          {:ok, {_refund, _refund_transaction, _entries}} ->
            Ysc.Logging.info("Refund processed successfully in ledger",
              payment_id: payment.id,
              refund_id: refund_id,
              amount: Money.to_string!(refund_amount)
            )

            :ok

          {:error, reason} ->
            Ysc.Logging.error("Failed to process refund in ledger",
              payment_id: payment.id,
              refund_id: refund_id,
              error: inspect(reason)
            )

            {:error, reason}
        end
      else
        Ysc.Logging.warning("Payment not found for refund",
          payment_intent_id: payment_intent_id,
          refund_id: refund_id
        )

        :ok
      end
    else
      Ysc.Logging.warning("No payment intent ID found in refund",
        refund_id: refund_id,
        charge_id: charge_id
      )

      :ok
    end
  end

  # The donation part of a ticket refund, which Tickets.refund_via_stripe/4 puts
  # on the refunds it creates. nil for any other refund.
  defp refund_donation_amount(metadata) do
    cents =
      Map.get(metadata, "donation_amount_cents") ||
        Map.get(metadata, :donation_amount_cents)

    case cents && Integer.parse(to_string(cents)) do
      {cents, ""} when cents >= 0 ->
        Money.new(MoneyHelper.cents_to_dollars(cents), :USD)

      _ ->
        nil
    end
  end

  # Fetches ALL balance transactions for a given payout ID, handling pagination.
  # Uses Stripe.BalanceTransaction.list with expand to get source objects (charges/refunds).
  defp list_payout_transactions(payout_id) do
    do_fetch_transactions(payout_id, [], nil)
  end

  defp do_fetch_transactions(payout_id, acc, starting_after) do
    require Ysc.Logging

    params = %{payout: payout_id, limit: 100}

    params =
      if starting_after,
        do: Map.put(params, :starting_after, starting_after),
        else: params

    case stripe_client().list_balance_transactions(params,
           expand: ["data.source"]
         ) do
      {:ok, %Stripe.List{data: data, has_more: true}} when is_list(data) ->
        last_id = List.last(data) |> extract_balance_transaction_id()

        Ysc.Logging.debug("Fetched balance transactions page",
          payout_id: payout_id,
          page_size: length(data),
          has_more: true,
          last_id: last_id
        )

        if last_id do
          do_fetch_transactions(payout_id, acc ++ data, last_id)
        else
          Ysc.Logging.warning(
            "Could not extract last_id from balance transactions, stopping pagination",
            payout_id: payout_id,
            page_size: length(data)
          )

          {:ok, acc ++ data}
        end

      {:ok, %Stripe.List{data: data, has_more: false}} when is_list(data) ->
        Ysc.Logging.debug("Fetched final balance transactions page",
          payout_id: payout_id,
          page_size: length(data),
          has_more: false
        )

        {:ok, acc ++ data}

      {:error, reason} ->
        log_stripe_fetch_failure("Failed to fetch balance transactions",
          payout_id: payout_id,
          error: inspect(reason),
          error_type: if(is_struct(reason), do: reason.__struct__, else: nil)
        )

        {:error, reason}
    end
  end

  # Helper to extract ID from balance transaction (handles both struct and map)
  defp extract_balance_transaction_id(balance_transaction) do
    cond do
      is_struct(balance_transaction) ->
        # For structs, try to access the id field directly
        try do
          Map.get(balance_transaction, :id) ||
            Map.get(balance_transaction, "id")
        rescue
          _ -> nil
        end

      is_map(balance_transaction) ->
        balance_transaction[:id] || balance_transaction["id"]

      true ->
        nil
    end
  end

  # Helper function to link payments and refunds to a payout
  defp link_payout_transactions(payout, stripe_payout_id) do
    require Ysc.Logging

    Ysc.Logging.info(
      "[Payout] link_payout_transactions: Starting to link transactions to payout",
      payout_id: payout.id,
      stripe_payout_id: stripe_payout_id,
      payout_amount: Money.to_string!(payout.amount)
    )

    # First, try to get fees from the payout's balance transaction (most reliable)
    # The payout's balance transaction contains the total fees for all charges/refunds in the payout
    updated_payout =
      case stripe_client().retrieve_payout(stripe_payout_id,
             expand: ["balance_transaction"]
           ) do
        {:ok,
         %Stripe.Payout{
           balance_transaction: %Stripe.BalanceTransaction{fee: fee_cents} = bt
         }}
        when is_integer(fee_cents) and fee_cents > 0 ->
          Ysc.Logging.info("Retrieved payout balance transaction with fee",
            payout_id: stripe_payout_id,
            balance_transaction_id: bt.id,
            fee_cents: fee_cents
          )

          currency = payout.currency || "usd"
          currency_atom = normalize_currency(String.downcase(currency))

          fee_total =
            Money.new(MoneyHelper.cents_to_dollars(fee_cents), currency_atom)

          Ysc.Logging.info("Extracted fee from payout balance transaction",
            payout_id: stripe_payout_id,
            fee_cents: fee_cents,
            fee_total: Money.to_string!(fee_total)
          )

          # Update the payout's fee_total
          changeset =
            Ysc.Ledgers.Payout.changeset(payout, %{fee_total: fee_total})

          case Repo.update(changeset) do
            {:ok, updated} ->
              Ysc.Logging.info(
                "Updated payout fee_total from balance transaction",
                payout_id: stripe_payout_id,
                fee_total: Money.to_string!(fee_total)
              )

              updated

            {:error, changeset} ->
              Ysc.Logging.error("Failed to update payout fee_total",
                payout_id: stripe_payout_id,
                errors: inspect(changeset.errors)
              )

              payout
          end

        {:ok,
         %Stripe.Payout{
           balance_transaction: %Stripe.BalanceTransaction{fee: fee_cents}
         }} ->
          Ysc.Logging.debug("Payout balance transaction has no fee or zero fee",
            payout_id: stripe_payout_id,
            fee_cents: fee_cents
          )

          # Fallback to listing balance transactions
          try_calculate_fees_from_balance_transactions(payout, stripe_payout_id)

        {:ok, %Stripe.Payout{balance_transaction: nil}} ->
          Ysc.Logging.warning("Payout balance transaction is nil",
            payout_id: stripe_payout_id
          )

          # Fallback to listing balance transactions
          try_calculate_fees_from_balance_transactions(payout, stripe_payout_id)

        {:ok, %Stripe.Payout{}} ->
          Ysc.Logging.debug(
            "Payout retrieved but balance transaction not expanded",
            payout_id: stripe_payout_id
          )

          # Fallback to listing balance transactions
          try_calculate_fees_from_balance_transactions(payout, stripe_payout_id)

        {:error, reason} ->
          Ysc.Logging.warning(
            "Failed to retrieve payout with balance transaction",
            payout_id: stripe_payout_id,
            error: inspect(reason)
          )

          # Fallback to listing balance transactions
          try_calculate_fees_from_balance_transactions(payout, stripe_payout_id)
      end

    # Now link all balance transactions to the payout using BalanceTransaction API with pagination
    try do
      # Fetch ALL balance transactions for this payout from Stripe with pagination
      # Balance transactions show all charges, refunds, and fees included in the payout
      case list_payout_transactions(stripe_payout_id) do
        {:ok, balance_transactions} when is_list(balance_transactions) ->
          Ysc.Logging.info("[Payout] Found balance transactions for payout",
            payout_id: stripe_payout_id,
            balance_transactions_count: length(balance_transactions),
            balance_transaction_types:
              Enum.map(balance_transactions, fn bt ->
                get_balance_transaction_field(bt, :type, "unknown")
              end)
          )

          # Link transactions to payout. :skipped is a charge or refund with
          # no local record yet (relinked nightly); {:error, _} is a failure
          # reading or linking one, which keeps the payout unlinked.
          {linked_count, skipped_count, failed_count} =
            Enum.reduce(balance_transactions, {0, 0, 0}, fn balance_transaction,
                                                            {linked, skipped,
                                                             failed} ->
              case link_balance_transaction_to_payout(
                     updated_payout,
                     balance_transaction
                   ) do
                :ok -> {linked + 1, skipped, failed}
                :skipped -> {linked, skipped + 1, failed}
                {:error, _reason} -> {linked, skipped, failed + 1}
              end
            end)

          Ysc.Logging.info(
            "[Payout] Finished linking balance transactions to payout",
            payout_id: stripe_payout_id,
            total_balance_transactions: length(balance_transactions),
            linked_count: linked_count,
            skipped_count: skipped_count,
            failed_count: failed_count
          )

          # Reload payout to get updated payment/refund counts
          updated_payout =
            Repo.reload!(updated_payout) |> Repo.preload([:payments, :refunds])

          # Book standalone payout-time fees (Billing Usage Fee, instant payout
          # fee, etc.) to the internal ledger. Per-charge fees were already
          # booked when those payments were recorded.
          book_payout_time_stripe_fees(updated_payout, balance_transactions)

          # Persist the net minimum-balance reserve movement so reconciliation
          # can explain the gap between (payments - refunds - fees) and the
          # amount actually wired to the bank.
          updated_payout =
            maybe_update_payout_reserve_adjustment(
              updated_payout,
              balance_transactions
            )

          Ysc.Logging.info(
            "[Payout] Final payout transaction counts after linking",
            payout_id: stripe_payout_id,
            payments_count: length(updated_payout.payments),
            refunds_count: length(updated_payout.refunds),
            fee_total:
              if(updated_payout.fee_total,
                do: Money.to_string!(updated_payout.fee_total),
                else: "not set"
              ),
            payment_ids: Enum.map(updated_payout.payments, & &1.id),
            refund_ids: Enum.map(updated_payout.refunds, & &1.id)
          )

          # Only a payout whose balance transactions were all fetched and
          # processed counts as linked, which lets QuickBooks create its
          # deposit. Charges with no local payment yet are skipped and
          # relinked by the nightly reconciliation; a charge or refund that
          # failed to link keeps the payout unlinked so the job retries.
          if failed_count > 0 do
            {:error, {:linking_failed, failed_count}, updated_payout}
          else
            {:ok, linked_payout} = Ledgers.mark_payout_linked(updated_payout)
            {:ok, linked_payout}
          end

        {:error, reason} ->
          Ysc.Logging.warning("Failed to fetch balance transactions for payout",
            payout_id: stripe_payout_id,
            error: inspect(reason)
          )

          {:error, reason, updated_payout}
      end
    rescue
      error ->
        Ysc.Logging.error("Exception while linking balance transactions",
          payout_id: stripe_payout_id,
          error: error,
          stacktrace: __STACKTRACE__
        )

        {:error, error, updated_payout}
    end
  end

  @doc false
  # Sums fee cents across payout balance transactions for `fee_total`.
  # Per-charge fees use BT `:fee`; standalone Stripe fees (Billing Usage Fee, etc.)
  # use abs(BT `:amount`) because those rows typically have `fee: 0`.
  def sum_fee_cents_from_balance_transactions(balance_transactions)
      when is_list(balance_transactions) do
    Enum.reduce(balance_transactions, 0, fn balance_transaction, acc ->
      try do
        acc + fee_cents_contribution(balance_transaction)
      rescue
        error ->
          require Ysc.Logging

          Ysc.Logging.warning(
            "Error processing balance transaction for fee calculation",
            error: Exception.message(error),
            balance_transaction_id:
              extract_balance_transaction_id(balance_transaction)
          )

          acc
      end
    end)
  end

  @doc false
  # Fees that should be booked to the ledger at payout time (not already booked
  # with individual payments): standalone stripe_fee rows and the payout BT's
  # own `:fee` (e.g. instant payout fee).
  def sum_payout_time_fee_cents_from_balance_transactions(balance_transactions)
      when is_list(balance_transactions) do
    Enum.reduce(balance_transactions, 0, fn balance_transaction, acc ->
      try do
        acc + payout_time_fee_cents_contribution(balance_transaction)
      rescue
        error ->
          require Ysc.Logging

          Ysc.Logging.warning(
            "Error processing balance transaction for payout-time fee calculation",
            error: Exception.message(error),
            balance_transaction_id:
              extract_balance_transaction_id(balance_transaction)
          )

          acc
      end
    end)
  end

  defp fee_cents_contribution(balance_transaction) do
    transaction_type = get_balance_transaction_field(balance_transaction, :type)

    reporting_category =
      get_balance_transaction_field(balance_transaction, :reporting_category)

    cond do
      transaction_type == "payout" ->
        0

      stripe_fee_balance_transaction?(transaction_type, reporting_category) ->
        amount =
          get_balance_transaction_field(balance_transaction, :amount, 0) || 0

        abs(amount)

      true ->
        get_balance_transaction_field(balance_transaction, :fee, 0) || 0
    end
  end

  defp payout_time_fee_cents_contribution(balance_transaction) do
    transaction_type = get_balance_transaction_field(balance_transaction, :type)

    reporting_category =
      get_balance_transaction_field(balance_transaction, :reporting_category)

    cond do
      stripe_fee_balance_transaction?(transaction_type, reporting_category) ->
        amount =
          get_balance_transaction_field(balance_transaction, :amount, 0) || 0

        abs(amount)

      transaction_type == "payout" ->
        get_balance_transaction_field(balance_transaction, :fee, 0) || 0

      true ->
        0
    end
  end

  defp stripe_fee_balance_transaction?(type, reporting_category) do
    type in ["stripe_fee"] or reporting_category in ["stripe_fee", "fee"]
  end

  @reserve_balance_transaction_types [
    "payout_minimum_balance_hold",
    "payout_minimum_balance_release"
  ]

  defp reserve_balance_transaction?(type, reporting_category) do
    type in @reserve_balance_transaction_types or
      reporting_category in @reserve_balance_transaction_types
  end

  @doc false
  # Signed sum (in cents) of `payout_minimum_balance_hold` /
  # `payout_minimum_balance_release` balance transactions in the payout. Holds
  # carry a negative `:amount` (Stripe withheld funds), releases a positive one
  # (Stripe returned a previously withheld reserve). The net is what Stripe
  # added to / subtracted from the wired payout beyond payments, refunds and
  # fees.
  def sum_reserve_adjustment_cents_from_balance_transactions(
        balance_transactions
      )
      when is_list(balance_transactions) do
    Enum.reduce(balance_transactions, 0, fn balance_transaction, acc ->
      try do
        type = get_balance_transaction_field(balance_transaction, :type)

        reporting_category =
          get_balance_transaction_field(
            balance_transaction,
            :reporting_category
          )

        if reserve_balance_transaction?(type, reporting_category) do
          acc +
            (get_balance_transaction_field(balance_transaction, :amount, 0) || 0)
        else
          acc
        end
      rescue
        error ->
          require Ysc.Logging

          Ysc.Logging.warning(
            "Error processing balance transaction for reserve adjustment",
            error: Exception.message(error),
            balance_transaction_id:
              extract_balance_transaction_id(balance_transaction)
          )

          acc
      end
    end)
  end

  # Persists the payout's net minimum-balance reserve movement. Always writes a
  # value (including zero) so reconciliation can rely on the field being set once
  # linking has run.
  defp maybe_update_payout_reserve_adjustment(payout, balance_transactions) do
    require Ysc.Logging

    reserve_cents =
      sum_reserve_adjustment_cents_from_balance_transactions(
        balance_transactions
      )

    currency = payout.currency || "usd"
    currency_atom = normalize_currency(String.downcase(currency))

    reserve_adjustment =
      Money.new(MoneyHelper.cents_to_dollars(reserve_cents), currency_atom)

    if payout.reserve_adjustment &&
         Money.equal?(payout.reserve_adjustment, reserve_adjustment) do
      payout
    else
      changeset =
        Ysc.Ledgers.Payout.changeset(payout, %{
          reserve_adjustment: reserve_adjustment
        })

      case Repo.update(changeset) do
        {:ok, updated} ->
          Ysc.Logging.info(
            "Updated payout reserve_adjustment from balance transactions",
            payout_id: payout.stripe_payout_id,
            reserve_adjustment: Money.to_string!(reserve_adjustment)
          )

          # Keep any associations the caller had already preloaded.
          %{updated | payments: payout.payments, refunds: payout.refunds}

        {:error, changeset} ->
          Ysc.Logging.error("Failed to update payout reserve_adjustment",
            payout_id: payout.stripe_payout_id,
            errors: inspect(changeset.errors)
          )

          payout
      end
    end
  end

  defp book_payout_time_stripe_fees(payout, balance_transactions) do
    require Ysc.Logging

    fee_cents =
      sum_payout_time_fee_cents_from_balance_transactions(balance_transactions)

    if fee_cents > 0 do
      currency = payout.currency || "usd"
      currency_atom = normalize_currency(String.downcase(currency))

      fee_amount =
        Money.new(MoneyHelper.cents_to_dollars(fee_cents), currency_atom)

      case Ledgers.book_payout_stripe_fees(payout, fee_amount) do
        {:ok, _} ->
          :ok

        {:error, reason} ->
          Ysc.Logging.error(
            "Failed to book payout-time Stripe fees to ledger",
            payout_id: payout.id,
            stripe_payout_id: payout.stripe_payout_id,
            fee_amount: Money.to_string!(fee_amount),
            error: inspect(reason)
          )

          :error
      end
    else
      :ok
    end
  end

  # Fallback: Calculate fees from listing all balance transactions for the payout
  defp try_calculate_fees_from_balance_transactions(payout, stripe_payout_id) do
    require Ysc.Logging

    try do
      case list_payout_transactions(stripe_payout_id) do
        {:ok, balance_transactions} when is_list(balance_transactions) ->
          Ysc.Logging.info(
            "Found #{length(balance_transactions)} balance transactions for fee calculation",
            payout_id: stripe_payout_id
          )

          # Calculate total fees from balance transactions:
          # - charge/refund BTs: sum the `:fee` field (processing fees)
          # - stripe_fee / reporting_category "fee" BTs: use abs(:amount)
          #   (e.g. Billing - Usage Fee; these typically have fee: 0)
          # - skip type "payout" (the payout itself)
          total_fee_cents =
            sum_fee_cents_from_balance_transactions(balance_transactions)

          if total_fee_cents > 0 do
            currency = payout.currency || "usd"
            currency_atom = normalize_currency(String.downcase(currency))

            fee_total =
              Money.new(
                MoneyHelper.cents_to_dollars(total_fee_cents),
                currency_atom
              )

            Ysc.Logging.info(
              "Calculated total fees from balance transactions list",
              payout_id: stripe_payout_id,
              fee_cents: total_fee_cents,
              fee_total: Money.to_string!(fee_total)
            )

            changeset =
              Ysc.Ledgers.Payout.changeset(payout, %{fee_total: fee_total})

            case Repo.update(changeset) do
              {:ok, updated} ->
                Ysc.Logging.info(
                  "Updated payout fee_total from balance transactions list",
                  payout_id: stripe_payout_id,
                  fee_total: Money.to_string!(fee_total)
                )

                updated

              {:error, changeset} ->
                Ysc.Logging.error("Failed to update payout fee_total",
                  payout_id: stripe_payout_id,
                  errors: inspect(changeset.errors)
                )

                payout
            end
          else
            Ysc.Logging.debug("No fees found in balance transactions list",
              payout_id: stripe_payout_id
            )

            payout
          end

        {:error, reason} ->
          Ysc.Logging.warning(
            "Failed to fetch balance transactions for fee calculation",
            payout_id: stripe_payout_id,
            error: inspect(reason)
          )

          payout
      end
    rescue
      error ->
        Ysc.Logging.error(
          "Exception while calculating fees from balance transactions",
          payout_id: stripe_payout_id,
          error: Exception.message(error),
          error_type: error.__struct__,
          stacktrace: Exception.format_stacktrace(__STACKTRACE__)
        )

        payout
    end
  end

  # Helper function to link a single balance transaction to a payout
  defp link_balance_transaction_to_payout(payout, balance_transaction) do
    require Ysc.Logging

    # Get transaction type - skip payout balance transactions (the payout itself)
    transaction_type =
      get_balance_transaction_field(balance_transaction, :type, "unknown")

    # Skip the payout balance transaction itself (type: "payout")
    if transaction_type == "payout" do
      Ysc.Logging.debug(
        "[Payout] Skipping payout balance transaction (the payout itself)",
        payout_id: payout.stripe_payout_id,
        transaction_type: transaction_type
      )

      :skipped
    else
      # Use reporting_category to identify charges/refunds (more reliable than type)
      reporting_category =
        get_balance_transaction_field(balance_transaction, :reporting_category)

      # Get source - may be an ID string or an expanded object (Charge/Refund/Payout)
      source = extract_source(balance_transaction)
      source_id = extract_source_id(source)

      Ysc.Logging.debug(
        "[Payout] link_balance_transaction_to_payout: Processing balance transaction",
        payout_id: payout.stripe_payout_id,
        transaction_type: transaction_type,
        reporting_category: reporting_category,
        source_id: source_id,
        source_expanded:
          is_struct(source) || (is_map(source) && Map.has_key?(source, :id))
      )

      # Balance transactions can be charges, refunds, or other types
      # We need to find the corresponding payment or refund in our system
      # Use reporting_category if available, otherwise fall back to type
      result =
        case reporting_category || transaction_type do
          "charge" ->
            # If source is expanded (Charge object), use it directly; otherwise fetch by ID
            link_charge_to_payout(payout, source, source_id)

          "refund" ->
            link_stripe_refund_to_payout(payout, source_id)

          _ ->
            # Other types (fees, adjustments, payout, etc.) - skip for now
            Ysc.Logging.debug("[Payout] Skipping balance transaction type",
              payout_id: payout.stripe_payout_id,
              transaction_type: transaction_type,
              reporting_category: reporting_category,
              source_id: source_id
            )

            :skipped
        end

      result
    end
  end

  # Helper to extract source from balance transaction (may be ID string or expanded object)
  defp extract_source(balance_transaction) do
    get_balance_transaction_field(balance_transaction, :source)
  end

  # Helper to extract ID from source (handles both ID strings and expanded objects)
  defp extract_source_id(nil), do: nil

  defp extract_source_id(source) when is_binary(source), do: source

  defp extract_source_id(source) when is_struct(source) do
    try do
      source.id
    rescue
      _ -> nil
    end
  end

  defp extract_source_id(source) when is_map(source) do
    source[:id] || source["id"]
  end

  defp extract_source_id(_), do: nil

  # Helper function to link a charge to a payout
  # source may be an expanded Charge object or nil (if we need to fetch by ID)
  defp link_charge_to_payout(payout, source, charge_id) do
    require Ysc.Logging

    try do
      # If source is already an expanded Charge object, use it directly
      charge =
        cond do
          is_struct(source) ->
            # Check if it has a payment_intent field (expanded Charge object)
            if Map.has_key?(source, :payment_intent) ||
                 Map.has_key?(source, "payment_intent") do
              source
            else
              nil
            end

          is_map(source) &&
              (Map.has_key?(source, :payment_intent) ||
                 Map.has_key?(source, "payment_intent")) ->
            # Source is an expanded Charge map
            source

          is_binary(charge_id) ->
            # Source is just an ID, fetch the charge
            case stripe_client().retrieve_charge(charge_id, []) do
              {:ok, charge} ->
                charge

              {:error, reason} ->
                Ysc.Logging.warning("Failed to retrieve charge",
                  charge_id: charge_id,
                  error: inspect(reason)
                )

                {:error, reason}
            end

          true ->
            nil
        end

      case charge do
        # A failed Stripe fetch is an error, not a skip: the payout must not
        # count as linked while a charge couldn't be read.
        {:error, reason} ->
          {:error, reason}

        nil ->
          :skipped

        charge ->
          # Use extract_id_from_expandable/1 to handle both plain string IDs and
          # expanded Stripe objects (e.g. %Stripe.PaymentIntent{id: "pi_..."}).
          # Prefer Map.get/2 over struct field access: stripity_stripe Charge structs
          # omit some API fields (e.g. :invoice) depending on API version.
          payment_intent_id =
            extract_id_from_expandable(
              Map.get(charge, :payment_intent) ||
                Map.get(charge, "payment_intent")
            )

          # Try payment_intent_id first (booking payments), then invoice_id
          # (subscription payments). A truthy-but-unmatched payment_intent still
          # falls through to the invoice lookup. The invoice is only resolved on
          # a miss, since resolving it can cost a Stripe call per charge.
          {payment, invoice_id} =
            case payment_intent_id &&
                   Ledgers.get_payment_by_external_id(payment_intent_id) do
              %Ledgers.Payment{} = payment ->
                {payment, nil}

              _ ->
                invoice_id = resolve_charge_invoice_id(charge, charge_id)

                {invoice_id && Ledgers.get_payment_by_external_id(invoice_id),
                 invoice_id}
            end

          if payment do
            {:ok, _} = Ledgers.link_payment_to_payout(payout, payment)

            Ysc.Logging.info("[Payout] Successfully linked payment to payout",
              payout_id: payout.stripe_payout_id,
              payout_db_id: payout.id,
              payment_id: payment.id,
              payment_reference_id: payment.reference_id,
              payment_amount: Money.to_string!(payment.amount),
              charge_id: charge_id,
              payment_intent_id: payment_intent_id,
              invoice_id: invoice_id,
              external_payment_id: payment.external_payment_id
            )

            :ok
          else
            Ysc.Logging.warning(
              "[Payout] Payment not found for charge - cannot link to payout",
              payout_id: payout.stripe_payout_id,
              charge_id: charge_id,
              payment_intent_id: payment_intent_id,
              invoice_id: invoice_id,
              note:
                "Payment may not exist in database. Tried payment_intent_id and invoice_id as external_payment_id"
            )

            :skipped
          end
      end
    rescue
      error ->
        Ysc.Logging.error("Exception while linking charge to payout",
          charge_id: charge_id,
          error: error,
          stacktrace: __STACKTRACE__
        )

        {:error, error}
    end
  end

  # stripity_stripe Charge structs omit `:invoice` on current API versions even though
  # Stripe still returns it. Fall back to a raw charge retrieve (map) when needed so
  # subscription payments keyed by invoice id can be linked to payouts.
  defp resolve_charge_invoice_id(charge, charge_id) do
    extract_id_from_expandable(
      Map.get(charge, :invoice) || Map.get(charge, "invoice")
    ) || fetch_charge_invoice_id(charge_id)
  end

  defp fetch_charge_invoice_id(nil), do: nil

  defp fetch_charge_invoice_id(charge_id) when is_binary(charge_id) do
    # Prefer Req over stripity_stripe here: Charge OpenAPI structs omit `:invoice`,
    # and even `response_as: :map` drops fields not in the generated schema.
    api_key = Application.get_env(:stripity_stripe, :api_key)

    base_url =
      Application.get_env(
        :stripity_stripe,
        :api_base_url,
        "https://api.stripe.com"
      )

    req_opts = Application.get_env(:ysc, :stripe_charge_fetch_req_opts, [])

    case Req.get(
           "#{base_url}/v1/charges/#{charge_id}",
           [
             headers: [{"Authorization", "Bearer #{api_key}"}],
             decode_body: true
           ] ++
             req_opts
         ) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) ->
        extract_id_from_expandable(body["invoice"])

      _ ->
        nil
    end
  end

  # Helper function to link a Stripe refund to a payout.
  #
  # The local Refund row is looked up directly by its Stripe refund ID - it
  # already knows its payment. Going via charge.payment_intent (as this used
  # to) misses refunds of subscription payments, which are stored under their
  # invoice ID, so those refunds silently dropped out of the payout.
  defp link_stripe_refund_to_payout(payout, stripe_refund_id) do
    require Ysc.Logging

    db_refund =
      is_binary(stripe_refund_id) &&
        Ledgers.get_refund_by_external_id(stripe_refund_id)

    if db_refund do
      {:ok, _} = Ledgers.link_refund_to_payout(payout, db_refund)

      Ysc.Logging.info("[Payout] Successfully linked refund to payout",
        payout_id: payout.stripe_payout_id,
        payout_db_id: payout.id,
        refund_id: db_refund.id,
        refund_reference_id: db_refund.reference_id,
        refund_amount: Money.to_string!(db_refund.amount),
        stripe_refund_id: stripe_refund_id,
        payment_id: db_refund.payment_id
      )

      :ok
    else
      Ysc.Logging.warning(
        "[Payout] Refund not found for Stripe refund ID - cannot link to payout",
        payout_id: payout.stripe_payout_id,
        stripe_refund_id: stripe_refund_id,
        note: "Refund may not exist in database"
      )

      :skipped
    end
  rescue
    error ->
      require Ysc.Logging

      Ysc.Logging.error("Exception while linking refund to payout",
        stripe_refund_id: stripe_refund_id,
        error: error,
        stacktrace: __STACKTRACE__
      )

      {:error, error}
  end

  # Helper function to get membership type from subscription ID
  defp get_membership_type_from_subscription_id(subscription_id) do
    require Ysc.Logging

    # Try to get subscription from our database first
    case Subscriptions.get_subscription_by_stripe_id(subscription_id) do
      nil ->
        # If not in database, try to get from Stripe API
        get_membership_type_from_stripe_subscription(subscription_id)

      subscription ->
        subscription = Repo.preload(subscription, :subscription_items)

        membership_type =
          case subscription.subscription_items do
            [item | _] ->
              membership_plans =
                Application.get_env(:ysc, :membership_plans, [])

              case Enum.find(
                     membership_plans,
                     &(&1.stripe_price_id == item.stripe_price_id)
                   ) do
                %{id: plan_id} when plan_id in [:family, "family"] -> :family
                _ -> :single
              end

            _ ->
              :single
          end

        Ysc.Logging.debug(
          "Membership type determined from database subscription",
          subscription_id: subscription_id,
          membership_type: membership_type
        )

        membership_type
    end
  end

  # Helper function to get membership type from Stripe subscription API
  defp get_membership_type_from_stripe_subscription(subscription_id) do
    case Ysc.Stripe.RetryHelper.stripe_retry(fn ->
           Stripe.Subscription.retrieve(subscription_id, %{
             expand: ["items.data.price"]
           })
         end) do
      {:ok, stripe_subscription} ->
        membership_type =
          case stripe_subscription.items.data do
            [item | _] ->
              price_id = item.price.id

              membership_plans =
                Application.get_env(:ysc, :membership_plans, [])

              case Enum.find(
                     membership_plans,
                     &(&1.stripe_price_id == price_id)
                   ) do
                %{id: plan_id} when plan_id in [:family, "family"] -> :family
                _ -> :single
              end

            _ ->
              :single
          end

        Ysc.Logging.debug("Membership type determined from Stripe subscription",
          subscription_id: subscription_id,
          membership_type: membership_type
        )

        membership_type

      {:error, reason} ->
        Ysc.Logging.warning(
          "Failed to retrieve subscription from Stripe, defaulting to single",
          subscription_id: subscription_id,
          error: inspect(reason)
        )

        :single
    end
  end

  # The free Clear Lake night: first payment (`subscription_create`) and each
  # automatic renewal (`subscription_cycle`). Plan changes
  # (`subscription_update`) are not renewals. Returns true when this invoice
  # carries a night, so the receipt email can say so.
  defp grant_membership_free_night(user, subscription_id, invoice) do
    billing_reason = invoice[:billing_reason] || invoice["billing_reason"]
    amount_paid = invoice[:amount_paid] || invoice["amount_paid"] || 0
    invoice_id = invoice[:id] || invoice["id"]

    collection_method =
      invoice[:collection_method] || invoice["collection_method"]

    result =
      cond do
        amount_paid <= 0 or
            billing_reason not in ["subscription_create", "subscription_cycle"] ->
          :not_eligible

        # Renewals earn the night only when they are charged automatically.
        billing_reason == "subscription_cycle" and
            collection_method == "send_invoice" ->
          :not_eligible

        not MembershipFreeNight.in_program?(invoice_paid_at(invoice)) ->
          :not_eligible

        wp_migration_event?(subscription_id) ->
          :not_eligible

        billing_reason == "subscription_create" ->
          MembershipFreeNight.grant_for_signup(user, subscription_id)

        true ->
          MembershipFreeNight.grant_for_renewal(user, invoice_id)
      end

    match?({:ok, _}, result)
  end

  # When the invoice was paid, falling back to when it was raised.
  defp invoice_paid_at(invoice) do
    transitions =
      invoice[:status_transitions] || invoice["status_transitions"] || %{}

    timestamp =
      Map.get(transitions, :paid_at) || Map.get(transitions, "paid_at") ||
        invoice[:created] || invoice["created"]

    if is_integer(timestamp), do: DateTime.from_unix!(timestamp)
  end

  # Helper function to enqueue membership renewal success email asynchronously
  defp enqueue_membership_renewal_success_email(
         user,
         membership_type,
         amount,
         renewal_date,
         billing_reason,
         proration_details,
         free_night?
       ) do
    try do
      email_module = YscWeb.Emails.MembershipRenewalSuccess

      email_data =
        email_module.prepare_email_data(
          user,
          membership_type,
          amount,
          renewal_date,
          billing_reason,
          proration_details
        )
        |> Map.put(:free_night, free_night?)

      subject = email_module.get_subject(email_data)
      template_name = email_module.get_template_name()

      # Generate idempotency key from user ID and renewal date to prevent duplicate emails
      idempotency_key =
        "membership_renewal_success_#{user.id}_#{Date.to_iso8601(renewal_date)}"

      Ysc.Logging.info("Enqueuing membership renewal success email",
        user_id: user.id,
        email: user.email,
        membership_type: membership_type,
        amount: Money.to_string!(amount),
        renewal_date: Date.to_iso8601(renewal_date),
        has_proration_details: !is_nil(proration_details)
      )

      # Enqueue email job asynchronously - failures won't affect webhook processing
      YscWeb.Emails.Notifier.schedule_email(
        user.email,
        idempotency_key,
        subject,
        template_name,
        email_data,
        "",
        user.id
      )

      :ok
    rescue
      error ->
        # Log error but don't fail webhook processing
        Ysc.Logging.error("Failed to enqueue membership renewal success email",
          user_id: user.id,
          error: Exception.message(error),
          stacktrace: Exception.format_stacktrace(__STACKTRACE__)
        )

        :ok
    end
  end

  # Helper function to enqueue membership payment confirmation email asynchronously
  defp enqueue_membership_payment_confirmation_email(
         user,
         membership_type,
         amount,
         payment_date,
         paid_elsewhere,
         free_night?
       ) do
    require Ysc.Logging

    try do
      Ysc.Logging.info("Enqueuing membership payment confirmation email",
        user_id: user.id,
        email: user.email,
        membership_type: membership_type,
        amount: Money.to_string!(amount),
        payment_date: Date.to_iso8601(payment_date),
        paid_elsewhere: paid_elsewhere
      )

      # Enqueue email job asynchronously - failures won't affect webhook processing
      YscWeb.Emails.Notifier.deliver_membership_payment_confirmation(
        user,
        membership_type,
        amount,
        payment_date,
        paid_elsewhere: paid_elsewhere,
        free_night: free_night?
      )

      :ok
    rescue
      error ->
        # Log error but don't fail webhook processing
        Ysc.Logging.error(
          "Failed to enqueue membership payment confirmation email",
          user_id: user.id,
          error: Exception.message(error),
          stacktrace: Exception.format_stacktrace(__STACKTRACE__)
        )

        :ok
    end
  end

  # Helper function to enqueue membership payment failure email asynchronously
  defp enqueue_membership_payment_failure_email(
         user,
         membership_type,
         is_renewal,
         invoice_id,
         billing_reason,
         collection_method
       ) do
    require Ysc.Logging

    try do
      email_module = YscWeb.Emails.MembershipPaymentFailure

      email_data =
        email_module.prepare_email_data(
          user,
          membership_type,
          is_renewal,
          invoice_id,
          billing_reason,
          collection_method
        )

      subject = email_module.get_subject()
      template_name = email_module.get_template_name()

      # Generate idempotency key from invoice ID to prevent duplicate emails
      idempotency_key = "membership_payment_failure_#{invoice_id}"

      Ysc.Logging.info("Enqueuing membership payment failure email",
        user_id: user.id,
        email: user.email,
        membership_type: membership_type,
        is_renewal: is_renewal,
        invoice_id: invoice_id
      )

      # Enqueue email job asynchronously - failures won't affect webhook processing
      YscWeb.Emails.Notifier.schedule_email(
        user.email,
        idempotency_key,
        subject,
        template_name,
        email_data,
        "",
        user.id
      )

      :ok
    rescue
      error ->
        # Log error but don't fail webhook processing
        Ysc.Logging.error("Failed to enqueue membership payment failure email",
          user_id: user.id,
          invoice_id: invoice_id,
          error: Exception.message(error),
          stacktrace: Exception.format_stacktrace(__STACKTRACE__)
        )

        :ok
    end
  end

  # Helper function to enqueue QuickBooks sync for payout only if:
  # 1. All linked payments/refunds are synced
  # 2. Fee_total is populated
  # 3. Linking is complete (at least one payment or refund linked, or none expected)
  defp enqueue_quickbooks_sync_payout_if_ready(%Ledgers.Payout{} = payout) do
    require Ysc.Logging

    # Reload payout with payments and refunds
    payout = Ledgers.get_payout!(payout.id)

    # Check if fee_total is populated (required for QuickBooks sync)
    fee_total_populated = payout.fee_total != nil

    # Check if all linked payments are synced
    all_payments_synced =
      Enum.all?(payout.payments, fn payment ->
        payment.quickbooks_sync_status == "synced" &&
          payment.quickbooks_sales_receipt_id != nil
      end)

    # Check if all linked refunds are synced
    all_refunds_synced =
      Enum.all?(payout.refunds, fn refund ->
        refund.quickbooks_sync_status == "synced" &&
          refund.quickbooks_sales_receipt_id != nil
      end)

    # Check if we have at least one payment or refund linked (or none expected)
    # If we have payments/refunds, they must all be synced
    has_transactions = payout.payments != [] || payout.refunds != []

    linking_complete =
      if has_transactions,
        do: all_payments_synced && all_refunds_synced,
        else: true

    # Enqueueing here is safe even for a payout that already has a
    # QuickBooks deposit: Sync.sync_payout/1 checks quickbooks_deposit_id
    # itself and, when one exists, diffs it against QuickBooks before
    # deciding whether to leave it alone, sparse-update it, or (if it's too
    # old to safely auto-correct) alert instead of touching it. It never
    # blindly re-creates.
    cond do
      fee_total_populated && linking_complete ->
        Ysc.Logging.info(
          "Payout ready for QuickBooks sync - all conditions met",
          payout_id: payout.id,
          payments_count: length(payout.payments),
          refunds_count: length(payout.refunds),
          fee_total:
            if(payout.fee_total,
              do: Money.to_string!(payout.fee_total),
              else: "not set"
            ),
          all_payments_synced: all_payments_synced,
          all_refunds_synced: all_refunds_synced
        )

        # Mark payout as pending sync
        payout
        |> Ledgers.Payout.changeset(%{quickbooks_sync_status: "pending"})
        |> Ysc.Repo.update()

        # Enqueue sync job
        %{payout_id: to_string(payout.id)}
        |> YscWeb.Workers.QuickbooksSyncPayoutWorker.new()
        |> Oban.insert()

        :ok

      true ->
        unsynced_payments =
          Enum.count(payout.payments, &(&1.quickbooks_sync_status != "synced"))

        unsynced_refunds =
          Enum.count(payout.refunds, &(&1.quickbooks_sync_status != "synced"))

        Ysc.Logging.info(
          "Payout not ready for QuickBooks sync - waiting for conditions to be met",
          payout_id: payout.id,
          fee_total_populated: fee_total_populated,
          unsynced_payments: unsynced_payments,
          unsynced_refunds: unsynced_refunds,
          total_payments: length(payout.payments),
          total_refunds: length(payout.refunds),
          all_payments_synced: all_payments_synced,
          all_refunds_synced: all_refunds_synced
        )

        :ok
    end
  rescue
    error ->
      require Ysc.Logging

      Ysc.Logging.error(
        "Failed to check if payout is ready for QuickBooks sync",
        payout_id: payout.id,
        error: inspect(error)
      )

      :ok
  end

  defp wp_migration_event?(subscription_id) when is_binary(subscription_id) do
    if Ysc.Settings.get_setting_safe("wp_migration_active") != "true" do
      false
    else
      case Ysc.Stripe.RetryHelper.stripe_retry(fn ->
             Stripe.Subscription.retrieve(subscription_id)
           end) do
        {:ok, %{metadata: %{"wp_migration" => "true"}}} -> true
        _ -> false
      end
    end
  end

  defp wp_migration_event?(_), do: false

  # Updates the Google Wallet membership pass after a subscription change.
  # Only fires when:
  #   - Google Wallet is configured
  #   - The subscription belongs to a user
  #   - The subscription is active/trialing (not cancelled/expired)
  #   - current_period_end was actually updated in this webhook
  # Runs in a background Task so HTTP latency never delays webhook processing.
  # Enqueues an Oban job to update the Google Wallet membership pass after renewal.
  #
  # Using Oban.insert (rather than Task.start) ensures the job row is written to
  # oban_jobs inside the same database transaction that is already open in
  # process_webhook_event/2. If that outer transaction rolls back (e.g. because
  # marking the webhook event as processed fails), the job insert is rolled back
  # too and the Google Wallet PATCH never fires. If the transaction commits, the
  # Oban worker picks up the job and performs the PATCH safely post-commit.
  defp maybe_update_google_wallet_membership(updated_subscription, attrs) do
    active_statuses = ["active", "trialing"]
    status = updated_subscription.stripe_status
    period_end = updated_subscription.current_period_end
    user_id = updated_subscription.user_id

    with true <- Ysc.GoogleWallet.configured?(),
         true <- is_binary(user_id),
         true <- status in active_statuses,
         true <- Map.has_key?(attrs, :current_period_end),
         %DateTime{} <- period_end do
      job_args = %{
        "user_id" => user_id,
        "period_end" => DateTime.to_iso8601(period_end)
      }

      case Oban.insert(Ysc.GoogleWallet.MembershipUpdateWorker.new(job_args)) do
        {:ok, _job} ->
          :ok

        {:error, reason} ->
          Ysc.Logging.error(
            "Google Wallet: failed to enqueue membership update job",
            user_id: user_id,
            error: inspect(reason)
          )
      end
    end

    :ok
  end

  defp log_stripe_fetch_failure(message, opts) do
    if expected_stripe_fetch_failure?(Keyword.get(opts, :error)) do
      Ysc.Logging.warning(message, opts)
    else
      Ysc.Logging.error(message, opts)
    end
  end

  defp expected_stripe_fetch_failure?(:not_implemented), do: true

  defp expected_stripe_fetch_failure?(error) when is_binary(error) do
    String.contains?(to_string(error), "not_implemented")
  end

  defp expected_stripe_fetch_failure?(_), do: false

  @doc false
  def ci_query_explain_query do
    alias Ysc.Ci.QueryExplain.Fixtures
    alias Ysc.Subscriptions.SubscriptionItem

    subscription_id = Fixtures.ulid()

    from(s in SubscriptionItem,
      where: s.subscription_id == ^subscription_id,
      where: s.stripe_id not in ^["ci_stripe_item"]
    )
  end

  # Ticket orders are fulfilled or released inside the webhook transaction, so
  # availability is signalled again now that the change is visible.
  defp broadcast_ticket_availability_after_commit(%{
         data: %{object: %{} = object}
       }) do
    with %{} = metadata <-
           Map.get(object, :metadata) || Map.get(object, "metadata"),
         id when is_binary(id) <-
           Map.get(metadata, "ticket_order_id") ||
             Map.get(metadata, :ticket_order_id),
         {:ok, ticket_order_id} <- Ecto.ULID.cast(id) do
      Ysc.Tickets.broadcast_availability_for_order(ticket_order_id)
    else
      _ -> :ok
    end
  end

  defp broadcast_ticket_availability_after_commit(_event), do: :ok

  defp ticket_order_id_from_payment_intent(payment_intent) do
    payment_intent
    |> Map.get(:metadata, Map.get(payment_intent, "metadata", %{}))
    |> then(fn metadata ->
      Map.get(metadata, "ticket_order_id") ||
        Map.get(metadata, :ticket_order_id)
    end)
  end

  defp merch_order_id_from_payment_intent(payment_intent) do
    payment_intent
    |> Map.get(:metadata, Map.get(payment_intent, "metadata", %{}))
    |> then(fn metadata ->
      Map.get(metadata, "merch_order_id") || Map.get(metadata, :merch_order_id)
    end)
  end

  defp payment_intent_id_from_map(%{id: id}) when is_binary(id), do: id
  defp payment_intent_id_from_map(%{"id" => id}) when is_binary(id), do: id
  defp payment_intent_id_from_map(_), do: nil

  defp maybe_handle_ticket_payment_webhook(event_type, payment_intent) do
    cond do
      ticket_order_id_from_payment_intent(payment_intent) ->
        Ysc.Tickets.WebhookHandler.handle_webhook_event(
          event_type,
          %{"id" => payment_intent_id_from_map(payment_intent)}
        )

      merch_order_id_from_payment_intent(payment_intent) ->
        Ysc.Merch.WebhookHandler.handle_webhook_event(
          event_type,
          %{"id" => payment_intent_id_from_map(payment_intent)}
        )

      true ->
        :ok
    end
  end
end
