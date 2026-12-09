defmodule YscWeb.Emails.DonationThankYou do
  @moduledoc """
  Thank-you email for a completed donation.

  Sent once per donation (Stripe Payment Link), to a member or to a donor with
  no YSC account. It is a transactional receipt: the amount and date, and a
  warm thank-you. When the donation is a large enough gift to the Tahoe
  Kitchen Fund, the thank-you includes an engraved tile for the sauna wall and
  the same email carries the donor's private link to design it (see
  `Ysc.SaunaTiles`).
  """
  use MjmlEEx,
    mjml_template: "templates/donation_thank_you.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  import YscWeb.Emails.Helpers, only: [format_date: 1]

  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.TileOrder

  @default_name "friend"

  def get_template_name(), do: "donation_thank_you"

  def get_subject(), do: "Thank you for your donation to YSC"

  @doc """
  Template assigns.

  `donor` is `%{name: ..., email: ...}` (either may be nil); `tile_order` is
  the donor's `Ysc.SaunaTiles.TileOrder` or `nil` for donations below the
  tile minimum.
  """
  def prepare_email_data(payment, donor, tile_order \\ nil) do
    %{
      first_name: first_name(donor),
      amount: Money.to_string!(payment.amount),
      donation_date: format_date(payment.payment_date),
      tile_url: tile_order && SaunaTiles.design_url(tile_order),
      tile_clip_art: match?(%TileOrder{tile_tier: :clip_art}, tile_order)
    }
  end

  defp first_name(%{name: name}) when is_binary(name) do
    case name |> String.trim() |> String.split(~r/\s+/, parts: 2) do
      [first, _] when first != "" -> first
      [first] when first != "" -> first
      _ -> @default_name
    end
  end

  defp first_name(_), do: @default_name
end
