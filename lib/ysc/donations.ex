defmodule Ysc.Donations do
  @moduledoc """
  What happens when a donation is booked.

  Donations arrive as Stripe Payment Link checkouts, which
  `Ysc.Stripe.DonationPaymentLink` books into the ledger with
  `entity_type: :donation`. The donor need not have a YSC account (the club
  takes donations from non-members), so the donor's name and email come from
  the Checkout Session and `payment.user_id` may be nil.

  `donation_booked/2` runs in the same database transaction as the booking:

    1. creates the sauna tile order when the amount qualifies, and
    2. enqueues the thank-you email (with the tile design link when there is
       an order).

  It runs only for a newly booked payment, and the email job is keyed on the
  payment id, so Stripe webhook retries and replays send nothing twice.
  """

  require Ysc.Logging

  alias Ysc.Ledgers.Payment
  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.TileOrder
  alias YscWeb.Emails.DonationThankYou
  alias YscWeb.Emails.Notifier
  alias YscWeb.Emails.TileDesignLink

  @doc """
  Follow-up for a freshly booked donation. `donor` is
  `%{user_id: ..., name: ..., email: ...}`.

  Raises when the tile order or email job cannot be written, so the webhook
  transaction rolls back and Stripe retries it.
  """
  def donation_booked(%Payment{} = payment, donor) when is_map(donor) do
    tile_order =
      case SaunaTiles.ensure_order_for_donation(payment, donor) do
        {:ok, order} ->
          order

        :none ->
          nil

        {:error, reason} ->
          raise "Failed to create sauna tile order: #{inspect(reason)}"
      end

    send_thank_you(payment, donor, tile_order)
  end

  @doc """
  Emails the donor their tile design link (`YscWeb.Emails.TileDesignLink`),
  used when an admin issues or re-sends a tile.

  `:issued` is sent at most once per order. A re-send (`:resend`) is
  deduplicated within the same minute, so a double click sends one email while
  a later re-send goes out again.

  Returns `:ok`, or `{:error, :no_email}` when the order has no donor email.
  """
  def send_design_link(order, kind \\ :issued, now \\ DateTime.utc_now())

  def send_design_link(%TileOrder{donor_email: email} = order, kind, now)
      when is_binary(email) and email != "" and kind in [:issued, :resend] do
    case Notifier.schedule_email(
           email,
           design_link_idempotency_key(order, kind, now),
           TileDesignLink.get_subject(),
           TileDesignLink.get_template_name(),
           TileDesignLink.prepare_email_data(order),
           "",
           order.user_id
         ) do
      %Oban.Job{} ->
        :ok

      {:error, reason} ->
        raise "Failed to enqueue tile design link email: #{inspect(reason)}"
    end
  end

  def send_design_link(%TileOrder{}, _kind, _now), do: {:error, :no_email}

  @doc false
  def design_link_idempotency_key(%TileOrder{id: id}, :issued, _now),
    do: "tile_design_link_#{id}_issued"

  def design_link_idempotency_key(%TileOrder{id: id}, :resend, now),
    do: "tile_design_link_#{id}_resend_#{div(DateTime.to_unix(now), 60)}"

  @doc "Idempotency key of the thank-you email for a payment."
  def thank_you_idempotency_key(%Payment{id: id}),
    do: "donation_thank_you_#{id}"

  defp send_thank_you(payment, %{email: email} = donor, tile_order)
       when is_binary(email) and email != "" do
    case Notifier.schedule_email(
           email,
           thank_you_idempotency_key(payment),
           DonationThankYou.get_subject(),
           DonationThankYou.get_template_name(),
           DonationThankYou.prepare_email_data(payment, donor, tile_order),
           "",
           payment.user_id
         ) do
      %Oban.Job{} ->
        :ok

      {:error, reason} ->
        raise "Failed to enqueue donation thank-you email: #{inspect(reason)}"
    end
  end

  defp send_thank_you(payment, _donor, _tile_order) do
    Ysc.Logging.warning("Donation has no donor email; no thank-you sent",
      payment_id: payment.id
    )

    :ok
  end
end
