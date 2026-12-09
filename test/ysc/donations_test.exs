defmodule Ysc.DonationsTest do
  @moduledoc """
  A booked Stripe Payment Link donation sends one thank-you email and, from
  $200, creates a sauna tile order whose design link is in that email.
  """
  use Ysc.DataCase, async: false

  import Ecto.Query
  import Ysc.AccountsFixtures

  alias Ysc.Donations
  alias Ysc.Ledgers
  alias Ysc.Ledgers.Payment
  alias Ysc.Repo
  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.TileOrder
  alias Ysc.Stripe.WebhookHandler

  setup do
    Ledgers.ensure_basic_accounts()
    Cachex.clear(:ysc_cache)
    previous = Application.get_env(:ysc, :stripe_client)

    Application.put_env(
      :ysc,
      :stripe_client,
      Ysc.Stripe.DonationPaymentLinkTestClient
    )

    on_exit(fn ->
      if previous do
        Application.put_env(:ysc, :stripe_client, previous)
      else
        Application.delete_env(:ysc, :stripe_client)
      end
    end)

    :ok
  end

  # Oban runs inline in tests, so the email has already gone through the
  # Swoosh test adapter: collect the thank-you mails sent to this process.
  defp sent_thank_yous do
    Stream.repeatedly(fn ->
      receive do
        {:email,
         %Swoosh.Email{subject: "Thank you for your donation to YSC"} = email} ->
          email
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(& &1)
  end

  defp donate(
         intent_id,
         amount_cents,
         details \\ nil,
         link \\ "plink_tahoe_kitchen"
       ) do
    WebhookHandler.handle_webhook_event("checkout.session.completed", %{
      "id" => "cs_#{intent_id}",
      "object" => "checkout.session",
      "payment_status" => "paid",
      "payment_link" => link,
      "payment_intent" => intent_id,
      "amount_total" => amount_cents,
      "currency" => "usd",
      "customer_details" =>
        details || %{"email" => "ada@example.com", "name" => "Ada Lovelace"}
    })
  end

  describe "thank-you email" do
    test "is sent to a donor with no account, with amount and date" do
      assert :ok = donate("pi_ty_guest", 5_000)

      payment = Repo.get_by!(Payment, external_payment_id: "pi_ty_guest")
      assert payment.user_id == nil

      assert [email] = sent_thank_yous()
      assert email.to == [{"", "ada@example.com"}]
      assert email.html_body =~ "Hej Ada"
      assert email.html_body =~ "$50.00"

      assert email.html_body =~
               Calendar.strftime(payment.payment_date, "%B %d, %Y")

      refute email.html_body =~ "/sauna-tiles/"
    end

    test "is recorded once under the payment's idempotency key" do
      assert :ok = donate("pi_ty_key", 5_000)
      payment = Repo.get_by!(Payment, external_payment_id: "pi_ty_key")

      key = Donations.thank_you_idempotency_key(payment)

      assert Repo.aggregate(
               from(m in Ysc.Messages.MessageIdempotency,
                 where:
                   m.idempotency_key == ^key and
                     m.message_template == "donation_thank_you"
               ),
               :count
             ) == 1
    end

    test "is sent to the member's own address when the donor has an account" do
      user = user_fixture()

      assert :ok =
               donate("pi_ty_member", 5_000, %{
                 "email" => user.email,
                 "name" => "#{user.first_name} #{user.last_name}"
               })

      payment = Repo.get_by!(Payment, external_payment_id: "pi_ty_member")
      assert payment.user_id == user.id

      assert [email] = sent_thank_yous()
      assert email.to == [{"", user.email}]
    end

    test "is sent once when Stripe replays the webhook" do
      assert :ok = donate("pi_ty_replay", 5_000)
      assert :ok = donate("pi_ty_replay", 5_000)
      assert :ok = donate("pi_ty_replay", 5_000)

      assert [_one] = sent_thank_yous()
    end

    test "is not sent twice when the follow-up runs again for a payment" do
      assert :ok = donate("pi_ty_direct", 5_000)
      payment = Repo.get_by!(Payment, external_payment_id: "pi_ty_direct")

      donor = %{user_id: nil, name: "Ada Lovelace", email: "ada@example.com"}
      assert :ok = Donations.donation_booked(payment, donor)
      assert :ok = Donations.donation_booked(payment, donor)

      assert [_one] = sent_thank_yous()
    end

    test "is skipped, without failing the webhook, when there is no donor email" do
      assert :ok = donate("pi_ty_noemail", 5_000, %{"name" => "No Email"})

      assert Repo.get_by(Payment, external_payment_id: "pi_ty_noemail")
      assert sent_thank_yous() == []
    end
  end

  describe "fund filter" do
    test "a $250 gift to another fund gets the thank-you email but no tile" do
      assert :ok = donate("pi_other_250", 25_000, nil, "plink_sauna_roof")

      payment = Repo.get_by!(Payment, external_payment_id: "pi_other_250")
      assert payment.metadata["quickbooks_income_account"] == "Sauna Roof Fund"
      assert SaunaTiles.get_order_by_payment_id(payment.id) == nil
      assert Repo.aggregate(TileOrder, :count) == 0

      assert [email] = sent_thank_yous()
      assert email.html_body =~ "$250.00"
      refute email.html_body =~ "/sauna-tiles/"
      refute email.html_body =~ "Design your tile"
    end

    test "kitchen fund gifts of $200 and $250 earn the two tile types" do
      assert :ok = donate("pi_kitchen_200", 20_000)
      assert :ok = donate("pi_kitchen_250", 25_000)

      tiers =
        for id <- ["pi_kitchen_200", "pi_kitchen_250"] do
          payment = Repo.get_by!(Payment, external_payment_id: id)
          SaunaTiles.get_order_by_payment_id(payment.id).tile_tier
        end

      assert tiers == [:text_only, :clip_art]
      assert [_, _] = sent_thank_yous()
    end

    test "the tile email describes a thank-you for kitchen fund donors, not a sauna fundraiser" do
      assert :ok = donate("pi_kitchen_copy", 25_000)

      assert [email] = sent_thank_yous()

      assert email.html_body =~
               "thank-you for supporting the new Tahoe cabin kitchen"

      assert email.html_body =~ "displayed on the Tahoe cabin sauna wall"
      refute String.downcase(email.html_body) =~ "fundrais"
    end
  end

  describe "sauna tile eligibility on booking" do
    test "$199.99 gets no tile order and no design link" do
      assert :ok = donate("pi_tile_19999", 19_999)

      payment = Repo.get_by!(Payment, external_payment_id: "pi_tile_19999")
      assert SaunaTiles.get_order_by_payment_id(payment.id) == nil

      assert [email] = sent_thank_yous()
      refute email.html_body =~ "/sauna-tiles/"
    end

    test "$200 gets a text-only tile order linked from the email" do
      assert :ok = donate("pi_tile_200", 20_000)

      payment = Repo.get_by!(Payment, external_payment_id: "pi_tile_200")

      assert %TileOrder{} =
               order = SaunaTiles.get_order_by_payment_id(payment.id)

      assert order.tile_tier == :text_only
      assert order.status == :pending_design
      assert order.donor_email == "ada@example.com"
      assert order.donor_name == "Ada Lovelace"
      assert order.user_id == nil

      assert [email] = sent_thank_yous()
      assert email.html_body =~ SaunaTiles.design_url(order)
      refute email.html_body =~ "clip art"
    end

    test "$250 gets a clip art tile order" do
      assert :ok = donate("pi_tile_250", 25_000)

      payment = Repo.get_by!(Payment, external_payment_id: "pi_tile_250")
      order = SaunaTiles.get_order_by_payment_id(payment.id)
      assert order.tile_tier == :clip_art

      assert [email] = sent_thank_yous()
      assert email.html_body =~ SaunaTiles.design_url(order)
      assert email.html_body =~ "clip art"
    end

    test "a replayed webhook keeps the one order and its token" do
      assert :ok = donate("pi_tile_replay", 25_000)
      payment = Repo.get_by!(Payment, external_payment_id: "pi_tile_replay")
      %TileOrder{token: token} = SaunaTiles.get_order_by_payment_id(payment.id)

      assert :ok = donate("pi_tile_replay", 25_000)

      assert Repo.aggregate(TileOrder, :count) == 1
      assert SaunaTiles.get_order_by_payment_id(payment.id).token == token
    end

    test "a member's order is linked to their account" do
      user = user_fixture()

      assert :ok =
               donate("pi_tile_member", 20_000, %{
                 "email" => user.email,
                 "name" => "Some Member"
               })

      payment = Repo.get_by!(Payment, external_payment_id: "pi_tile_member")
      assert SaunaTiles.get_order_by_payment_id(payment.id).user_id == user.id
    end
  end
end
