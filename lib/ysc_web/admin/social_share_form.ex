defmodule YscWeb.Admin.SocialShareForm do
  @moduledoc """
  Form behind `YscWeb.AdminSocialShareComponents.share_modal/1`: a checkbox and
  a caption per network.
  """

  alias Ysc.Social

  @doc "A form with nothing ticked and the suggested captions filled in."
  def new(subject, shares) do
    params =
      for {platform, default} <- Social.default_captions(subject),
          {key, value} <- [
            {platform, "false"},
            {"#{platform}_caption", caption(shares[platform], default)}
          ],
          into: %{} do
        {key, value}
      end

    to_form(params)
  end

  # A share that failed keeps the caption the person wrote for it.
  defp caption(nil, default), do: default
  defp caption(share, _default), do: share.caption

  def to_form(params, errors \\ []) do
    Phoenix.Component.to_form(params, as: "share", errors: errors)
  end

  # Captions of unticked networks aren't in the form, so keep what was typed.
  def merge(form, params) do
    form.params
    |> Map.reject(fn {key, _} -> String.starts_with?(key, "_unused_") end)
    |> Map.merge(params)
  end

  @doc "Map of platform to caption for the ticked networks."
  def chosen_captions(params) do
    for platform <- Social.platforms(),
        params[platform] == "true",
        into: %{} do
      {platform, params["#{platform}_caption"] || ""}
    end
  end
end
