defmodule YscWeb.AdminSaunaTileNewLive do
  @moduledoc """
  Creates a sauna tile order for someone without a donation behind it, and
  hands back the private design link.

  Reached by URL only (`/admin/sauna-tiles/new`). The admin picks the tile
  type ($200 text-only or $250 clip art level), gets the link, and opens it to
  design the tile the same way a donor would. The order shows in the settings
  export as "Added by admin". Full admin only.
  """
  use YscWeb, :admin_live_view

  on_mount {YscWeb.UserAuth, :ensure_full_admin}

  alias Ysc.SaunaTiles

  @tiers [
    {"Text only (donation of $200+)", "text_only"},
    {"Text and clip art (donation of $250+)", "clip_art"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "New sauna tile")
     |> assign(:active_page, :admin_settings)
     |> assign(:tiers, @tiers)
     |> assign(:created, nil)
     |> assign_form(%{"tile_tier" => "clip_art"})}
  end

  @impl true
  def handle_event("validate", %{"tile" => params}, socket) do
    {:noreply, assign_form(socket, params, :validate)}
  end

  def handle_event("create", %{"tile" => params}, socket) do
    case SaunaTiles.create_admin_order(atomize(params)) do
      {:ok, order} ->
        {:noreply,
         socket
         |> assign(:created, order)
         |> assign_form(%{"tile_tier" => params["tile_tier"]})}

      {:error, changeset} ->
        {:noreply,
         assign(socket,
           form: to_form(Map.put(changeset, :action, :validate), as: :tile)
         )}
    end
  end

  defp atomize(params) do
    %{
      donor_name: params["donor_name"],
      donor_email: blank_to_nil(params["donor_email"]),
      tile_tier: params["tile_tier"]
    }
  end

  defp blank_to_nil(value) when is_binary(value) do
    if String.trim(value) == "", do: nil, else: value
  end

  defp blank_to_nil(_), do: nil

  defp assign_form(socket, params, action \\ nil) do
    changeset =
      params
      |> atomize()
      |> Map.put(:token, "preview")
      |> Ysc.SaunaTiles.TileOrder.admin_create_changeset()

    changeset =
      if action, do: Map.put(changeset, :action, action), else: changeset

    assign(socket, :form, to_form(changeset, as: :tile))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.side_menu
      active_page={@active_page}
      user={@current_user}
      role={@admin_role}
    >
      <.admin_page_header>
        New sauna tile
      </.admin_page_header>

      <div class="w-full max-w-(--breakpoint-md) space-y-6">
        <p class="text-sm text-zinc-600">
          Creates a tile for someone without a donation, and gives you their
          private design link. Open it to design the tile (or send it to them).
        </p>

        <div
          :if={@created}
          id="sauna-tile-created"
          class="bg-white shadow-sm rounded-lg p-4 space-y-3"
        >
          <p class="text-sm text-zinc-800">
            Tile created for <strong>{@created.donor_name}</strong>. Design link:
          </p>
          <p class="text-sm break-all">
            <a
              id="sauna-tile-created-link"
              href={SaunaTiles.design_url(@created)}
              target="_blank"
              rel="noopener"
              class="text-blue-700 hover:underline"
            >
              {SaunaTiles.design_url(@created)}
            </a>
          </p>
        </div>

        <.form
          for={@form}
          id="admin-sauna-tile-form"
          phx-change="validate"
          phx-submit="create"
          class="bg-white shadow-sm rounded-lg p-4 space-y-4"
        >
          <.input field={@form[:donor_name]} type="text" label="Name" />
          <.input field={@form[:donor_email]} type="email" label="Email (optional)" />
          <.input
            field={@form[:tile_tier]}
            type="select"
            label="Tile type"
            options={@tiers}
          />
          <.button type="submit" phx-disable-with="Creating...">
            Create tile
          </.button>
        </.form>
      </div>
    </.side_menu>
    """
  end
end
