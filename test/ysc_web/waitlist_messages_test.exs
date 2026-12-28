defmodule YscWeb.WaitlistMessagesTest do
  use ExUnit.Case, async: true

  alias YscWeb.WaitlistMessages

  @reasons [
    :membership_required,
    :waitlist_closed,
    :not_open,
    :not_waiting,
    :has_offer,
    :offer_ended,
    :in_checkout,
    :checkout_payment_in_progress,
    :member_only_not_eligible,
    :member_only_limit_exceeded,
    :tier_purchase_limit_exceeded,
    :ticket_quantity_exceeds_limit,
    :purchase_limit_exceeded,
    :invalid_ticket_types,
    :already_listed,
    :already_ended,
    :no_tickets,
    :not_found
  ]

  test "every known reason has its own explanation" do
    fallback = WaitlistMessages.error(:something_unexpected)
    messages = Enum.map(@reasons, &WaitlistMessages.error/1)

    refute fallback in messages
    assert Enum.all?(messages, &(is_binary(&1) and &1 != ""))
  end

  test "an event without a date has no start" do
    assert WaitlistMessages.event_starts(%{start_date: nil}) == nil
  end

  test "a returned discount says what it's worth and until when" do
    discount = %{
      discount_percentage: Decimal.new("50.00"),
      ticket_tier: %{name: "Member"},
      expires_at: nil
    }

    assert WaitlistMessages.discount(discount) ==
             "50% off one Member ticket, taken off at checkout."

    expiring = %{discount | expires_at: ~U[2027-01-15 20:00:00Z]}

    assert WaitlistMessages.discount(expiring) =~
             "Use it by January 15, 2027"
  end
end
