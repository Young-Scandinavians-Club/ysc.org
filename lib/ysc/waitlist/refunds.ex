defmodule Ysc.Waitlist.Refunds do
  @moduledoc """
  Paying back members whose ticket sold through the waitlist, and flagging
  refunds that don't go through.
  """

  import Ecto.Query

  require Ysc.Logging

  alias Ysc.Alerts.Discord
  alias Ysc.Events.Ticket
  alias Ysc.Ledgers.Refund
  alias Ysc.Repo
  alias Ysc.Tickets
  alias Ysc.Waitlist.Listing
  alias Ysc.Waitlist.RefundWorker

  @reason "Ticket sold through the waitlist"

  @doc """
  Sends the refund for a sold listing. The amount was fixed when it sold.
  """
  def issue(%Listing{status: "sold"} = listing) do
    ticket =
      Ticket
      |> Repo.get!(listing.ticket_id)
      |> Repo.preload(ticket_order: :payment)

    case refund(ticket.ticket_order.payment, listing) do
      {:ok, {%Refund{} = refund, _transaction, _entries}} ->
        mark_refunded(listing, refund.external_refund_id)

      {:ok, {:skipped_zero_amount, _, _}} ->
        mark_refunded(listing, nil)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp refund(nil, _listing), do: {:error, :no_stripe_payment}

  # Donations on the same order are not refunded.
  defp refund(payment, listing) do
    Tickets.refund_via_stripe(payment, listing.refund_amount, @reason,
      ticket_ids: [listing.ticket_id],
      donation_amount: Money.new(0, :USD),
      send_email: false
    )
  end

  defp mark_refunded(listing, external_refund_id) do
    listing
    |> Ecto.Changeset.change(
      refund_status: "refunded",
      refund_error: nil,
      external_refund_id: external_refund_id,
      refunded_at: DateTime.truncate(DateTime.utc_now(), :second)
    )
    |> Repo.update()
  end

  @doc "Records that a refund could not be sent, and alerts admins."
  def mark_failed(%Listing{} = listing, reason) do
    message = if is_binary(reason), do: reason, else: inspect(reason)

    {:ok, listing} =
      listing
      |> Ecto.Changeset.change(refund_status: "failed", refund_error: message)
      |> Repo.update()

    Ysc.Logging.error("Waitlist ticket refund failed",
      listing_id: listing.id,
      ticket_id: listing.ticket_id,
      error: message
    )

    alert(
      "A member's ticket was sold through the waitlist, but the refund did not go through. Open the event's Waitlist tab to see it.",
      listing.refund_amount,
      message
    )

    {:ok, listing}
  end

  @doc """
  Handles a refund that Stripe accepted and later failed to pay out. Alerts
  admins for any refund, and flags the listing when it was for the waitlist.
  """
  def handle_stripe_failure(external_refund_id, amount_cents, reason) do
    message = "Stripe could not complete the refund (#{reason || "no reason"})"

    case Repo.get_by(Listing, external_refund_id: external_refund_id) do
      %Listing{refund_status: "failed"} ->
        :ok

      %Listing{} = listing ->
        mark_failed(listing, message)
        :ok

      nil ->
        Ysc.Logging.error("Stripe refund failed",
          refund_id: external_refund_id,
          error: message
        )

        alert(
          "Stripe could not complete refund #{external_refund_id}. The customer has not received the money.",
          Ysc.MoneyHelper.cents_to_money(amount_cents || 0, :USD),
          message
        )

        :ok
    end
  end

  defp alert(description, amount, reason) do
    Discord.send_error(description,
      fields: [
        %{name: "Amount", value: Money.to_string!(amount), inline: true},
        %{name: "Reason", value: String.slice(reason, 0, 500), inline: false}
      ]
    )
  end

  @doc """
  Tries a failed refund again. Refused when Stripe already accepted the refund
  and failed it later: asking again returns that same refund, so it has to be
  settled in the Stripe dashboard.
  """
  def retry(listing_id) do
    case Repo.get(Listing, listing_id) do
      %Listing{refund_status: "failed", external_refund_id: nil} = listing ->
        listing
        |> Ecto.Changeset.change(refund_status: "pending", refund_error: nil)
        |> Repo.update!()

        {:ok, _job} = RefundWorker.enqueue(listing.id)
        :ok

      %Listing{refund_status: "failed"} ->
        {:error, :settle_in_stripe}

      _ ->
        {:error, :not_failed}
    end
  end

  @doc "Fees withheld on waitlist refunds, by the id of the original order."
  def withheld_by_order_id([]), do: %{}

  def withheld_by_order_id(order_ids) do
    order_ids
    |> withheld_query()
    |> Repo.all()
    |> Enum.reduce(%{}, fn {order_id, fee}, acc ->
      Map.update(acc, order_id, fee, &Money.add!(&1, fee))
    end)
  end

  defp withheld_query(order_ids) do
    from(l in Listing,
      join: t in assoc(l, :ticket),
      where: t.ticket_order_id in ^order_ids and l.refund_status == "refunded",
      select: {t.ticket_order_id, l.fee_withheld}
    )
  end

  @doc false
  def ci_query_explain_query do
    withheld_query([Ysc.Ci.QueryExplain.Fixtures.ulid()])
  end
end
