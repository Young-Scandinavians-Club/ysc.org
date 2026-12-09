defmodule YscWeb.Emails.TileDesignLink do
  @moduledoc """
  Sends a donor the private link to design their engraved thank-you tile.

  Used when an admin issues a tile by hand (a donor whose gifts add up to the
  minimum) and when an admin re-sends the link. Donors who qualify with a
  single donation get the link inside `YscWeb.Emails.DonationThankYou`
  instead.
  """
  use MjmlEEx,
    mjml_template: "templates/tile_design_link.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.TileOrder

  @default_name "friend"

  def get_template_name(), do: "tile_design_link"

  def get_subject(), do: "Design your YSC thank-you tile"

  @doc "Template assigns for a tile order."
  def prepare_email_data(%TileOrder{} = order) do
    %{
      first_name: first_name(order.donor_name),
      tile_url: SaunaTiles.design_url(order),
      tile_clip_art: order.tile_tier == :clip_art
    }
  end

  defp first_name(name) when is_binary(name) do
    case name |> String.trim() |> String.split(~r/\s+/, parts: 2) do
      [first | _] when first != "" -> first
      _ -> @default_name
    end
  end

  defp first_name(_), do: @default_name
end
