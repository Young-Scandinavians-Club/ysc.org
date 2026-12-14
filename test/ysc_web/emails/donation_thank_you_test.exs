defmodule YscWeb.Emails.DonationThankYouTest do
  use Ysc.DataCase, async: true

  import Ysc.SaunaTilesFixtures

  alias Ysc.Accounts.EmailCategories
  alias Ysc.Ledgers.Payment
  alias YscWeb.Emails.DonationThankYou
  alias YscWeb.Emails.Notifier

  defp payment(amount \\ Money.new(:USD, 75)) do
    %Payment{amount: amount, payment_date: ~U[2026-12-09 18:30:00Z]}
  end

  test "is registered as a transactional (account) email" do
    assert Notifier.get_template_module("donation_thank_you") ==
             DonationThankYou

    assert DonationThankYou.get_template_name() == "donation_thank_you"
    assert EmailCategories.get_category("donation_thank_you") == :account
    assert EmailCategories.bypasses_suppression?("donation_thank_you")
  end

  test "thanks the donor with amount and date, and no tile section below $200" do
    data =
      DonationThankYou.prepare_email_data(payment(), %{
        name: "Astrid Lindgren",
        email: "astrid@example.com"
      })

    assert data.first_name == "Astrid"
    assert data.amount == "$75.00"
    assert data.donation_date == "December 09, 2026"
    assert data.tile_url == nil

    html = DonationThankYou.render(data)
    assert html =~ "Hej Astrid"
    assert html =~ "$75.00"
    assert html =~ "December 09, 2026"
    refute html =~ "Design your tile"
  end

  test "greets an unnamed donor warmly" do
    data =
      DonationThankYou.prepare_email_data(payment(), %{
        name: nil,
        email: "x@example.com"
      })

    assert data.first_name == "friend"
    assert DonationThankYou.render(data) =~ "Hej friend"
  end

  test "carries the private design link for a $200 donation (text only)" do
    order = tile_order_fixture(amount: Money.new(:USD, 200))

    data =
      DonationThankYou.prepare_email_data(
        order.payment,
        %{name: "Ada Lovelace"},
        order
      )

    assert data.tile_url == Ysc.SaunaTiles.design_url(order)
    assert data.tile_url =~ "/sauna-tiles/" <> order.token
    assert data.tile_clip_art == false

    html = DonationThankYou.render(data)
    assert html =~ "Design your tile"
    assert html =~ data.tile_url
    assert html =~ "three lines"
    refute html =~ "clip art"
  end

  test "mentions clip art for a $250 donation" do
    order = tile_order_fixture(amount: Money.new(:USD, 250))

    data =
      DonationThankYou.prepare_email_data(
        order.payment,
        %{name: "Ada Lovelace"},
        order
      )

    assert data.tile_clip_art == true
    assert DonationThankYou.render(data) =~ "clip art"
  end
end
