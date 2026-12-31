defmodule YscWeb.BookingUserMessagesTest do
  use ExUnit.Case, async: true

  alias YscWeb.BookingUserMessages

  test "reservation not found message" do
    assert BookingUserMessages.reservation_not_found() =~
             "couldn't find this booking"

    refute BookingUserMessages.reservation_not_found() =~ "reservation"

    assert BookingUserMessages.reservation_not_found() =~ "info@ysc.org"

    assert BookingUserMessages.reservation_not_found() =~
             "already been confirmed"

    refute BookingUserMessages.reservation_not_found() =~ "completed"
  end

  test "checkout not found message" do
    assert BookingUserMessages.checkout_not_found() =~
             "couldn't find this booking"

    assert BookingUserMessages.checkout_not_found() =~
             "start a new booking from the cabin page"

    refute BookingUserMessages.checkout_not_found() =~ "reservation"
    assert BookingUserMessages.checkout_not_found() =~ "finishing payment"
    assert BookingUserMessages.checkout_not_found() =~ "already been confirmed"
    refute BookingUserMessages.checkout_not_found() =~ "checking out"
    refute BookingUserMessages.checkout_not_found() =~ "completed"
  end

  test "modification messages" do
    assert BookingUserMessages.modification_acknowledgment_required() =~
             "check the box at the bottom"

    assert BookingUserMessages.modification_forfeiture_title() ==
             "No refunds after you change this booking"

    refute BookingUserMessages.modification_forfeiture_title() =~
             "changed dates"

    assert BookingUserMessages.modification_forfeiture_body() =~
             "cannot get a refund later"

    assert BookingUserMessages.modification_forfeiture_acknowledgment() =~
             "non-refundable"

    assert BookingUserMessages.modification_children_under_five_note() ==
             "Children under 5 stay for free. Don't include them in this number."

    refute BookingUserMessages.modification_children_under_five_note() =~
             "ages 5"

    assert BookingUserMessages.modification_amount_due_label(true) ==
             "Amount due now"

    assert BookingUserMessages.modification_amount_due_label(false) ==
             "Nothing extra to pay"

    refute BookingUserMessages.modification_amount_due_label(false) =~
             "Amount due"
  end

  test "plain-language booking flow copy" do
    assert BookingUserMessages.modification_forfeiture_after_change() =~
             "cannot get a refund if you cancel later"

    refute BookingUserMessages.modification_forfeiture_after_change() =~
             "no longer apply"

    assert BookingUserMessages.clear_lake_no_booking_options() =~
             "Neither booking option is available for these dates"

    refute BookingUserMessages.clear_lake_no_booking_options() =~
             "select dates to see available"

    assert BookingUserMessages.clear_lake_entire_cabin_occupied() =~
             "shared cabin stays on these dates"

    refute BookingUserMessages.clear_lake_entire_cabin_occupied() =~
             "booked spots"

    assert BookingUserMessages.leave_unpaid_checkout_button() ==
             "Leave without booking"

    refute BookingUserMessages.leave_unpaid_checkout_button() == "Cancel"

    assert BookingUserMessages.leave_unpaid_checkout_busy() == "Leaving..."

    assert BookingUserMessages.leave_unpaid_checkout_confirm() =~
             "Leave without booking?"

    assert BookingUserMessages.leave_unpaid_checkout_confirm() =~
             "not booked yet"

    refute BookingUserMessages.leave_unpaid_checkout_confirm() =~
             "finish payment"

    refute BookingUserMessages.leave_unpaid_checkout_confirm() =~
             "release these dates"

    refute BookingUserMessages.leave_unpaid_checkout_confirm() =~
             "Cancel this unfinished booking"

    assert BookingUserMessages.leave_unpaid_checkout_toast() =~
             "left without booking"

    assert BookingUserMessages.leave_unpaid_checkout_toast() =~
             "dates are open again"

    refute BookingUserMessages.leave_unpaid_checkout_toast() =~
             "availability has been released"

    refute BookingUserMessages.leave_unpaid_checkout_toast() =~
             "We cancelled this unfinished booking"
  end

  test "clear lake blackout message" do
    assert BookingUserMessages.clear_lake_blackout_date("2026-06-01") =~
             "isn't open for bookings on 2026-06-01"
  end

  test "unavailable blackout dates message" do
    assert BookingUserMessages.unavailable_blackout_dates() =~
             "aren't available for booking"

    refute BookingUserMessages.unavailable_blackout_dates() =~ "blackout"
  end

  test "Tahoe review-before-checkout copy does not say the stay is confirmed" do
    assert BookingUserMessages.tahoe_review_booking_button() == "Review booking"

    assert BookingUserMessages.tahoe_review_modal_title() ==
             "Review your booking"

    intro = BookingUserMessages.tahoe_review_modal_intro()
    assert intro =~ "not booked yet"
    assert intro =~ "add guest names and pay"
    refute intro =~ "confirming"
    refute intro =~ "Confirm"

    assert BookingUserMessages.tahoe_review_modal_continue_button() ==
             "Continue to guest names"

    refute BookingUserMessages.tahoe_review_modal_continue_button() =~
             "payment"

    assert BookingUserMessages.tahoe_review_modal_back_button() == "Go back"
    refute BookingUserMessages.tahoe_review_modal_back_button() == "Cancel"

    toast = BookingUserMessages.tahoe_hold_created_toast()
    assert toast =~ "held for a short time"
    assert toast =~ "Add guest names and pay"
    assert toast =~ "confirm your booking"
    refute toast =~ "Booking created"
  end

  test "receipt cabin rules reminder is property-specific packing, not Tahoe-only sheets" do
    tahoe = BookingUserMessages.cabin_rules_receipt_reminder(:tahoe)
    clear_lake = BookingUserMessages.cabin_rules_receipt_reminder(:clear_lake)

    assert tahoe =~ "sheets, pillowcases, towels, and sleeping bags"
    assert tahoe =~ "The cabin does not supply linens"
    refute tahoe =~ "None are provided"
    refute tahoe =~ "comforters"
    refute tahoe =~ "tent"

    assert clear_lake =~ "linens or camping gear"
    assert clear_lake =~ "tent if you're camping on the lawn in summer"
    refute clear_lake =~ "bed sheets and comforters"
    refute clear_lake =~ "None are provided"

    assert tahoe =~ "Leave the kitchen clean before you go"
    assert clear_lake =~ "Leave the kitchen clean before you go"
  end

  test "checkout hold timer says pay now only on the paid payment step" do
    assert BookingUserMessages.checkout_hold_timer_intro() ==
             "These dates are held for"

    guest_paid =
      BookingUserMessages.checkout_hold_timer_next_step(:guest_info, false)

    assert guest_paid =~ "Finish adding guest names, then continue to payment"
    refute guest_paid =~ "Pay now"

    guest_free =
      BookingUserMessages.checkout_hold_timer_next_step(:guest_info, true)

    assert guest_free =~ "Finish adding guest names, then confirm your booking"
    refute guest_free =~ "Pay now"

    payment_free =
      BookingUserMessages.checkout_hold_timer_next_step(:payment, true)

    assert payment_free =~ "Confirm your booking before the timer runs out"
    refute payment_free =~ "Pay now"

    payment_paid =
      BookingUserMessages.checkout_hold_timer_next_step(:payment, false)

    assert payment_paid =~ "Pay now to complete your booking"
  end

  test "Tahoe room minimum charge copy is about price, not a guest requirement" do
    assert BookingUserMessages.room_min_charge_badge(2) ==
             "Priced for 2+ guests"

    assert BookingUserMessages.room_minimum_price_caption(2) ==
             "(charged for 2 guests)"

    assert BookingUserMessages.room_minimum_price_caption(1) ==
             "(charged for 1 guest)"

    title = BookingUserMessages.room_below_min_charge_title("Room 4", 2)
    assert title =~ "Room 4 is billed for at least 2 guests"
    refute title =~ "requires minimum"

    body = BookingUserMessages.room_below_min_charge_body(2, "$80.00")
    assert body =~ "You can still book with fewer people"
    assert body =~ "charged for 2 guests"
    assert body =~ "$80.00/night"
    refute body =~ "requires"

    applied = BookingUserMessages.room_minimum_pricing_applied(2)
    assert applied =~ "You're being charged for 2 guests"
    assert applied =~ "2-guest minimum price"
    refute applied =~ "occupancy"

    assert BookingUserMessages.room_base_price_people_label(2, 1) ==
             "charged for 2 guests"

    assert BookingUserMessages.room_base_price_people_label(2, 2) == "2 adults"
    assert BookingUserMessages.room_base_price_people_label(1, 1) == "1 adult"
    refute BookingUserMessages.room_base_price_people_label(2, 1) =~ "adult"
  end

  test "checkout step copy" do
    assert BookingUserMessages.checkout_guest_info_step_enter_guests() =~
             "everyone else staying with you"

    assert BookingUserMessages.checkout_guest_info_step_enter_guests() =~
             "already included in the booking"

    assert BookingUserMessages.checkout_guest_info_step_continue_payment() =~
             "held temporarily"

    assert BookingUserMessages.checkout_guest_info_step_continue_complimentary() =~
             "held temporarily"

    refute BookingUserMessages.checkout_guest_info_step_continue_payment() =~
             "reservation timer"

    refute BookingUserMessages.checkout_guest_info_step_continue_payment() =~
             "hold on these dates"

    assert BookingUserMessages.checkout_payment_step_pay() =~ "payment details"

    assert BookingUserMessages.checkout_payment_step_confirm_complimentary() =~
             "Confirm booking"

    refute BookingUserMessages.checkout_payment_step_confirm_complimentary() =~
             "reservation"

    assert BookingUserMessages.checkout_confirmation_email_step() =~
             "confirmation email"

    assert BookingUserMessages.checkout_cabin_access_step() =~
             "cabin access details"

    assert BookingUserMessages.checkout_cabin_access_step() =~
             BookingUserMessages.door_code_email_timing_phrase()

    assert BookingUserMessages.checkout_cabin_access_step() =~
             BookingUserMessages.door_code_page_timing_phrase()

    refute BookingUserMessages.checkout_cabin_access_step() =~ "24 hours"

    assert BookingUserMessages.confirmation_email_door_code_notice() =~
             "About 3 days before check-in"

    assert BookingUserMessages.confirmation_email_door_code_notice() =~
             BookingUserMessages.door_code_page_timing_phrase()

    assert BookingUserMessages.confirmation_email_door_code_notice() =~
             "View Booking Details"

    assert BookingUserMessages.confirmation_email_door_code_next_step() =~
             BookingUserMessages.door_code_email_timing_phrase()

    assert BookingUserMessages.confirmation_email_door_code_next_step() =~
             BookingUserMessages.door_code_page_timing_phrase()

    refute BookingUserMessages.confirmation_email_door_code_notice() =~
             "24 hours"

    refute BookingUserMessages.confirmation_email_door_code_next_step() =~
             "24 hours"

    assert BookingUserMessages.cabin_access_receipt_body() =~
             BookingUserMessages.door_code_email_timing_phrase()

    assert BookingUserMessages.cabin_access_receipt_body() =~
             "48 hours before check-in"

    assert BookingUserMessages.cabin_access_receipt_body() =~
             "top of this page"

    refute BookingUserMessages.cabin_access_receipt_body() =~ "24 hours"
    refute BookingUserMessages.cabin_access_receipt_body() =~ "within 48 hours"

    assert BookingUserMessages.cabin_access_receipt_body_when_visible() =~
             "at the top of this page"

    refute BookingUserMessages.cabin_access_receipt_body_when_visible() =~
             "within 48 hours"

    assert BookingUserMessages.cabin_access_info_link_label() ==
             "How cabin access works"

    refute BookingUserMessages.cabin_access_info_link_label() =~
             "Door Code Info"

    assert BookingUserMessages.cabin_access_info_tab_body() =~
             BookingUserMessages.door_code_email_timing_phrase()

    assert BookingUserMessages.cabin_access_info_tab_body() =~
             BookingUserMessages.door_code_page_timing_phrase()

    assert BookingUserMessages.cabin_access_info_tab_body() =~
             "booking confirmation page"

    refute BookingUserMessages.cabin_access_info_tab_body() =~ "within 48 hours"
    refute BookingUserMessages.cabin_access_info_tab_body() =~ "24 hours"

    assert BookingUserMessages.door_code_present?("1234")
    refute BookingUserMessages.door_code_present?(nil)
    refute BookingUserMessages.door_code_present?("")
    refute BookingUserMessages.door_code_present?("Not Available")
    refute BookingUserMessages.door_code_present?("  Not Available  ")

    assert BookingUserMessages.door_code_not_ready_title() ==
             "Door code not ready yet"

    assert BookingUserMessages.door_code_not_ready_email_body() =~
             "isn't ready yet"

    assert BookingUserMessages.door_code_not_ready_email_body() =~
             "View Booking Details"

    assert BookingUserMessages.door_code_not_ready_email_body() =~
             "Cabin Master"

    assert BookingUserMessages.door_code_not_ready_email_body() =~
             BookingUserMessages.door_code_page_timing_phrase()

    assert BookingUserMessages.door_code_not_ready_email_body() =~
             "only if it's still missing then"

    refute BookingUserMessages.door_code_not_ready_email_body() =~
             "Not Available"

    assert BookingUserMessages.door_code_not_ready_sms_phrase() =~
             "isn't ready yet"

    assert BookingUserMessages.door_code_not_ready_sms_phrase() =~
             "Cabin Master"

    assert BookingUserMessages.door_code_not_ready_sms_phrase() =~
             BookingUserMessages.door_code_page_timing_phrase()

    assert BookingUserMessages.door_code_not_ready_sms_phrase() =~
             "if it's still missing then"

    refute BookingUserMessages.door_code_not_ready_sms_phrase() =~
             "Not Available"

    assert BookingUserMessages.checkout_manage_booking_step() =~
             "My Bookings & Payments"
  end

  test "cabin availability error copy" do
    assert BookingUserMessages.insufficient_capacity_error() =~
             "open spots at the cabin"

    refute BookingUserMessages.insufficient_capacity_error() =~ "capacity"
    refute BookingUserMessages.insufficient_capacity_error() =~ "reserve"

    assert BookingUserMessages.insufficient_capacity_error(
             include_guest_count: true
           ) =~
             "group size"

    assert BookingUserMessages.property_unavailable_error() =~ "isn't available"
    refute BookingUserMessages.property_unavailable_error() =~ "property"
    refute BookingUserMessages.property_unavailable_error() =~ "reserve"

    assert BookingUserMessages.property_unavailable_error() =~
             "book the entire cabin"

    assert BookingUserMessages.insufficient_capacity_summary() =~
             "Not enough space"

    assert BookingUserMessages.property_unavailable_summary() =~
             "Cabin unavailable"

    assert BookingUserMessages.room_inactive() =~ "isn't available to book"
    refute BookingUserMessages.room_inactive() =~ "not active"

    assert BookingUserMessages.room_already_booked_for_dates() =~
             "Already booked"

    assert BookingUserMessages.room_not_found() =~ "couldn't find this room"

    assert BookingUserMessages.rooms_no_longer_available() =~
             "aren't available anymore"

    assert BookingUserMessages.already_have_room_second_booking() =~
             "already have a room booked"

    refute BookingUserMessages.room_too_small_for_group(1, 3) =~ "capacity"

    assert BookingUserMessages.room_too_small_for_group(1, 3) =~
             "sleeps 1 person"

    refute BookingUserMessages.room_too_small_for_group(2, 4) =~ "capacity"
    assert BookingUserMessages.room_too_small_for_group(2, 4) =~ "sleeps 2"

    refute BookingUserMessages.adding_room_still_too_small(2, 6, 2) =~
             "capacity"

    assert BookingUserMessages.adding_room_still_too_small(2, 6, 2) =~
             "enough beds"

    refute BookingUserMessages.guests_exceed_selected_rooms(5, 3) =~ "capacity"

    assert BookingUserMessages.guests_exceed_selected_rooms(5, 3) =~
             "only sleep 3"

    assert BookingUserMessages.cannot_book_second_room_solo() =~
             "more than one person"

    refute BookingUserMessages.single_membership_one_room() =~ "deselect"

    assert BookingUserMessages.room_limit_reached(1) ==
             BookingUserMessages.single_membership_one_room()

    assert BookingUserMessages.room_limit_reached(2) =~ "maximum of 2 rooms"

    assert BookingUserMessages.membership_required_link_text() ==
             "Choose a membership"

    assert BookingUserMessages.membership_cta_label(false) ==
             "Choose a membership"

    assert BookingUserMessages.membership_cta_label(true) ==
             "Renew membership"

    assert BookingUserMessages.unpaid_membership_banner_title(false) ==
             "Membership Required"

    assert BookingUserMessages.unpaid_membership_banner_title(true) ==
             "Membership Expired"

    assert BookingUserMessages.membership_required_message_html(
             "/users/membership"
           ) =~
             "Choose a membership"

    assert BookingUserMessages.membership_required_message_html(
             "/users/membership",
             true
           ) =~
             "Renew membership"

    refute BookingUserMessages.membership_required_message_html(
             "/users/membership",
             true
           ) =~
             "complete payment"

    assert BookingUserMessages.membership_required_plain_message() =~
             "active YSC membership"

    assert BookingUserMessages.membership_required_plain_message() =~
             "choose Single or Family and pay"

    refute BookingUserMessages.membership_required_plain_message() =~ "plan"
    refute BookingUserMessages.membership_required_plain_message() =~ "<a"

    assert BookingUserMessages.membership_required_plain_message(true) =~
             "open Membership to renew"

    refute BookingUserMessages.membership_required_plain_message(true) =~
             "pick a plan"

    refute BookingUserMessages.membership_required_plain_message(true) =~
             "choose Single or Family"

    assert BookingUserMessages.application_pending_approval_message() =~
             "still being reviewed"

    assert BookingUserMessages.application_pending_approval_message() =~
             "after your application is approved"
  end

  test "checkout hold expired messages" do
    assert BookingUserMessages.checkout_hold_expired() =~ "no longer reserved"
    assert BookingUserMessages.checkout_hold_expired() =~ "start a new booking"
    refute BookingUserMessages.checkout_hold_expired() =~ "hold on these dates"
    refute BookingUserMessages.checkout_hold_expired() =~ "released"
    assert BookingUserMessages.checkout_hold_expired_toast() =~ "cabin page"

    refute BookingUserMessages.checkout_hold_expired_toast() =~
             "hold on these dates"

    assert BookingUserMessages.checkout_redirect_payment_canceled() =~
             "dates are still held"

    assert BookingUserMessages.checkout_redirect_payment_canceled() =~
             "try again from this page"

    refute BookingUserMessages.checkout_redirect_payment_canceled() =~
             "when you're ready"

    assert BookingUserMessages.checkout_redirect_payment_failed() =~
             "dates are still held"

    assert BookingUserMessages.checkout_redirect_payment_failed() =~
             "info@ysc.org"
  end

  test "checkout error messages include contact email" do
    assert BookingUserMessages.checkout_pricing_load_failed() =~ "info@ysc.org"
    assert BookingUserMessages.checkout_payment_setup_failed() =~ "info@ysc.org"
    assert BookingUserMessages.checkout_cancel_failed() =~ "info@ysc.org"

    assert BookingUserMessages.checkout_cancel_failed() =~
             "couldn't leave checkout"

    assert BookingUserMessages.checkout_cancel_failed() =~
             "dates are still held"

    assert BookingUserMessages.checkout_cancel_failed() =~
             "Leave without booking"

    refute BookingUserMessages.checkout_cancel_failed() =~
             "couldn't go back from this page"

    refute BookingUserMessages.checkout_cancel_failed() =~
             "cancel this booking from here"

    assert BookingUserMessages.checkout_cancel_payment_in_progress() =~
             "still processing"

    assert BookingUserMessages.checkout_cancel_payment_in_progress() =~
             "can't leave checkout yet"

    refute BookingUserMessages.checkout_cancel_payment_in_progress() =~
             "can't go back yet"

    refute BookingUserMessages.checkout_cancel_payment_in_progress() =~
             "can't cancel this booking yet"

    assert BookingUserMessages.checkout_booking_confirmation_failed() =~
             "info@ysc.org"

    assert BookingUserMessages.checkout_payment_confirmation_failed() =~
             "not charged twice"

    assert BookingUserMessages.checkout_payment_confirmation_failed() =~
             "If you see a charge,"

    refute BookingUserMessages.checkout_payment_confirmation_failed() =~
             "on your card"

    refute BookingUserMessages.checkout_payment_confirmation_failed() =~
             "contact us"
  end

  test "modification redirect error messages" do
    assert BookingUserMessages.modification_redirect_hold_expired() =~
             "original booking is unchanged"

    assert BookingUserMessages.modification_redirect_hold_expired() =~
             "info@ysc.org"

    refute BookingUserMessages.modification_redirect_hold_expired() =~
             "reservation hold"

    assert BookingUserMessages.modification_redirect_ledger_payment_failed() =~
             "My Bookings & Payments"

    assert BookingUserMessages.modification_redirect_update_failed() =~
             "couldn't update your booking"

    assert BookingUserMessages.modification_finalize_failed() =~
             "couldn't save your new dates"

    assert BookingUserMessages.modification_edit_changes_button() ==
             "Edit changes"

    assert BookingUserMessages.modification_payment_step_helper() =~
             "Edit your dates or guests before you pay"

    refute BookingUserMessages.modification_payment_step_helper() =~
             "Go back"

    assert BookingUserMessages.modification_abandon_payment_in_progress() =~
             "still processing"

    assert BookingUserMessages.modification_abandon_payment_in_progress() =~
             "can't edit your changes yet"

    refute BookingUserMessages.modification_abandon_payment_in_progress() =~
             "can't go back yet"

    assert BookingUserMessages.modification_abandon_failed() =~
             "couldn't edit your changes"

    assert BookingUserMessages.modification_abandon_failed() =~
             "Edit changes again"

    assert BookingUserMessages.modification_abandon_failed() =~
             "info@ysc.org"

    refute BookingUserMessages.modification_abandon_failed() =~
             "cancel this payment yet"

    assert BookingUserMessages.modification_after_payment_recovery_suffix() =~
             "booking reference"

    refute BookingUserMessages.modification_after_payment_recovery_suffix() =~
             "confirmation number"

    assert BookingUserMessages.cancel_refund_error({:payment_not_found, nil}) =~
             "booking reference"

    refute BookingUserMessages.cancel_refund_error({:payment_not_found, nil}) =~
             "confirmation number"

    refute BookingUserMessages.cancel_refund_error({:payment_not_found, nil}) =~
             "process a refund"

    refute BookingUserMessages.cancel_refund_error({:refund_failed, nil}) =~
             "processed automatically"

    assert BookingUserMessages.cancel_refund_error({:calculation_failed, nil}) =~
             "couldn't calculate your refund"

    assert BookingUserMessages.cancel_refund_error({:refund_failed, nil}) =~
             "couldn't send your refund automatically"

    assert BookingUserMessages.cancel_refund_error(
             {:pending_refund_failed, nil}
           ) =~
             "couldn't submit your refund for review"

    assert BookingUserMessages.cancel_refund_error({:cancellation_failed, nil}) =~
             "couldn't cancel your booking"

    assert BookingUserMessages.cancel_refund_error(
             {:cancellation_failed, :payment_in_progress}
           ) =~
             "still processing"

    assert BookingUserMessages.hold_cancel_payment_already_confirmed() =~
             "payment already went through"

    refute BookingUserMessages.cancel_refund_error({:payment_not_found, nil}) =~
             "reservation"

    refute BookingUserMessages.modification_forfeiture_body() =~ "reservation"

    refute BookingUserMessages.modification_acknowledgment_required() =~
             "reservation"
  end

  test "booking creation failed message" do
    message = BookingUserMessages.booking_creation_failed()

    assert message =~ "couldn't complete your booking"
    assert message =~ "not been charged"
    assert message =~ "info@ysc.org"
  end
end
