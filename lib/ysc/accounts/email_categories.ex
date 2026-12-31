defmodule Ysc.Accounts.EmailCategories do
  @moduledoc """
  Maps email templates to notification categories for user preference checking.
  """

  alias Ysc.Newsletter

  @type category :: :account | :event | :newsletter

  # Templates that should have reply-to set to memberships@ysc.org
  @membership_reply_to_templates MapSet.new([
                                   "application_approved",
                                   "application_approved_family_linked",
                                   "application_rejected",
                                   "application_submitted",
                                   "family_invite",
                                   "family_invite_accepted",
                                   "family_invite_cancelled",
                                   "family_member_removed",
                                   "family_member_aged_out",
                                   "family_member_aged_out_primary",
                                   "membership_payment_confirmation",
                                   "membership_payment_failure",
                                   "membership_payment_reminder_7day",
                                   "membership_payment_reminder_30day",
                                   "membership_renewal_payment_method_reminder",
                                   "membership_renewal_reminder",
                                   "membership_renewal_success",
                                   "membership_ended",
                                   "membership_free_night_reminder",
                                   "welcome_email"
                                 ])

  # Map of email template names to their notification categories
  @template_categories %{
    # Account notifications (cannot be disabled)
    "reset_password" => :account,
    "password_changed" => :account,
    "passkey_added" => :account,
    "new_sign_in_detected" => :account,
    "change_email" => :account,
    "email_changed" => :account,
    "application_submitted" => :account,
    "application_approved" => :account,
    "application_approved_family_linked" => :account,
    "application_rejected" => :account,
    "conduct_violation_confirmation" => :account,
    "volunteer_confirmation" => :account,
    "membership_payment_failure" => :account,
    "membership_payment_confirmation" => :account,
    # Receipt for a donation; sent to non-members too, so it cannot be disabled.
    "donation_thank_you" => :account,
    # Private design link for a thank-you tile, sent by an admin.
    "tile_design_link" => :account,
    "membership_renewal_success" => :account,
    "membership_renewal_reminder" => :account,
    "membership_ended" => :account,
    "membership_payment_reminder_7day" => :account,
    "membership_payment_reminder_30day" => :account,
    "welcome_email" => :account,
    "membership_free_night_reminder" => :account,
    "booking_checkin_reminder" => :account,
    "expense_report_confirmation" => :account,
    "expense_report_rejected" => :account,
    # Board/admin notifications (always sent, no user preference check)
    "admin_application_submitted" => :account,
    "admin_membership_report" => :account,
    "admin_access_review" => :account,
    "nonmember_income_board_alert" => :account,
    "payout_reconciliation_mismatch" => :account,
    "conduct_violation_board_notification" => :account,
    "volunteer_board_notification" => :account,
    "contact_form_board_notification" => :account,
    "post_comment_board_notification" => :account,
    # Member-facing reply alert for article comments
    "post_comment_reply_notification" => :account,
    "expense_report_treasurer_notification" => :account,
    "newsletter_stats_snapshot" => :account,
    # Event notifications (can be disabled)
    "ticket_purchase_confirmation" => :account,
    # Sent to non-members a ticket was bought for; no user preferences apply.
    "ticket_recipient_notification" => :account,
    "ticket_reservation_created" => :account,
    "ticket_order_refund" => :account,
    "merch_order_confirmation" => :account,
    "merch_admin_order_board_notification" => :account,
    "merch_order_shipped" => :account,
    "merch_order_update" => :account,
    "merch_order_attention_board_notification" => :account,
    # Cancellation notices must reach every ticket holder, so they ignore
    # event notification preferences.
    "event_cancellation_notification" => :account,
    "outage_notification" => :account,
    # Promised in the ticket confirmation ("a reminder email 24 hours before
    # the event"), so it ignores event notification preferences.
    "event_reminder" => :account,
    # Members ask for these by joining a waitlist or offering a ticket, and an
    # offer is only open for a limited time.
    "waitlist_update" => :account,
    "event_notification" => :event,
    "event_update_notification" => :event,
    "save_the_date_available" => :event,
    "tahoe_winter_weekend_available" => :event,
    "tahoe_summer_buyout_available" => :event,
    # Booking notifications (can be disabled)
    "booking_confirmation" => :account,
    "booking_entitlement_granted" => :account,
    "booking_refund_processed" => :account,
    "booking_refund_pending" => :account,
    "account_setup_verification" => :account,
    # Sign-in codes: the member just asked for one, so it must always send.
    "login_code" => :account,
    "family_invite" => :account,
    "family_invite_accepted" => :account,
    "family_invite_cancelled" => :account,
    "family_member_removed" => :account,
    "family_member_aged_out" => :account,
    "family_member_aged_out_primary" => :account,
    # Double opt-in confirmation — must always send regardless of newsletter
    # preference, since it's what grants that preference in the first place.
    "newsletter_confirmation" => :account,
    # Newsletter (preference checked via newsletter_subscribers when sent through EmailNotifier)
    "newsletter_edition" => :newsletter
  }

  @doc """
  Gets the notification category for a given email template.

  ## Examples

      iex> get_category("reset_password")
      :account

      iex> get_category("ticket_purchase_confirmation")
      :event

      iex> get_category("unknown_template")
      :account

  """
  @spec get_category(String.t()) :: category()
  def get_category(template_name) when is_binary(template_name) do
    Map.get(@template_categories, template_name, :account)
  end

  def get_category(_), do: :account

  @doc """
  Returns whether a template is exempt from hard-bounce suppression.

  Account emails (password reset, sign-in alerts, email change, receipts, ...)
  are always attempted: a prior bounce on the address must never silently stop
  a user from recovering or securing their account. Newsletter and event mail
  stay suppressed after a hard bounce to protect sender reputation.

  ## Examples

      iex> bypasses_suppression?("reset_password")
      true

      iex> bypasses_suppression?("newsletter_edition")
      false

  """
  @spec bypasses_suppression?(String.t()) :: boolean()
  def bypasses_suppression?(template_name) do
    get_category(template_name) == :account
  end

  @doc """
  Returns whether Amazon SES should rewrite links for click tracking.

  Only `:newsletter` category templates keep click tracking. All other templates
  get `ses:no-track` injected on anchor tags at send time via
  `Ysc.Email.LinkTracking`.

  To enable click tracking on a new email type, add it to `@template_categories`
  with category `:newsletter`.
  """
  @spec link_tracking_enabled?(String.t()) :: boolean()
  def link_tracking_enabled?(template_name) when is_binary(template_name) do
    get_category(template_name) == :newsletter
  end

  def link_tracking_enabled?(_), do: false

  @doc """
  Returns the reply-to email for membership-related templates, or nil for others.

  Membership emails use memberships@ysc.org so replies go to the membership team.
  """
  @spec get_reply_to(String.t()) :: String.t() | nil
  def get_reply_to(template_name) when is_binary(template_name) do
    if MapSet.member?(@membership_reply_to_templates, template_name) do
      Ysc.EmailConfig.membership_email()
    else
      nil
    end
  end

  def get_reply_to(_), do: nil

  @doc """
  Checks if a user should receive an email based on their notification preferences.

  Account notifications always return true (cannot be disabled).
  Event and newsletter notifications check user preferences.

  ## Examples

      iex> should_send_email?(user, "reset_password")
      true

      iex> should_send_email?(%{event_notifications: false}, "ticket_purchase_confirmation")
      false

  """
  @spec should_send_email?(map(), String.t()) :: boolean()
  def should_send_email?(user, template_name) when is_binary(template_name) do
    if Ysc.Accounts.receives_outbound_comms?(user) do
      case get_category(template_name) do
        :account ->
          # Account notifications cannot be disabled
          true

        :event ->
          # Check if user has event notifications enabled
          Map.get(user, :event_notifications, true)

        :newsletter ->
          # Newsletter preference lives in newsletter_subscribers
          case user && user.email &&
                 Newsletter.get_subscriber_by_email(user.email) do
            nil -> false
            subscriber -> subscriber.subscribed
          end
      end
    else
      false
    end
  end

  def should_send_email?(_, _), do: true
end
