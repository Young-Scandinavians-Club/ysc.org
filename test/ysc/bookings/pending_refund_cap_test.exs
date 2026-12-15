defmodule Ysc.Bookings.PendingRefundCapTest do
  @moduledoc """
  Approving a pending refund must not refund more than is left on the payment,
  the same rule `Ysc.Refunds.issue/4` enforces for direct refunds.
  """
  use Ysc.DataCase, async: false

  import Mox
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures

  alias Ysc.Bookings
  alias Ysc.Bookings.PendingRefund
  alias Ysc.Ledgers
  alias Ysc.Ledgers.Refund
  alias Ysc.Test.EnvHelper

  setup :verify_on_exit!

  setup do
    previous = Application.get_env(:ysc, :stripe_client)
    Application.put_env(:ysc, :stripe_client, Ysc.TestStripeClient)
    on_exit(fn -> Application.put_env(:ysc, :stripe_client, previous) end)
    Ledgers.ensure_basic_accounts()

    user = user_fixture()
    admin = user_fixture(%{role: :admin})
    booking = booking_fixture(%{user_id: user.id})
    n = System.unique_integer([:positive])

    {:ok, payment} =
      Ledgers.create_payment(%{
        user_id: user.id,
        external_provider: :stripe,
        external_payment_id: "pi_pending_cap_#{n}",
        amount: Money.new(:USD, 100),
        status: :completed,
        payment_date: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    for {account, debit_credit} <- [
          {"stripe_account", :debit},
          {"membership_revenue", :credit}
        ] do
      {:ok, _} =
        Ledgers.create_entry(%{
          account_id: Ledgers.get_account_by_name(account).id,
          payment_id: payment.id,
          related_entity_type: :membership,
          related_entity_id: Ecto.ULID.generate(),
          amount: payment.amount,
          debit_credit: debit_credit
        })
    end

    %{admin: admin, booking: booking, payment: payment}
  end

  defp pending_refund!(booking, payment, policy_amount) do
    {:ok, pr} =
      %PendingRefund{}
      |> PendingRefund.changeset(%{
        booking_id: booking.id,
        payment_id: payment.id,
        policy_refund_amount: policy_amount,
        status: :pending
      })
      |> Repo.insert()

    pr
  end

  defp refund_count(payment) do
    Repo.aggregate(
      from(r in Refund, where: r.payment_id == ^payment.id),
      :count
    )
  end

  test "an admin amount above the payment is refused before Stripe is called",
       ctx do
    pr = pending_refund!(ctx.booking, ctx.payment, Money.new(:USD, 40))

    # No expectations: any call to Stripe now raises and fails the test.
    Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

    assert {:error, {:exceeds_refundable, remaining}} =
             Bookings.approve_pending_refund(
               pr,
               Money.new(:USD, 150),
               "too much",
               ctx.admin
             )

    assert Money.equal?(remaining, Money.new(:USD, 100))
    reloaded = Repo.get!(PendingRefund, pr.id)
    assert reloaded.status == :pending
    assert reloaded.stripe_attempted_at == nil
    assert refund_count(ctx.payment) == 0
  end

  test "an approval is refused when earlier refunds have used up the payment",
       ctx do
    {:ok, _} =
      Ledgers.process_refund(%{
        payment_id: ctx.payment.id,
        refund_amount: Money.new(:USD, 80),
        reason: "Earlier refund",
        external_refund_id: "re_earlier_#{System.unique_integer([:positive])}"
      })

    pr = pending_refund!(ctx.booking, ctx.payment, Money.new(:USD, 50))
    Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

    assert {:error, {:exceeds_refundable, remaining}} =
             Bookings.approve_pending_refund(pr, nil, nil, ctx.admin)

    assert Money.equal?(remaining, Money.new(:USD, 20))
    assert Repo.get!(PendingRefund, pr.id).status == :pending
    assert refund_count(ctx.payment) == 1
  end

  test "the exact remainder is approved", ctx do
    {:ok, _} =
      Ledgers.process_refund(%{
        payment_id: ctx.payment.id,
        refund_amount: Money.new(:USD, 80),
        reason: "Earlier refund",
        external_refund_id: "re_earlier_#{System.unique_integer([:positive])}"
      })

    pr = pending_refund!(ctx.booking, ctx.payment, Money.new(:USD, 20))

    assert {:ok, updated, stripe_refund_id} =
             Bookings.approve_pending_refund(pr, nil, nil, ctx.admin)

    assert updated.status == :approved
    assert stripe_refund_id

    assert Money.equal?(
             Ledgers.refundable_amount(ctx.payment),
             Money.new(:USD, 0)
           )
  end

  test "a zero amount is still approved without Stripe even when nothing is left",
       ctx do
    {:ok, _} =
      Ledgers.process_refund(%{
        payment_id: ctx.payment.id,
        refund_amount: Money.new(:USD, 100),
        reason: "Full refund",
        external_refund_id: "re_full_#{System.unique_integer([:positive])}"
      })

    pr = pending_refund!(ctx.booking, ctx.payment, Money.new(:USD, 0))
    Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

    assert {:ok, updated, nil} =
             Bookings.approve_pending_refund(pr, nil, nil, ctx.admin)

    assert updated.status == :approved
  end

  test "a retry after a failed first attempt is not capped against its own refund",
       ctx do
    Application.put_env(:ysc, :stripe_client, Ysc.StripeRefundApproveTestClient)
    Ysc.TestStripeRefund.use_mock!()
    pr = pending_refund!(ctx.booking, ctx.payment, Money.new(:USD, 100))

    # First attempt: the response is lost / errors, so the row is reset to
    # :pending even though Stripe may have created the refund.
    expect(Stripe.RefundMock, :create, fn _params, _opts ->
      {:error,
       %Stripe.Error{
         source: :stripe,
         code: :invalid_request_error,
         message: "lost response",
         request_id: nil,
         extra: %{},
         user_message: nil
       }}
    end)

    assert {:error, {:refund_failed, "lost response"}} =
             EnvHelper.with_environment("dev", fn ->
               Bookings.approve_pending_refund(pr, nil, nil, ctx.admin)
             end)

    reloaded = Repo.get!(PendingRefund, pr.id)
    assert reloaded.status == :pending
    assert reloaded.stripe_attempted_at

    # Stripe did create it: the refund webhook books it in the ledger, which
    # leaves nothing refundable.
    {:ok, _} =
      Ledgers.process_refund(%{
        payment_id: ctx.payment.id,
        refund_amount: Money.new(:USD, 100),
        reason: "Booked by webhook",
        external_refund_id: "re_replayed"
      })

    assert Money.equal?(
             Ledgers.refundable_amount(ctx.payment),
             Money.new(:USD, 0)
           )

    # Retry: the same idempotency key makes Stripe replay the original refund,
    # and the ledger books it once by its external id.
    expect(Stripe.RefundMock, :create, fn _params, _opts ->
      {:ok, %Stripe.Refund{id: "re_replayed"}}
    end)

    assert {:ok, approved, "re_replayed"} =
             EnvHelper.with_environment("dev", fn ->
               Bookings.approve_pending_refund(pr, nil, nil, ctx.admin)
             end)

    assert approved.status == :approved
    assert refund_count(ctx.payment) == 1
  end
end
