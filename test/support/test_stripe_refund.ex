defmodule Ysc.TestStripeRefund do
  @moduledoc """
  The default Stripe refund API in the test environment.

  `Ysc.Refunds` creates refunds through the module configured as
  `:stripe_refund_module` (the real `Stripe.Refund` outside tests). In tests
  that is this stub, so no request leaves the machine and every test that
  refunds a payment gets a refund back without setting anything up.

  The refund id is `"re_test_" <> (idempotency_key || payment_intent_id)`, so a
  test can read the key a caller used from the id.

  A test that needs to control Stripe's answer - to assert the request or to
  return an error - switches to the Mox mock with `use_mock!/0`:

      setup do
        Ysc.TestStripeRefund.use_mock!()
      end

      test "..." do
        expect(Stripe.RefundMock, :create, fn params, opts -> ... end)
      end
  """

  @behaviour Stripe.RefundBehaviour

  @impl true
  def create(params), do: create(params, [])

  @impl true
  def create(params, opts) do
    key = Keyword.get(opts, :idempotency_key) || payment_intent_id(params)

    {:ok, %Stripe.Refund{id: "re_test_#{key}"}}
  end

  @doc """
  Routes `Ysc.Refunds` to `Stripe.RefundMock` for the current test, restoring
  the stub afterwards. The setting is process-global, so only use it from a
  test module that is not `async: true`.
  """
  def use_mock! do
    previous = Application.get_env(:ysc, :stripe_refund_module)
    Application.put_env(:ysc, :stripe_refund_module, Stripe.RefundMock)

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:ysc, :stripe_refund_module, previous)
    end)

    :ok
  end

  defp payment_intent_id(%{metadata: %{payment_intent_id: id}}), do: id
  defp payment_intent_id(_params), do: nil
end
