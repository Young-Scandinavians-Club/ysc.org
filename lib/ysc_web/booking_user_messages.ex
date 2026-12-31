defmodule YscWeb.BookingUserMessages do
  @moduledoc false

  def reservation_not_found do
    trim("""
    We couldn't find this booking. It may have expired, already been confirmed, or belong to a different account. Contact info@ysc.org if you need help.
    """)
  end

  def checkout_not_found do
    trim("""
    We couldn't find this booking. It may have expired, already been confirmed, or belong to a different account. If you were finishing payment, start a new booking from the cabin page. Contact info@ysc.org if you need help.
    """)
  end

  def modification_acknowledgment_required do
    "Please check the box at the bottom of the form confirming you understand that changing this booking means you won't receive a refund, even if our usual cancellation policy would allow one."
  end

  def modification_forfeiture_title do
    "No refunds after you change this booking"
  end

  def modification_forfeiture_body do
    trim("""
    If you change this booking, you cannot get a refund later — even if our usual cancellation rules would have allowed one.
    """)
  end

  def modification_forfeiture_acknowledgment do
    "I understand and accept that this change makes my booking non-refundable."
  end

  def modification_forfeiture_after_change do
    trim("""
    Because you changed this booking, you cannot get a refund if you cancel later — even if our usual cancellation rules would have allowed one.
    """)
  end

  @doc """
  Helper under the Change Booking children field.

  The original Tahoe booking form already says children under 5 stay for free.
  The change form only labeled ages 5–17, so members adding a toddler had no
  cue to leave them out of the count (or that they could bring them at all).
  """
  def modification_children_under_five_note do
    "Children under 5 stay for free. Don't include them in this number."
  end

  @doc """
  Price-summary label for the extra amount on a booking change.

  Delta is clamped at $0 (no refunds). "Amount due now $0.00" reads like a bill
  for members who aren't paying anything extra.
  """
  def modification_amount_due_label(extra_to_pay?)
      when extra_to_pay? in [true, false] do
    if extra_to_pay?, do: "Amount due now", else: "Nothing extra to pay"
  end

  def clear_lake_no_booking_options do
    trim("""
    Neither booking option is available for these dates. Try different dates, or email info@ysc.org if you think this is a mistake.
    """)
  end

  def clear_lake_entire_cabin_occupied do
    "Entire cabin isn't available: Other members already have shared cabin stays on these dates."
  end

  def leave_unpaid_checkout_button do
    "Leave without booking"
  end

  def leave_unpaid_checkout_busy do
    "Leaving..."
  end

  def leave_unpaid_checkout_confirm do
    trim("""
    Leave without booking? These dates will go back on the calendar. Your stay is not booked yet.
    """)
  end

  def leave_unpaid_checkout_toast do
    trim("""
    You left without booking. Those dates are open again if you want to start over.
    """)
  end

  def clear_lake_blackout_date(date_str) do
    "The cabin isn't open for bookings on #{date_str}. This date may be reserved for maintenance or a club event. Please choose different dates, or contact info@ysc.org if you have questions."
  end

  def unavailable_blackout_dates do
    trim("""
    These dates aren't available for booking. They may be reserved for maintenance or a club event. Please choose different dates, or contact info@ysc.org if you have questions.
    """)
  end

  def tahoe_browse_only_notice do
    "You can still check availability and prices below."
  end

  def tahoe_review_booking_button do
    "Review booking"
  end

  def tahoe_review_modal_title do
    "Review your booking"
  end

  def tahoe_review_modal_intro do
    trim("""
    Your stay is not booked yet. Check the boxes below, then continue. Next you'll add guest names and pay to confirm these dates.
    """)
  end

  def tahoe_review_modal_continue_button do
    "Continue to guest names"
  end

  def tahoe_review_modal_back_button do
    "Go back"
  end

  def tahoe_hold_created_toast do
    trim("""
    These dates are held for a short time. Add guest names and pay on the next page to confirm your booking.
    """)
  end

  def checkout_guest_info_step_enter_guests(booker_attending? \\ true)

  def checkout_guest_info_step_enter_guests(true) do
    "Enter the names of everyone else staying with you. You're already included in the booking — only list the other people below."
  end

  def checkout_guest_info_step_enter_guests(false) do
    "Enter the names of everyone staying in this room. You're staying in your other room, so you aren't included here."
  end

  @doc """
  Shown on the guest form of a second room: the member is already staying in
  their first room, so this room is for other people.
  """
  def second_room_guest_info_notice do
    "You're already staying in your other room for these dates, so you aren't listed in this one. Enter the name of everyone staying in this room."
  end

  def checkout_guest_info_step_continue_payment do
    "Continue to payment — these dates are held temporarily, not confirmed yet. Finish checkout soon or they'll go back on the calendar."
  end

  def checkout_guest_info_step_continue_complimentary do
    "Continue to confirm your booking — these dates are held temporarily, not confirmed yet. Finish checkout soon or they'll go back on the calendar."
  end

  def checkout_hold_timer_intro do
    "These dates are held for"
  end

  @doc """
  Next-step sentence beside the hold countdown.

  "Pay now" is only true on the paid payment step. Guest-name and complimentary
  checkout still have the timer, but payment is not the next action.
  """
  def checkout_hold_timer_next_step(:guest_info, true) do
    "— not confirmed yet. Finish adding guest names, then confirm your booking. If the timer runs out, the dates go back on the calendar and you'll need to book again."
  end

  def checkout_hold_timer_next_step(:guest_info, false) do
    "— not confirmed yet. Finish adding guest names, then continue to payment. If the timer runs out, the dates go back on the calendar and you'll need to book again."
  end

  def checkout_hold_timer_next_step(_payment_step, true) do
    "— not confirmed yet. Confirm your booking before the timer runs out. If the timer runs out, the dates go back on the calendar and you'll need to book again."
  end

  def checkout_hold_timer_next_step(_payment_step, _complimentary) do
    "— not confirmed yet. Pay now to complete your booking. If the timer runs out, the dates go back on the calendar and you'll need to book again."
  end

  def insufficient_capacity_error(opts \\ []) do
    if Keyword.get(opts, :include_guest_count, false) do
      "There aren't enough open spots at the cabin for your dates and group size. Try fewer guests, different dates, or book the entire cabin."
    else
      "There aren't enough open spots at the cabin for your dates. Try different dates, fewer guests, or book the entire cabin."
    end
  end

  def insufficient_capacity_summary do
    "Not enough space available"
  end

  def property_unavailable_error do
    "The cabin isn't available for those dates. Try different dates or book the entire cabin."
  end

  def property_unavailable_summary do
    "Cabin unavailable"
  end

  def room_inactive do
    "This room isn't available to book right now."
  end

  def room_already_booked_for_dates do
    "Already booked for these dates"
  end

  def room_not_found do
    "We couldn't find this room. Refresh the page and try again."
  end

  def rooms_no_longer_available do
    "Those rooms aren't available anymore"
  end

  def cannot_book_second_room_solo do
    "You need more than one person in your group to book a second room."
  end

  @doc """
  Why the remaining room cards are disabled once the membership's room limit has
  been reached.
  """
  def room_limit_reached(1), do: single_membership_one_room()

  def room_limit_reached(max_rooms) when is_integer(max_rooms) do
    "You've picked the maximum of #{max_rooms} rooms for your membership. Uncheck a room if you want a different one."
  end

  def single_membership_one_room do
    "A Single membership can include one room per booking. Uncheck the room you already picked if you want a different one."
  end

  def already_have_room_second_booking do
    "You already have a room booked. For a second booking you can pick one room — uncheck the current room if you want a different one."
  end

  def room_min_charge_badge(min_occupancy)
      when is_integer(min_occupancy) and min_occupancy > 1 do
    "Priced for #{min_occupancy}+ guests"
  end

  def room_minimum_price_caption(min_occupancy)
      when is_integer(min_occupancy) do
    "(charged for #{min_occupancy} #{guest_word(min_occupancy)})"
  end

  def room_below_min_charge_title(room_name, min_required)
      when is_binary(room_name) and is_integer(min_required) do
    "#{room_name} is billed for at least #{min_required} #{guest_word(min_required)}"
  end

  def room_below_min_charge_body(min_required, formatted_nightly_min)
      when is_integer(min_required) and is_binary(formatted_nightly_min) do
    "You can still book with fewer people. You'll be charged for #{min_required} #{guest_word(min_required)} (#{formatted_nightly_min}/night)."
  end

  def room_minimum_pricing_applied(billable_people)
      when is_integer(billable_people) do
    "You're being charged for #{billable_people} #{guest_word(billable_people)} because this room has a #{billable_people}-guest minimum price."
  end

  def room_base_price_people_label(billable_people, guests_count)
      when is_integer(billable_people) and is_integer(guests_count) do
    if billable_people > guests_count do
      "charged for #{billable_people} #{guest_word(billable_people)}"
    else
      adult_count_label(billable_people)
    end
  end

  def room_base_price_people_label(billable_people, _guests_count)
      when is_integer(billable_people) do
    adult_count_label(billable_people)
  end

  def room_base_price_people_label(_billable_people, _guests_count),
    do: adult_count_label(0)

  def room_too_small_for_group(capacity, people) do
    "This room sleeps #{capacity} #{person_word(capacity)}, and your group has #{people}. Choose a larger room or reduce your group size."
  end

  def adding_room_still_too_small(selected_capacity, people, room_capacity) do
    "Even with this room, there still wouldn't be enough beds. Your selected rooms sleep #{selected_capacity}, this room sleeps #{room_capacity}, and your group has #{people}."
  end

  def guests_exceed_selected_rooms(total_guests, total_capacity) do
    "Your group has #{total_guests} #{person_word(total_guests)}, but the rooms you picked only sleep #{total_capacity}. Add another room or reduce your group size."
  end

  def membership_cta_label(had_membership?)
      when had_membership? in [true, false] do
    if had_membership?, do: "Renew membership", else: "Choose a membership"
  end

  def unpaid_membership_banner_title(had_membership?)
      when had_membership? in [true, false] do
    if had_membership?, do: "Membership Expired", else: "Membership Required"
  end

  def membership_required_link_text(had_membership? \\ false)
      when had_membership? in [true, false] do
    membership_cta_label(had_membership?)
  end

  def membership_required_message_html(
        membership_path,
        had_membership? \\ false
      )
      when is_binary(membership_path) and had_membership? in [true, false] do
    link =
      ~s(<a href="#{membership_path}" class="font-semibold text-amber-900 hover:text-amber-950 underline">#{membership_cta_label(had_membership?)}</a>)

    if had_membership? do
      "You need an active YSC membership to book the cabin. #{link} to restore access."
    else
      "You need an active YSC membership to book the cabin. #{link} and complete payment."
    end
  end

  def membership_required_plain_message(had_membership? \\ false)
      when had_membership? in [true, false] do
    if had_membership? do
      "You need an active YSC membership to book the cabin. Click your name in the top-right corner and open Membership to renew."
    else
      "You need an active YSC membership to book the cabin. Click your name in the top-right corner and open Membership to choose Single or Family and pay."
    end
  end

  def application_pending_approval_message do
    "Your membership application is still being reviewed by the board. You'll be able to make bookings after your application is approved and your membership is active."
  end

  def checkout_payment_step_pay do
    "Enter your payment details in the payment section to complete your booking"
  end

  def checkout_payment_step_confirm_complimentary do
    "Review the booking details below, then click Confirm booking to secure these dates"
  end

  def checkout_confirmation_email_step do
    "You'll get a confirmation email right away with your booking details"
  end

  def door_code_email_timing_phrase do
    "about 3 days before check-in"
  end

  def door_code_page_timing_phrase do
    "starting 48 hours before check-in"
  end

  def checkout_cabin_access_step do
    "You'll receive cabin access details (door code or key instructions) by email #{door_code_email_timing_phrase()}. The door code also appears on your booking page #{door_code_page_timing_phrase()}"
  end

  def confirmation_email_door_code_notice do
    "About 3 days before check-in, we'll email you the door code and check-in information. Please keep an eye out for this email! The same code also appears on your booking page #{door_code_page_timing_phrase()} — use View Booking Details below."
  end

  def confirmation_email_door_code_next_step do
    "We'll email the door code #{door_code_email_timing_phrase()}. You can also find it on your booking page #{door_code_page_timing_phrase()}"
  end

  def cabin_access_receipt_body do
    "We'll email the door code #{door_code_email_timing_phrase()}. Starting 48 hours before check-in, the same code also appears at the top of this page."
  end

  def cabin_access_receipt_body_when_visible do
    "Your door code is at the top of this page. Save it before you leave home — cell service can be limited at the cabin."
  end

  def cabin_access_info_link_label do
    "How cabin access works"
  end

  def cabin_access_info_tab_body do
    "We'll email the door code #{door_code_email_timing_phrase()}. The same code also appears on your booking confirmation page #{door_code_page_timing_phrase()}, and stays visible during your stay."
  end

  def door_code_present?(code) when is_binary(code) do
    trimmed = String.trim(code)
    trimmed != "" and trimmed != "Not Available"
  end

  def door_code_present?(_code), do: false

  def door_code_not_ready_title do
    "Door code not ready yet"
  end

  def door_code_not_ready_email_body do
    "Your door code isn't ready yet. It will show on your booking page #{door_code_page_timing_phrase()} — use View Booking Details below. Contact the Cabin Master (details at the bottom of this email) only if it's still missing then."
  end

  def door_code_not_ready_sms_phrase do
    "Your door code isn't ready yet. It shows on your booking page #{door_code_page_timing_phrase()}. Contact the Cabin Master if it's still missing then."
  end

  def checkout_manage_booking_step do
    "View or change your booking anytime from My Bookings & Payments (click your name in the top-right corner), or use the link in your confirmation email"
  end

  def checkout_pricing_load_failed do
    trim("""
    We couldn't load the pricing for this booking. Please go back and try again, or email info@ysc.org if this keeps happening.
    """)
  end

  def checkout_payment_setup_failed do
    trim("""
    We couldn't set up payment. Please try again, or email info@ysc.org for help.
    """)
  end

  def checkout_payment_confirmation_failed do
    trim("""
    Something went wrong while confirming your booking. If you see a charge, email info@ysc.org with the date and amount before trying to pay again — we'll make sure you're not charged twice.
    """)
  end

  def checkout_booking_confirmation_failed do
    trim("""
    We couldn't confirm your booking. Please try again, or email info@ysc.org for help.
    """)
  end

  def checkout_cancel_failed do
    trim("""
    We couldn't leave checkout. Your dates are still held. Try Leave without booking again, or email info@ysc.org if you need help.
    """)
  end

  def checkout_cancel_payment_in_progress do
    trim("""
    Your payment is still processing, so we can't leave checkout yet. Stay on this page — if the payment goes through, your stay will be confirmed.
    """)
  end

  def modification_edit_changes_button do
    "Edit changes"
  end

  def modification_payment_step_helper do
    "Changed your mind? Edit your dates or guests before you pay."
  end

  def modification_abandon_payment_in_progress do
    trim("""
    Your payment is still processing, so we can't edit your changes yet. Stay on this page — if the payment goes through, your booking will be updated.
    """)
  end

  def modification_abandon_failed do
    trim("""
    We couldn't edit your changes. Stay on this page and try Edit changes again, or email info@ysc.org if you need help.
    """)
  end

  def checkout_hold_expired do
    trim("""
    These dates are no longer reserved for you. Go back to the cabin page and start a new booking.
    """)
  end

  def checkout_hold_expired_toast do
    "These dates are no longer reserved. Start a new booking from the cabin page."
  end

  def checkout_redirect_payment_canceled do
    "Payment was canceled. Your dates are still held — you can try again from this page."
  end

  def checkout_redirect_payment_failed do
    trim("""
    Payment failed. Your dates are still held — please try again, or email info@ysc.org if the problem persists.
    """)
  end

  def booking_creation_failed do
    trim("""
    We couldn't complete your booking. You have not been charged. Please try again, or choose different dates. If the problem continues, email info@ysc.org with your dates and guest count.
    """)
  end

  def booking_creation_failed_sidebar do
    "Couldn't complete booking. You weren't charged — try again."
  end

  def modification_redirect_hold_expired do
    trim("""
    Your payment went through, but we couldn't save your new dates in time. Your original booking is unchanged. Try changing your dates again from this booking page. If you were charged twice or your dates look wrong, email info@ysc.org with #{booking_reference_support_phrase()}.
    """)
  end

  def modification_redirect_ledger_payment_failed do
    trim("""
    Your payment went through, but we couldn't record it for your updated booking. #{modification_after_payment_recovery_body()}
    """)
  end

  def modification_redirect_update_failed do
    trim("""
    Your payment went through, but we couldn't update your booking. #{modification_after_payment_recovery_body()}
    """)
  end

  def modification_finalize_failed do
    trim("""
    Your payment went through, but we couldn't save your new dates. #{modification_after_payment_recovery_body()}
    """)
  end

  def modification_after_payment_recovery_suffix do
    " #{modification_after_payment_recovery_body()}"
  end

  def hold_cancel_payment_already_confirmed do
    "Your payment already went through, so we confirmed this booking instead of cancelling it. You can cancel the confirmed stay from this page if you still want to."
  end

  def cancel_refund_error(reason) do
    support = "Email info@ysc.org with #{booking_reference_support_phrase()}"

    case reason do
      {:payment_not_found, _} ->
        "We cancelled your booking, but we couldn't find your payment record to start your refund. #{support} and we'll help."

      {:calculation_failed, _} ->
        "We cancelled your booking, but we couldn't calculate your refund right now. #{support} and we'll follow up."

      {:refund_failed, _} ->
        "We cancelled your booking, but we couldn't send your refund automatically. #{support} and we'll help."

      {:pending_refund_failed, _} ->
        "We cancelled your booking, but we couldn't submit your refund for review. #{support} and we'll follow up."

      {:cancellation_failed, :payment_in_progress} ->
        "Your payment is still processing, so we couldn't cancel this booking yet. Please wait a moment and try again, or email info@ysc.org if it stays stuck."

      {:cancellation_failed, _} ->
        "We couldn't cancel your booking. Please try again, or email info@ysc.org if the problem continues."
    end
  end

  def booking_reference_support_phrase do
    "your booking reference (shown on your receipt as Booking Reference)"
  end

  def cabin_rules_receipt_reminder(:tahoe) do
    "Bring your own sheets, pillowcases, towels, and sleeping bags. The cabin does not supply linens. Leave the kitchen clean before you go."
  end

  def cabin_rules_receipt_reminder(:clear_lake) do
    "Pack linens or camping gear: sheets or a sleeping bag, and a tent if you're camping on the lawn in summer. Leave the kitchen clean before you go."
  end

  defp modification_after_payment_recovery_body do
    "Open this booking from My Bookings & Payments (click your name in the top-right corner) and check whether the dates updated. If they didn't, email info@ysc.org with #{booking_reference_support_phrase()}."
  end

  defp person_word(1), do: "person"
  defp person_word(_count), do: "people"

  defp guest_word(1), do: "guest"
  defp guest_word(_count), do: "guests"

  defp adult_count_label(1), do: "1 adult"

  defp adult_count_label(count) when is_integer(count) and count >= 0,
    do: "#{count} adults"

  defp adult_count_label(_count), do: "0 adults"

  defp trim(string), do: String.trim(string)
end
