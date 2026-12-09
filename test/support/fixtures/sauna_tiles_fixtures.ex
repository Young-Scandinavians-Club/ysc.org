defmodule Ysc.SaunaTilesFixtures do
  @moduledoc """
  Test helpers for sauna tile orders.
  """

  alias Ysc.Ledgers.Payment
  alias Ysc.Repo
  alias Ysc.SaunaTiles

  @doc """
  Inserts a completed donation payment and its tile order.

  Options: `:amount` (a `Money`, default $250), `:user` (the donating member),
  `:name` and `:email` (the donor's details).
  """
  def tile_order_fixture(opts \\ []) do
    amount = Keyword.get(opts, :amount, Money.new(:USD, 250))
    user = Keyword.get(opts, :user)

    {:ok, payment} =
      %Payment{}
      |> Payment.changeset(%{
        external_provider: :stripe,
        external_payment_id: "pi_fixture_#{System.unique_integer([:positive])}",
        amount: amount,
        status: :completed,
        payment_date: DateTime.utc_now() |> DateTime.truncate(:second),
        user_id: user && user.id
      })
      |> Repo.insert()

    {:ok, order} =
      SaunaTiles.ensure_order_for_donation(payment, %{
        user_id: user && user.id,
        name: Keyword.get(opts, :name, "Ada Lovelace"),
        email: Keyword.get(opts, :email, "ada@example.com")
      })

    %{order | payment: payment}
  end
end
