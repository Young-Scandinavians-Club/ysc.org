defmodule Ysc.SaunaTilesFixtures do
  @moduledoc """
  Test helpers for sauna tile orders.
  """

  alias Ysc.Ledgers.LedgerAccount
  alias Ysc.Ledgers.LedgerEntry
  alias Ysc.Ledgers.Payment
  alias Ysc.Repo
  alias Ysc.SaunaTiles

  @doc """
  Inserts a completed donation payment (no tile order).

  Options: `:amount` (a `Money`, default $250), `:user` (the donating member),
  `:fund` (the income account, default "Tahoe Kitchen Fund", the fund that
  earns tiles) and `:email` + `:name`, which are written into a ledger entry
  the way booking a Payment Link donation does, so a donor without an account
  can be found by email.
  """
  def donation_fixture(opts \\ []) do
    amount = Keyword.get(opts, :amount, Money.new(:USD, 250))
    user = Keyword.get(opts, :user)
    fund = Keyword.get(opts, :fund, "Tahoe Kitchen Fund")

    {:ok, payment} =
      %Payment{}
      |> Payment.changeset(%{
        external_provider: :stripe,
        external_payment_id: "pi_fixture_#{System.unique_integer([:positive])}",
        amount: amount,
        status: :completed,
        payment_date: DateTime.utc_now() |> DateTime.truncate(:second),
        user_id: user && user.id,
        metadata: %{"quickbooks_income_account" => fund}
      })
      |> Repo.insert()

    if email = Keyword.get(opts, :email) do
      name = Keyword.get(opts, :name, "Donor")

      insert_ledger_entry(
        payment,
        "Stripe payment link donation | #{fund} | from #{name} <#{email}>"
      )
    end

    payment
  end

  @doc """
  Inserts a completed donation payment and its tile order.

  Takes the options of `donation_fixture/1`; `:name` and `:email` also set the
  order's donor details (defaults "Ada Lovelace" / "ada@example.com").
  """
  def tile_order_fixture(opts \\ []) do
    user = Keyword.get(opts, :user)
    name = Keyword.get(opts, :name, "Ada Lovelace")
    email = Keyword.get(opts, :email, "ada@example.com")
    payment = donation_fixture(opts)

    {:ok, order} =
      SaunaTiles.ensure_order_for_donation(payment, %{
        user_id: user && user.id,
        name: name,
        email: email
      })

    %{order | payment: payment}
  end

  defp insert_ledger_entry(payment, description) do
    Ysc.Ledgers.ensure_basic_accounts()
    account = Repo.get_by!(LedgerAccount, name: "stripe_account")

    %LedgerEntry{}
    |> LedgerEntry.changeset(%{
      account_id: account.id,
      payment_id: payment.id,
      related_entity_type: :donation,
      description: "Revenue from donation: " <> description,
      amount: payment.amount,
      debit_credit: :credit
    })
    |> Repo.insert!()
  end
end
