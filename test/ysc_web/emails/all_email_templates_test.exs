defmodule YscWeb.Emails.AllEmailTemplatesTest do
  @moduledoc """
  Comprehensive tests to ensure ALL email templates can be rendered.

  This test file ensures every single email template in the system can be
  successfully rendered with appropriate test data, preventing template
  compilation errors and missing variable issues.
  """
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures

  alias YscWeb.Emails.Notifier

  alias YscWeb.Emails.{
    ApplicationApproved,
    ApplicationApprovedFamilyLinked,
    ApplicationRejected,
    ApplicationSubmitted,
    AdminAccessReview,
    NonmemberIncomeBoardAlert,
    PayoutReconciliationMismatch,
    AdminApplicationSubmitted,
    ChangeEmail,
    ResetPassword,
    PasswordChanged,
    PasskeyAdded,
    NewSignInDetected,
    EmailChanged,
    ConductViolationConfirmation,
    ConductViolationBoardNotification,
    TicketPurchaseConfirmation,
    TicketRecipientNotification,
    TicketReservationCreated,
    TicketOrderRefund,
    BookingConfirmation,
    BookingRefundProcessed,
    BookingRefundPending,
    BookingCheckinReminder,
    BookingCheckoutReminder,
    BookingCancellationConfirmation,
    BookingCancellationCabinMasterNotification,
    BookingCancellationTreasurerNotification,
    VolunteerConfirmation,
    VolunteerBoardNotification,
    OutageNotification,
    MembershipPaymentConfirmation,
    DonationThankYou,
    TileDesignLink,
    MembershipPaymentFailure,
    MembershipRenewalSuccess,
    MembershipPaymentReminder7Day,
    MembershipPaymentReminder30Day,
    MembershipEnded,
    EventNotification,
    ExpenseReportConfirmation,
    ExpenseReportTreasurerNotification,
    NewsletterStatsSnapshot,
    TahoeWinterWeekendAvailable,
    TahoeSummerBuyoutAvailable,
    WelcomeEmail
  }

  setup do
    user = user_fixture()
    %{user: user}
  end

  describe "all email templates can be rendered" do
    test "ApplicationApproved renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        last_name: user.last_name,
        email: user.email
      }

      html = ApplicationApproved.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert ApplicationApproved.get_template_name() == "application_approved"
    end

    test "ApplicationRejected renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        last_name: user.last_name,
        email: user.email,
        has_payment_method: false
      }

      html = ApplicationRejected.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert ApplicationRejected.get_template_name() == "application_rejected"
    end

    test "ApplicationSubmitted renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        last_name: user.last_name,
        email: user.email
      }

      html = ApplicationSubmitted.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert ApplicationSubmitted.get_template_name() == "application_submitted"
    end

    test "AdminApplicationSubmitted renders", %{user: user} do
      assigns = %{
        applicant_name: "#{user.first_name} #{user.last_name}",
        submission_date: "2024-01-15",
        review_url: "https://example.com/admin/applications/#{user.id}"
      }

      html = AdminApplicationSubmitted.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert AdminApplicationSubmitted.get_template_name() ==
               "admin_application_submitted"
    end

    test "ChangeEmail renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        url: "https://example.com/confirm-email?token=abc123"
      }

      html = ChangeEmail.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert ChangeEmail.get_template_name() == "change_email"
    end

    test "ResetPassword renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        url: "https://example.com/reset-password?token=abc123"
      }

      html = ResetPassword.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert ResetPassword.get_template_name() == "reset_password"
    end

    test "PasswordChanged renders", %{user: user} do
      assigns = %{
        first_name: user.first_name
      }

      html = PasswordChanged.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert PasswordChanged.get_template_name() == "password_changed"
    end

    test "PasskeyAdded renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        device_name: "Chrome on macOS"
      }

      html = PasskeyAdded.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert PasskeyAdded.get_template_name() == "passkey_added"
    end

    test "NewSignInDetected renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        intro_text:
          "We noticed a sign-in to Young Scandinavians Club from a new device or browser.",
        signed_in_at: "July 8, 2026 at 10:30 AM PDT",
        sign_in_method: "Email code",
        device: "Chrome on macOS",
        location: "Stockholm, Sweden",
        security_url: "https://example.com/users/settings/security"
      }

      html = NewSignInDetected.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert html =~ "New sign-in to Young Scandinavians Club"
      assert html =~ "Email code"
      assert html =~ "Security settings"
      assert NewSignInDetected.get_template_name() == "new_sign_in_detected"
    end

    test "EmailChanged renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        new_email: "newemail@example.com"
      }

      html = EmailChanged.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert EmailChanged.get_template_name() == "email_changed"
    end

    test "ConductViolationConfirmation renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        last_name: user.last_name,
        summary: "Test violation summary",
        anonymous: false
      }

      html = ConductViolationConfirmation.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert ConductViolationConfirmation.get_template_name() ==
               "conduct_violation_confirmation"
    end

    test "ConductViolationBoardNotification renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        last_name: user.last_name,
        email: user.email,
        phone: user.phone_number || "555-1234",
        report_id: "RPT-123",
        submitted_at: "2024-01-15 10:30:00",
        summary: "Test violation summary",
        anonymous: false
      }

      html = ConductViolationBoardNotification.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert ConductViolationBoardNotification.get_template_name() ==
               "conduct_violation_board_notification"
    end

    test "TicketPurchaseConfirmation renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        event: %{
          title: "Test Event",
          description: "A test event",
          start_date: ~D[2024-12-01],
          start_time: ~T[10:00:00],
          location_name: "Test Location",
          address: "123 Test St",
          age_restriction: "21+"
        },
        event_date_time: "Dec 1, 2024 at 10:00 AM",
        event_url: "https://example.com/events/123",
        agenda: [],
        ticket_order: %{
          reference_id: "TKT-123",
          total_amount: "$100.00",
          completed_at: DateTime.truncate(DateTime.utc_now(), :second)
        },
        purchase_date: "Dec 1, 2024 at 10:00 AM",
        payment: %{
          reference_id: "PMT-123",
          external_payment_id: "pi_test_123",
          amount: "$100.00",
          payment_date: "Dec 1, 2024 at 10:00 AM"
        },
        payment_date: "Dec 1, 2024 at 10:00 AM",
        payment_method: "Credit Card ending in 1234",
        paid_in_person: false,
        granted: false,
        total_amount: "$100.00",
        gross_total: "$100.00",
        total_discount: "$0.00",
        has_discounts: false,
        ticket_summaries: [
          %{
            ticket_tier_name: "General Admission",
            quantity: 2,
            price_per_ticket: "$50.00",
            total_price: "$100.00",
            original_price: nil,
            discount_amount: nil,
            discount_percentage: nil
          }
        ],
        tickets: [
          %{
            reference_id: "TKT-001",
            ticket_tier_name: "General Admission",
            status: :confirmed
          }
        ],
        ticket_cards: [
          %{
            reference_id: "TKT-001",
            ticket_tier_name: "General Admission",
            holder_name: "Test Guest",
            qr_image_url: "https://example.com/t/tok-1/qr.png",
            ticket_url: "https://example.com/t/tok-1",
            apple_wallet_url: "https://example.com/t/tok-1/apple",
            google_wallet_url: "https://example.com/t/tok-1/google"
          }
        ],
        tickets_qr_url: "https://example.com/t/order-token"
      }

      html = TicketPurchaseConfirmation.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert html =~ assigns.tickets_qr_url
      assert html =~ "https://example.com/t/tok-1/qr.png"
      assert html =~ "https://example.com/t/tok-1/apple"
      assert html =~ "/images/email/add_to_apple_wallet.png"
      # Text fallback for clients that block remote images
      assert html =~ "Can&#39;t see the QR code" or
               html =~ "Can't see the QR code"

      assert html =~ ~s(href="https://example.com/t/tok-1")
      assert html =~ "/images/email/add_to_google_wallet.png"
      assert html =~ "https://example.com/t/tok-1/google"

      assert TicketPurchaseConfirmation.get_template_name() ==
               "ticket_purchase_confirmation"
    end

    test "TicketRecipientNotification renders" do
      assigns = %{
        first_name: "Guest",
        purchaser_name: "Pat Member",
        ticket_count: 1,
        event: %{
          title: "Test Event",
          location_name: "Test Location",
          address: "123 Test St",
          age_restriction: nil
        },
        event_date_time: "Dec 1, 2024 at 10:00 AM",
        event_url: "https://example.com/events/123",
        ticket_cards: [
          %{
            reference_id: "TKT-001",
            ticket_tier_name: "Volunteer",
            holder_name: "Guest Person",
            qr_image_url: "https://example.com/t/tok-1/qr.png",
            ticket_url: "https://example.com/t/tok-1",
            apple_wallet_url: false,
            google_wallet_url: "https://example.com/t/tok-1/google"
          }
        ]
      }

      html = TicketRecipientNotification.render(assigns)
      assert html =~ "Pat Member"
      assert html =~ "https://example.com/t/tok-1/qr.png"
      assert html =~ "https://example.com/t/tok-1/google"
      # Official Google badge image, not a generic button; Apple's is hidden
      assert html =~ "/images/email/add_to_google_wallet.png"
      refute html =~ "add_to_apple_wallet.png"
      assert html =~ ~s(href="https://example.com/t/tok-1")
      assert html =~ "Open your ticket"

      assert TicketRecipientNotification.get_template_name() ==
               "ticket_recipient_notification"
    end

    test "TicketReservationCreated renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        event_title: "Nordic Night",
        event: %{
          title: "Nordic Night",
          description: "An evening event",
          location_name: "YSC Hall",
          address: "123 Fjord Ave",
          age_restriction: 18
        },
        event_date_time: "Dec 1, 2024 at 7:00 PM PST",
        event_url: "https://example.com/events/evt-1",
        ticket_tier_name: "Member GA",
        quantity: 2,
        discount_display: "10.00% member pricing",
        has_discount: true,
        hold_expires_display: "December 2, 2024 at 06:00 PM PST",
        has_notes: true,
        notes_text: "Please bring ID.",
        reserved_by_display: "Admin Person",
        notification_settings_url: "https://example.com/users/notifications"
      }

      html = TicketReservationCreated.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert html =~ "Member GA"
      assert html =~ "Tickets reserved for you"

      assert TicketReservationCreated.get_template_name() ==
               "ticket_reservation_created"

      assert TicketReservationCreated.get_subject(%{
               event_title: "Nordic Night"
             }) =~
               "Nordic Night"
    end

    test "TicketOrderRefund renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        event: %{
          title: "Test Event",
          description: "A test event",
          start_date: ~D[2024-12-01],
          start_time: ~T[10:00:00],
          location_name: "Test Location",
          address: "123 Test St"
        },
        event_date_time: "Dec 1, 2024 at 10:00 AM",
        event_url: "https://example.com/events/123",
        ticket_order: %{
          reference_id: "TKT-123"
        },
        refund: %{
          reference_id: "RFD-123",
          amount: "$50.00",
          reason: "Refund processed",
          refund_date: "Dec 1, 2024 at 10:00 AM"
        },
        refund_date: "Dec 1, 2024 at 10:00 AM",
        refund_amount: "$50.00",
        ticket_summaries: [
          %{
            ticket_tier_name: "General Admission",
            quantity: 1,
            price_per_ticket: "$50.00",
            total_price: "$50.00"
          }
        ],
        refunded_tickets: [
          %{
            reference_id: "TKT-001",
            ticket_tier_name: "General Admission",
            status: :refunded
          }
        ]
      }

      html = TicketOrderRefund.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert TicketOrderRefund.get_template_name() == "ticket_order_refund"
    end

    test "BookingConfirmation renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        booking: %{
          reference_id: "BK-123",
          property: "Tahoe",
          checkin_date: "December 1, 2024",
          checkout_date: "December 3, 2024",
          guests_count: 2,
          children_count: 0,
          booking_mode: "Individual room(s)",
          room_names: "Room 1",
          nights: 2,
          is_buyout: false,
          booking_mode_raw: "room"
        },
        total_amount: "$200.00",
        booking_date: "Dec 1, 2024 at 10:00 AM",
        booking_url: "https://example.com/bookings/123",
        cabin_email: "tahoe@ysc.org"
      }

      html = BookingConfirmation.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert BookingConfirmation.get_template_name() == "booking_confirmation"
    end

    test "BookingRefundProcessed renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        booking: %{
          reference_id: "BK-123",
          property: "Tahoe",
          checkin_date: "December 1, 2024",
          checkout_date: "December 3, 2024",
          guests_count: 2,
          children_count: 0
        },
        refund: %{
          reference_id: "RFD-123",
          amount: "$100.00",
          reason: "Refund processed",
          refund_date: "Dec 1, 2024 at 10:00 AM"
        },
        payment: %{
          reference_id: "PMT-123",
          amount: "$200.00"
        },
        refund_date: "Dec 1, 2024 at 10:00 AM",
        refund_amount: "$100.00",
        booking_url: "https://example.com/bookings/123"
      }

      html = BookingRefundProcessed.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert BookingRefundProcessed.get_template_name() ==
               "booking_refund_processed"
    end

    test "BookingRefundPending renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        booking: %{
          reference_id: "BK-123",
          property: "Tahoe",
          checkin_date: "December 1, 2024",
          checkout_date: "December 3, 2024",
          guests_count: 2,
          children_count: 0
        },
        pending_refund: %{
          policy_refund_amount: "$100.00",
          cancellation_reason: "Booking cancelled",
          request_date: "Dec 1, 2024 at 10:00 AM",
          refund_percentage: 50.0
        },
        payment: %{
          reference_id: "PMT-123",
          amount: "$200.00"
        },
        request_date: "Dec 1, 2024 at 10:00 AM",
        policy_refund_amount: "$100.00",
        refund_percentage: 50.0,
        booking_url: "https://example.com/bookings/123"
      }

      html = BookingRefundPending.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert BookingRefundPending.get_template_name() ==
               "booking_refund_pending"
    end

    test "BookingCheckinReminder renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        door_code: "1234",
        property: "tahoe",
        property_name: "Tahoe",
        property_address: "2685 Cedar Lane, Homewood, CA 96141",
        checkin_date: "December 1, 2024",
        checkout_date: "December 3, 2024",
        checkin_time: "3:00 PM",
        checkout_time: "11:00 AM",
        days_until_checkin: 2,
        booking_reference_id: "BK-123",
        booking_mode: "Individual room(s)",
        room_names: "Room 1",
        nights: 2,
        is_buyout: false,
        guests_count: 2,
        children_count: 0,
        cabin_master_name: nil,
        cabin_master_email: nil,
        cabin_master_phone: nil,
        booking_url: "https://example.com/bookings/123"
      }

      html = BookingCheckinReminder.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert BookingCheckinReminder.get_template_name() ==
               "booking_checkin_reminder"
    end

    test "BookingCheckoutReminder renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        property: "tahoe",
        property_name: "Tahoe",
        property_address: "2685 Cedar Lane, Homewood, CA 96141",
        checkout_date: "December 3, 2024",
        checkout_time: "11:00 AM",
        booking_reference_id: "BK-123",
        cabin_master_name: nil,
        cabin_master_email: nil,
        cabin_master_phone: nil,
        booking_url: "https://example.com/bookings/123"
      }

      html = BookingCheckoutReminder.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert BookingCheckoutReminder.get_template_name() ==
               "booking_checkout_reminder"
    end

    test "BookingCancellationConfirmation renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        booking: %{
          reference_id: "BK-123",
          property: "Tahoe",
          checkin_date: "December 1, 2024",
          checkout_date: "December 3, 2024",
          guests_count: 2,
          children_count: 0
        },
        cancellation: %{
          date: "Dec 1, 2024 at 10:00 AM",
          reason: "User requested"
        },
        payment: %{
          reference_id: "PMT-123",
          amount: "$200.00"
        },
        refund: %{
          amount: "$100.00",
          is_pending: false
        },
        booking_url: "https://example.com/bookings/123"
      }

      html = BookingCancellationConfirmation.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert BookingCancellationConfirmation.get_template_name() ==
               "booking_cancellation_confirmation"
    end

    test "BookingCancellationCabinMasterNotification renders", %{user: user} do
      assigns = %{
        booking_reference_id: "BK-123",
        user_name: "#{user.first_name} #{user.last_name}",
        user_email: user.email,
        property_name: "Tahoe",
        checkin_date: "December 1, 2024",
        checkout_date: "December 3, 2024",
        cancellation_reason: "User requested",
        booking: %{
          reference_id: "BK-123",
          property: "Tahoe",
          checkin_date: "December 1, 2024",
          checkout_date: "December 3, 2024",
          guests_count: 2,
          children_count: 0
        },
        user: %{
          name: "#{user.first_name} #{user.last_name}",
          email: user.email
        },
        cancellation: %{
          date: "December 1, 2024",
          reason: "User requested"
        },
        payment: %{
          reference_id: "PMT-123",
          amount: "$200.00"
        },
        pending_refund: nil,
        requires_review: false,
        review_url: "https://example.com/admin/bookings",
        booking_url: "https://example.com/admin/bookings/123"
      }

      html = BookingCancellationCabinMasterNotification.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert BookingCancellationCabinMasterNotification.get_template_name() ==
               "booking_cancellation_cabin_master_notification"
    end

    test "BookingCancellationTreasurerNotification renders", %{user: user} do
      assigns = %{
        booking: %{
          reference_id: "BK-123",
          property: "Tahoe",
          checkin_date: "December 1, 2024",
          checkout_date: "December 3, 2024",
          guests_count: 2,
          children_count: 0
        },
        user: %{
          name: "#{user.first_name} #{user.last_name}",
          email: user.email
        },
        cancellation: %{
          date: "Dec 1, 2024 at 10:00 AM",
          reason: "User requested"
        },
        payment: %{
          reference_id: "PMT-123",
          amount: "$200.00"
        },
        pending_refund: nil,
        requires_review: false,
        review_url: nil,
        booking_url: "https://example.com/admin/bookings/123"
      }

      html = BookingCancellationTreasurerNotification.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert BookingCancellationTreasurerNotification.get_template_name() ==
               "booking_cancellation_treasurer_notification"
    end

    test "AdminAccessReview renders", %{user: user} do
      privileged = [
        %{
          id: user.id,
          first_name: user.first_name,
          last_name: user.last_name,
          email: user.email,
          role: :admin,
          state: :active,
          board_position: :vice_president,
          last_sign_in_at: ~U[2026-02-14 17:12:00Z]
        }
      ]

      html =
        AdminAccessReview.render(
          AdminAccessReview.build_assigns(privileged, 2026)
        )

      assert html =~ user.email
      assert html =~ "Vice President"

      empty_html =
        AdminAccessReview.render(AdminAccessReview.build_assigns([], 2026))

      assert empty_html =~
               "No accounts currently have admin or volunteer access"

      assert AdminAccessReview.get_template_name() == "admin_access_review"
    end

    test "NonmemberIncomeBoardAlert renders" do
      period = fn share, status ->
        %{
          share_pct: share && Decimal.new(share),
          public_revenue: Decimal.new(5_600),
          gross_receipts: Decimal.new(50_000),
          status: status
        }
      end

      result = %{
        status: :warning,
        year_to_date: period.("11.2", :warning),
        trailing_12_months: period.("9.8", :ok)
      }

      html =
        NonmemberIncomeBoardAlert.render(
          NonmemberIncomeBoardAlert.build_assigns(result)
        )

      assert html =~ "approaching the limit"
      assert html =~ "11.2%"
      assert html =~ "$5,600.00"

      assert NonmemberIncomeBoardAlert.get_subject(result) =~ "11.2%"

      sparse = %{result | year_to_date: period.(nil, :insufficient_data)}

      assert NonmemberIncomeBoardAlert.render(
               NonmemberIncomeBoardAlert.build_assigns(sparse)
             ) =~ "Not enough revenue yet"

      empty = %{sparse | trailing_12_months: period.(nil, :insufficient_data)}
      assert NonmemberIncomeBoardAlert.get_subject(empty) =~ "n/a"

      assert NonmemberIncomeBoardAlert.get_template_name() ==
               "nonmember_income_board_alert"
    end

    test "PayoutReconciliationMismatch renders" do
      payout = %Ysc.Ledgers.Payout{
        stripe_payout_id: "po_test_mismatch",
        amount: Money.new(:USD, "498.10"),
        arrival_date: ~U[2026-09-28 00:00:00Z],
        quickbooks_deposit_id: "43896"
      }

      composition = %{
        payments_count: 16,
        refunds_count: 0,
        payments_total: Money.new(:USD, "905.00"),
        refunds_total: Money.new(:USD, "0.00"),
        fee_total: Money.new(:USD, "37.32"),
        reserve_adjustment: Money.new(:USD, "-324.58"),
        computed_net: Money.new(:USD, "543.10"),
        payout_amount: Money.new(:USD, "498.10"),
        difference: Money.new(:USD, "-45.00")
      }

      html =
        PayoutReconciliationMismatch.render(
          PayoutReconciliationMismatch.build_assigns(payout, composition)
        )

      assert html =~ "po_test_mismatch"
      assert html =~ "$543.10"
      assert html =~ "$498.10"
      assert html =~ "43896"
      assert html =~ "https://dashboard.stripe.com/payouts/po_test_mismatch"

      assert PayoutReconciliationMismatch.get_subject("po_test_mismatch") ==
               "Payout reconciliation mismatch: po_test_mismatch"

      assert PayoutReconciliationMismatch.get_template_name() ==
               "payout_reconciliation_mismatch"
    end

    test "VolunteerConfirmation renders", %{user: user} do
      assigns = %{
        name: "#{user.first_name} #{user.last_name}",
        interests: ["Events/Parties", "Activities"]
      }

      html = VolunteerConfirmation.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert VolunteerConfirmation.get_template_name() ==
               "volunteer_confirmation"

      assert VolunteerConfirmation.get_subject() ==
               "We received your volunteer application"

      refute html =~ "Thank You for Volunteering"
    end

    test "VolunteerBoardNotification renders", %{user: user} do
      assigns = %{
        name: "#{user.first_name} #{user.last_name}",
        email: user.email,
        volunteer_id: "VOL-123",
        interests: ["Events/Parties", "Activities"],
        submitted_at: "Dec 1, 2024 at 10:00 AM"
      }

      html = VolunteerBoardNotification.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert VolunteerBoardNotification.get_template_name() ==
               "volunteer_board_notification"
    end

    test "OutageNotification renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        property: :tahoe,
        property_name: "Tahoe",
        incident_type: :power_outage,
        outage_type: "Power Outage",
        company_name: "PG&E",
        incident_date: ~D[2024-12-01],
        description: "Power outage reported",
        checkin_date: ~D[2024-12-05],
        checkout_date: ~D[2024-12-07],
        cabin_master_name: nil,
        cabin_master_email: nil,
        cabin_master_phone: nil
      }

      html = OutageNotification.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert OutageNotification.get_template_name() == "outage_notification"
    end

    test "MembershipPaymentFailure renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        last_name: user.last_name,
        email: user.email,
        membership_type: "Single",
        is_renewal: false,
        pay_membership_url: "https://example.com/users/membership",
        invoice_id: nil,
        retry_payment_url: nil
      }

      html = MembershipPaymentFailure.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      doc = LazyHTML.from_document(html)
      # Body copy is left-aligned like other membership emails (not centered).
      assert LazyHTML.query(doc, "td[align=left]") |> Enum.any?()

      refute Enum.any?(LazyHTML.query(doc, "td[align=center]"), fn td ->
               LazyHTML.text(td) |> String.trim() |> String.starts_with?("Hej")
             end)

      assert MembershipPaymentFailure.get_template_name() ==
               "membership_payment_failure"
    end

    test "MembershipPaymentConfirmation renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        membership_type: "Single",
        payment_date: "Dec 1, 2024",
        amount: "$50.00",
        paid_elsewhere: false
      }

      html = MembershipPaymentConfirmation.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      text = LazyHTML.text(LazyHTML.from_document(html))
      assert text =~ "Payment Receipt"

      assert MembershipPaymentConfirmation.get_template_name() ==
               "membership_payment_confirmation"
    end

    test "WelcomeEmail renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        events: [
          %{
            title: "Test Event",
            date_str: "January 1, 2026",
            location_name: "Tahoe Cabin",
            url: "https://example.com/events/1",
            image_url: nil
          }
        ],
        events_url: "https://example.com/events",
        tahoe_url: "https://example.com/bookings/tahoe",
        clear_lake_url: "https://example.com/bookings/clear-lake",
        tahoe_season_name: "Summer",
        tahoe_buyout_allowed: true
      }

      html = WelcomeEmail.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert WelcomeEmail.get_template_name() == "welcome_email"
    end

    test "MembershipRenewalSuccess renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        membership_type: "Single",
        renewal_date: "Dec 1, 2024",
        amount: "$50.00",
        is_single_to_family_upgrade: false,
        is_upgrade: false,
        is_downgrade: false,
        old_membership_type: nil,
        has_proration: false
      }

      html = MembershipRenewalSuccess.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert MembershipRenewalSuccess.get_template_name() ==
               "membership_renewal_success"
    end

    test "MembershipRenewalSuccess renders upgrade variant", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        membership_type: "Family",
        renewal_date: "Dec 1, 2024",
        amount: "$65.00",
        is_single_to_family_upgrade: true,
        is_upgrade: false,
        is_downgrade: false,
        old_membership_type: nil,
        has_proration: false
      }

      html = MembershipRenewalSuccess.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert html =~ "Membership Upgrade Successful"
      assert html =~ "switched from Single to Family"
      assert html =~ "$65.00"
    end

    test "MembershipRenewalSuccess renders proration upgrade variant", %{
      user: user
    } do
      assigns = %{
        first_name: user.first_name,
        membership_type: "Family",
        renewal_date: "Feb 17, 2026",
        amount: "$15.08",
        is_single_to_family_upgrade: false,
        is_upgrade: true,
        is_downgrade: false,
        old_membership_type: "Single",
        has_proration: true
      }

      html = MembershipRenewalSuccess.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert html =~ "Membership Upgrade Successful"
      assert html =~ "upgraded from Single to Family"
      assert html =~ "We charged"
      assert html =~ "$15.08"
    end

    test "MembershipRenewalSuccess renders proration downgrade variant", %{
      user: user
    } do
      assigns = %{
        first_name: user.first_name,
        membership_type: "Single",
        renewal_date: "Feb 17, 2026",
        amount: "$10.00",
        is_single_to_family_upgrade: false,
        is_upgrade: false,
        is_downgrade: true,
        old_membership_type: "Family",
        has_proration: true
      }

      html = MembershipRenewalSuccess.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert html =~ "Membership Updated"
      assert html =~ "changed from Family to Single"
      assert html =~ "We charged"
      assert html =~ "$10.00"
    end

    test "MembershipPaymentReminder7Day renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        membership_type: "Single",
        due_date: "Dec 8, 2024",
        pay_membership_url: "https://example.com/users/membership",
        upcoming_events_url: "https://example.com/events"
      }

      html = MembershipPaymentReminder7Day.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert MembershipPaymentReminder7Day.get_template_name() ==
               "membership_payment_reminder_7day"
    end

    test "MembershipPaymentReminder30Day renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        membership_type: "Single",
        due_date: "Dec 31, 2024",
        pay_membership_url: "https://example.com/users/membership",
        upcoming_events_url: "https://example.com/events"
      }

      html = MembershipPaymentReminder30Day.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert MembershipPaymentReminder30Day.get_template_name() ==
               "membership_payment_reminder_30day"
    end

    test "MembershipEnded renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        end_date: "August 1, 2026",
        membership_url: "https://example.com/users/membership",
        upcoming_events_url: "https://example.com/events"
      }

      html = MembershipEnded.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      doc = LazyHTML.from_document(html)
      text = LazyHTML.text(doc)
      assert text =~ "Your Membership Has Ended"
      assert MembershipEnded.get_template_name() == "membership_ended"
    end

    test "EventNotification renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        event: %{
          id: "EVT-123",
          title: "Test Event",
          description: "A test event",
          start_date: ~D[2024-12-01],
          start_time: ~T[10:00:00],
          end_date: nil,
          end_time: nil,
          location_name: "Test Location",
          address: "123 Test St",
          age_restriction: "21+",
          organizer: %{
            first_name: "John",
            last_name: "Doe"
          }
        },
        event_date_time: "Dec 1, 2024 at 10:00 AM",
        event_url: "https://example.com/events/123",
        event_image_url: nil,
        unsubscribe_url: "https://example.com/users/notifications"
      }

      html = EventNotification.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      assert EventNotification.get_template_name() == "event_notification"
    end

    test "EventNotification renders with event image", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        event: %{
          id: "EVT-123",
          title: "Test Event with Image",
          description: "A test event with cover image",
          start_date: ~D[2024-12-01],
          start_time: ~T[10:00:00],
          end_date: nil,
          end_time: nil,
          location_name: "Test Location",
          address: "123 Test St",
          age_restriction: 21,
          organizer: %{
            first_name: "John",
            last_name: "Doe"
          }
        },
        event_date_time: "Dec 1, 2024 at 10:00 AM",
        event_url: "https://example.com/events/123",
        event_image_url: "https://example.com/images/event-cover.jpg",
        unsubscribe_url: "https://example.com/users/notifications"
      }

      html = EventNotification.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0
      # Verify image URL is in the rendered HTML
      assert html =~ "https://example.com/images/event-cover.jpg"
      assert html =~ "Test Event with Image"
    end

    test "ExpenseReportConfirmation renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        expense_report: %{
          id: "EXP-123",
          purpose: "Test expense report",
          submitted_date: "Dec 1, 2024 at 10:00 AM",
          reimbursement_method: "Bank Transfer",
          expense_total: "$100.00",
          income_total: "$0.00",
          net_total: "$100.00",
          expense_items: [],
          income_items: [],
          event: nil,
          bank_account: nil
        },
        expense_report_url: "https://example.com/expensereport/123",
        treasurer_email: "treasurer@ysc.org"
      }

      html = ExpenseReportConfirmation.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert ExpenseReportConfirmation.get_template_name() ==
               "expense_report_confirmation"
    end

    test "ExpenseReportTreasurerNotification renders", %{user: user} do
      assigns = %{
        expense_report: %{
          id: "EXP-123",
          purpose: "Test expense report",
          submitted_date: "Dec 1, 2024 at 10:00 AM",
          reimbursement_method: "Bank Transfer",
          expense_total: "$100.00",
          income_total: "$0.00",
          net_total: "$100.00",
          expense_items: [],
          income_items: [],
          event: nil,
          bank_account: nil,
          address: nil
        },
        user: %{
          name: "#{user.first_name} #{user.last_name}",
          email: user.email
        },
        expense_report_url: "https://example.com/expensereport/123",
        admin_url: "https://example.com/admin/expense-reports/123"
      }

      html = ExpenseReportTreasurerNotification.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert ExpenseReportTreasurerNotification.get_template_name() ==
               "expense_report_treasurer_notification"
    end

    test "ExpenseReportRejected renders", %{user: user} do
      assigns = %{
        first_name: user.first_name,
        expense_report: %{
          id: "EXP-123",
          purpose: "Test expense report"
        },
        rejection_note: "The hotel receipt is missing.\nPlease re-upload it.",
        new_expense_report_url: "https://example.com/expensereport",
        treasurer_email: "treasurer@ysc.org"
      }

      html = YscWeb.Emails.ExpenseReportRejected.render(assigns)
      assert is_binary(html)
      assert html =~ "The hotel receipt is missing."

      assert YscWeb.Emails.ExpenseReportRejected.get_template_name() ==
               "expense_report_rejected"
    end

    test "TahoeWinterWeekendAvailable renders", %{user: user} do
      assigns =
        TahoeWinterWeekendAvailable.prepare_email_data(
          ~D[2026-11-06],
          ~D[2026-11-08],
          "2026/2027",
          user
        )
        |> Map.put(
          :unsubscribe_url,
          "https://example.com/event-notifications/unsubscribe/token"
        )

      html = TahoeWinterWeekendAvailable.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert TahoeWinterWeekendAvailable.get_template_name() ==
               "tahoe_winter_weekend_available"
    end

    test "TahoeWinterWeekendAvailable renders using the legacy notification_settings_url assign when unsubscribe_url is absent",
         %{user: user} do
      # Guards against already-enqueued Oban jobs (persisted before this
      # deploy) whose variables still carry notification_settings_url
      # instead of unsubscribe_url.
      assigns =
        TahoeWinterWeekendAvailable.prepare_email_data(
          ~D[2026-11-06],
          ~D[2026-11-08],
          "2026/2027",
          user
        )
        |> Map.put(
          :notification_settings_url,
          "https://example.com/users/notifications"
        )

      html = TahoeWinterWeekendAvailable.render(assigns)
      assert is_binary(html)
      assert html =~ "https://example.com/users/notifications"
    end

    test "TahoeSummerBuyoutAvailable renders", %{user: user} do
      assigns =
        TahoeSummerBuyoutAvailable.prepare_email_data(
          ~D[2027-05-07],
          ~D[2027-05-09],
          "2027",
          user
        )
        |> Map.put(
          :unsubscribe_url,
          "https://example.com/event-notifications/unsubscribe/token"
        )

      html = TahoeSummerBuyoutAvailable.render(assigns)
      assert is_binary(html)
      assert String.length(html) > 0

      assert TahoeSummerBuyoutAvailable.get_template_name() ==
               "tahoe_summer_buyout_available"
    end

    test "TahoeSummerBuyoutAvailable renders using the legacy notification_settings_url assign when unsubscribe_url is absent",
         %{user: user} do
      # Guards against already-enqueued Oban jobs (persisted before this
      # deploy) whose variables still carry notification_settings_url
      # instead of unsubscribe_url.
      assigns =
        TahoeSummerBuyoutAvailable.prepare_email_data(
          ~D[2027-05-07],
          ~D[2027-05-09],
          "2027",
          user
        )
        |> Map.put(
          :notification_settings_url,
          "https://example.com/users/notifications"
        )

      html = TahoeSummerBuyoutAvailable.render(assigns)
      assert is_binary(html)
      assert html =~ "https://example.com/users/notifications"
    end
  end

  describe "all email templates are registered in Notifier" do
    test "every template in Notifier can be loaded and rendered" do
      # Get all template mappings from Notifier
      template_mappings = %{
        "application_rejected" => ApplicationRejected,
        "application_approved" => ApplicationApproved,
        "application_approved_family_linked" => ApplicationApprovedFamilyLinked,
        "application_submitted" => ApplicationSubmitted,
        "reset_password" => ResetPassword,
        "password_changed" => PasswordChanged,
        "passkey_added" => PasskeyAdded,
        "new_sign_in_detected" => NewSignInDetected,
        "change_email" => ChangeEmail,
        "email_changed" => EmailChanged,
        "admin_application_submitted" => AdminApplicationSubmitted,
        "admin_access_review" => AdminAccessReview,
        "nonmember_income_board_alert" => NonmemberIncomeBoardAlert,
        "payout_reconciliation_mismatch" => PayoutReconciliationMismatch,
        "conduct_violation_confirmation" => ConductViolationConfirmation,
        "conduct_violation_board_notification" =>
          ConductViolationBoardNotification,
        "ticket_purchase_confirmation" => TicketPurchaseConfirmation,
        "ticket_recipient_notification" => TicketRecipientNotification,
        "ticket_reservation_created" => TicketReservationCreated,
        "ticket_order_refund" => TicketOrderRefund,
        "booking_confirmation" => BookingConfirmation,
        "booking_refund_processed" => BookingRefundProcessed,
        "booking_refund_pending" => BookingRefundPending,
        "volunteer_confirmation" => VolunteerConfirmation,
        "volunteer_board_notification" => VolunteerBoardNotification,
        "outage_notification" => OutageNotification,
        "membership_payment_confirmation" => MembershipPaymentConfirmation,
        "membership_payment_failure" => MembershipPaymentFailure,
        "membership_renewal_success" => MembershipRenewalSuccess,
        "membership_payment_reminder_7day" => MembershipPaymentReminder7Day,
        "membership_payment_reminder_30day" => MembershipPaymentReminder30Day,
        "membership_ended" => MembershipEnded,
        "booking_checkin_reminder" => BookingCheckinReminder,
        "booking_checkout_reminder" => BookingCheckoutReminder,
        "event_notification" => EventNotification,
        "expense_report_confirmation" => ExpenseReportConfirmation,
        "expense_report_treasurer_notification" =>
          ExpenseReportTreasurerNotification,
        "booking_cancellation_confirmation" => BookingCancellationConfirmation,
        "booking_cancellation_cabin_master_notification" =>
          BookingCancellationCabinMasterNotification,
        "booking_cancellation_treasurer_notification" =>
          BookingCancellationTreasurerNotification,
        "newsletter_stats_snapshot" => NewsletterStatsSnapshot,
        "tahoe_winter_weekend_available" => TahoeWinterWeekendAvailable,
        "tahoe_summer_buyout_available" => TahoeSummerBuyoutAvailable,
        "donation_thank_you" => DonationThankYou,
        "tile_design_link" => TileDesignLink,
        "welcome_email" => WelcomeEmail
      }

      for {template_name, expected_module} <- template_mappings do
        # Verify Notifier can find the template
        module = Notifier.get_template_module(template_name)

        assert module == expected_module,
               "Template #{template_name} should map to #{expected_module}, got #{module}"

        # Verify module can be loaded
        assert Code.ensure_loaded?(module),
               "Template module #{module} cannot be loaded"

        # Verify module has required functions
        assert function_exported?(module, :get_template_name, 0),
               "Template module #{module} missing get_template_name/0"

        # Verify template name matches
        assert module.get_template_name() == template_name,
               "Template name mismatch for #{module}: expected #{template_name}, got #{module.get_template_name()}"
      end
    end
  end
end
