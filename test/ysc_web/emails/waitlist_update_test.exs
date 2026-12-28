defmodule YscWeb.Emails.WaitlistUpdateTest do
  use ExUnit.Case, async: true

  alias YscWeb.Emails.WaitlistUpdate

  @event %Ysc.Events.Event{
    id: "01HZZZZZZZZZZZZZZZZZZZZZZZ",
    title: "Midsummer Picnic",
    start_date: ~U[2026-06-20 00:00:00Z],
    start_time: ~T[18:00:00],
    location_name: "Golden Gate Park"
  }
  @member %{id: nil, email: "astrid@example.com", first_name: "Astrid"}

  defp render(kind, details) do
    data = WaitlistUpdate.prepare_email_data(kind, @member, @event, details)
    assert data.subject =~ "Midsummer Picnic"

    data
    |> Jason.encode!()
    |> Jason.decode!()
    |> Map.new(fn {key, value} -> {String.to_existing_atom(key), value} end)
    |> WaitlistUpdate.render()
  end

  test "an offer lists the ticket types and the deadline" do
    html =
      render(:offer_available, %{
        quantity: 1,
        types: [
          %{name: "Member", price: Money.new(50, :USD)},
          %{name: "Child <12", price: Money.new(20, :USD)},
          %{name: "Baby", price: nil}
        ],
        expires_at: ~U[2026-06-18 19:00:00Z]
      })

    assert html =~ "Member ($50.00), Child &lt;12 ($20.00), Baby (free)"
    assert html =~ "12:00 PM"
    assert html =~ "/events/#{@event.id}/waitlist"
  end

  test "joining tells the place in line" do
    html = render(:joined, %{quantity: 2, accept_fewer: true, position: 3})
    assert html =~ "number 3 in line for 2 tickets"
    assert html =~ "one hour before the event"
  end

  test "a sale states the refund, the fee and the returned discount" do
    html =
      render(:ticket_sold, %{
        tier_name: "Member",
        reference_id: "TKT-1",
        refund_amount: Money.new("23.97", :USD),
        fee_withheld: Money.new("1.03", :USD),
        discount: %{
          discount_percentage: Decimal.new("50.00"),
          expires_at: nil
        }
      })

    assert html =~ "$23.97"
    assert html =~ "$1.03"
    assert html =~ "50% discount back"
  end

  test "every other kind renders" do
    for {kind, details} <- [
          passed_over: %{quantity: 2},
          offer_ended: %{quantity: 1, why: "expired"},
          offer_ended: %{quantity: 2, why: "cancelled"},
          offer_ended: %{quantity: 1, why: "ended_by_admin"},
          offer_ended: %{quantity: 1, why: "closed"},
          offer_ended: %{quantity: 1, why: "event_cancelled"},
          ticket_not_sold: %{quantity: 2}
        ] do
      assert render(kind, details) =~ "Astrid"
    end
  end

  test "names typed by members are escaped" do
    html =
      render(:ticket_no_longer_valid, %{
        tier_name: "Member",
        owner_name: "<b>Olle</b>"
      })

    refute html =~ "<b>Olle</b>"
    assert html =~ "&lt;b&gt;Olle&lt;/b&gt;"
  end
end
