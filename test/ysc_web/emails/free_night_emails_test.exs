defmodule YscWeb.Emails.FreeNightEmailsTest do
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures

  alias YscWeb.Emails

  @headline "Clear Lake"

  test "receipts and approval email promise the night only when granted" do
    user = user_fixture()

    for {module, base} <- [
          {Emails.MembershipPaymentConfirmation,
           Emails.MembershipPaymentConfirmation.prepare_email_data(
             user,
             :single,
             Money.new(:USD, 45),
             ~D[2026-12-10]
           )},
          {Emails.MembershipRenewalSuccess,
           Emails.MembershipRenewalSuccess.prepare_email_data(
             user,
             :single,
             Money.new(:USD, 45),
             ~D[2026-12-10],
             "subscription_cycle"
           )},
          {Emails.ApplicationApprovedPaymentSuccess,
           %{first_name: "Astrid", bank_payment: false}}
        ] do
      with_night = module.render(Map.put(base, :free_night, true))
      without = module.render(base)

      assert with_night =~ "rejoining later does not include a free night"
      assert with_night =~ "/bookings/clear-lake"
      refute without =~ "rejoining later does not include a free night"
    end
  end

  test "subjects call out the night" do
    assert Emails.MembershipPaymentConfirmation.get_subject(%{free_night: true}) =~
             @headline

    assert Emails.MembershipRenewalSuccess.get_subject(%{free_night: true}) =~
             @headline
  end

  test "the welcome email leads with the invitation to Clear Lake" do
    user = user_fixture()

    {:ok, _} =
      Ysc.Bookings.MembershipFreeNight.grant_for_renewal(user, "in_welcome")

    data = Emails.WelcomeEmail.prepare_email_data(user)
    html = Emails.WelcomeEmail.render(data)

    assert Emails.WelcomeEmail.get_subject(data) =~ @headline
    assert html =~ "Your first night at Clear Lake is on us"
    assert html =~ "/images/clear_lake_midsummer.jpg"
    assert html =~ data.free_night_book_by
    refute html =~ "Discover Clear Lake"
  end

  test "the welcome email without a night keeps its usual Clear Lake intro" do
    data = Emails.WelcomeEmail.prepare_email_data(user_fixture())
    html = Emails.WelcomeEmail.render(data)

    assert Emails.WelcomeEmail.get_subject(data) == "Getting started at YSC"
    assert html =~ "Discover Clear Lake"
    refute html =~ "Your first night at Clear Lake is on us"
  end

  test "pay-your-dues and renewal emails mention the night" do
    assigns = %{
      first_name: "Astrid",
      pay_membership_url: "https://example.test/membership",
      upcoming_events_url: "https://example.test/events",
      membership_url: "https://example.test/membership",
      payment_methods_url: "https://example.test/payment",
      renewal_date: "Dec 17, 2026",
      headline: "Your Membership Renews in 7 Days",
      free_night: true
    }

    for module <- [
          Emails.ApplicationApproved,
          Emails.MembershipPaymentReminder7Day,
          Emails.MembershipPaymentReminder30Day,
          Emails.MembershipRenewalReminder,
          Emails.MembershipRenewalPaymentMethodReminder
        ] do
      assert module.render(assigns) =~
               "rejoining later does not include a free night",
             "#{inspect(module)} is missing the free night"
    end
  end

  test "unpaid applicants are only offered a night they would get" do
    native = user_fixture()
    imported = %{user_fixture() | post_migration_onboarding_completed_at: nil}

    for module <- [
          Emails.MembershipPaymentReminder7Day,
          Emails.MembershipPaymentReminder30Day
        ] do
      assert module.prepare_email_data(native).free_night
      data = module.prepare_email_data(imported)
      refute data.free_night
      refute module.render(data) =~ "free night"
    end

    refute Emails.ApplicationApproved.render(%{first_name: "Astrid"}) =~
             "free night"
  end

  test "a failed plan change doesn't promise a night" do
    prepare = fn billing_reason ->
      Emails.MembershipPaymentFailure.prepare_email_data(
        user_fixture(),
        :single,
        true,
        "in_failed",
        billing_reason
      )
    end

    assert prepare.("subscription_cycle").free_night
    refute prepare.("subscription_update").free_night

    refute Emails.MembershipPaymentFailure.prepare_email_data(
             user_fixture(),
             :single,
             true,
             "in_failed_invoice",
             "subscription_cycle",
             "send_invoice"
           ).free_night
  end

  test "the plain text waits for a bank payment to clear" do
    assert Emails.FreeNightCopy.free_night_plain_text(bank_payment: true) =~
             "as soon as your bank payment clears"

    assert Emails.FreeNightCopy.free_night_plain_text() =~
             "comes off your total at checkout"
  end
end
