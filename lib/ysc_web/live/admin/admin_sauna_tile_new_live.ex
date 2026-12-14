defmodule YscWeb.AdminSaunaTileNewLive do
  @moduledoc """
  Issue a thank-you tile by hand (`/admin/sauna-tiles/new`, full admin only,
  reached by URL).

  Tiles normally come from a single kitchen-fund donation of $200 or more. For
  a donor whose gifts only add up to the minimum, or to try out the editor, an
  admin issues one here:

    1. Look the donor up by email. The page shows their kitchen-fund donations
       and the combined total, so the admin can verify the total, plus any
       tiles already tied to them (with a Resend link button).
    2. Choose the tile type, optionally link one of their donations, and give a
       required note saying why (for example "top-up, total $225 across 2
       donations"). No single donation has to meet the minimum; the admin is
       the one checking.
    3. The order is created and the donor is emailed their private design link.

  Orders issued here are marked manual, with the note, in the Excel export.
  """
  use YscWeb, :admin_live_view

  on_mount {YscWeb.UserAuth, :ensure_full_admin}

  alias Ysc.Donations
  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.TileOrder

  @tiers [
    {"Text only", "text_only"},
    {"Text and clip art", "clip_art"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Issue a thank-you tile")
     |> assign(:active_page, :admin_settings)
     |> assign(:tiers, @tiers)
     |> assign(:lookup, nil)
     |> assign(:lookup_form, to_form(%{"email" => ""}, as: :lookup))
     |> assign(:created, nil)
     |> assign(:payment_id, "")
     |> assign_form(%{"tile_tier" => "clip_art"})}
  end

  @impl true
  def handle_event("lookup", %{"lookup" => %{"email" => email}}, socket) do
    lookup = SaunaTiles.lookup_donor(email)

    params = %{
      "donor_name" => donor_name(lookup),
      "donor_email" => lookup.email,
      "tile_tier" => tile_tier_for_total(lookup)
    }

    {:noreply,
     socket
     |> assign(:lookup, lookup)
     |> assign(:lookup_form, to_form(%{"email" => lookup.email}, as: :lookup))
     |> assign(:payment_id, "")
     |> assign(:created, nil)
     |> assign_form(params)}
  end

  def handle_event("validate", %{"tile" => params}, socket) do
    {:noreply,
     socket
     |> assign(:payment_id, params["payment_id"] || "")
     |> assign_form(params, :validate)}
  end

  def handle_event("issue", %{"tile" => params}, socket) do
    case SaunaTiles.issue_manual_order(socket.assigns.current_user, params) do
      {:ok, order} ->
        emailed? = Donations.send_design_link(order, :issued) == :ok

        {:noreply,
         socket
         |> assign(:created, %{order: order, emailed?: emailed?})
         |> assign(:payment_id, "")
         |> refresh_lookup(order)
         |> assign_form(%{
           "donor_name" => params["donor_name"],
           "donor_email" => params["donor_email"],
           "tile_tier" => params["tile_tier"]
         })}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:payment_id, params["payment_id"] || "")
         |> assign(
           :form,
           to_form(Map.put(changeset, :action, :validate), as: :tile)
         )}
    end
  end

  def handle_event("resend", %{"id" => id}, socket) do
    order =
      socket.assigns.lookup &&
        Enum.find(socket.assigns.lookup.orders, &(&1.id == id))

    cond do
      is_nil(order) ->
        {:noreply, socket}

      Donations.send_design_link(order, :resend) == :ok ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :info,
           "Design link sent to #{order.donor_email}.",
           title: "Thank-you tiles"
         )}

      true ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "This order has no email address to send to.",
           title: "Thank-you tiles"
         )}
    end
  end

  defp refresh_lookup(%{assigns: %{lookup: nil}} = socket, _order), do: socket

  defp refresh_lookup(socket, order) do
    email = order.donor_email || socket.assigns.lookup.email
    assign(socket, :lookup, SaunaTiles.lookup_donor(email))
  end

  defp assign_form(socket, params, action \\ nil) do
    changeset = TileOrder.admin_create_changeset(params)

    changeset =
      if action, do: Map.put(changeset, :action, action), else: changeset

    assign(socket, :form, to_form(changeset, as: :tile))
  end

  defp donor_name(%{user: %{first_name: first, last_name: last}}),
    do: String.trim("#{first} #{last}")

  defp donor_name(%{orders: [%{donor_name: name} | _]}) when is_binary(name),
    do: name

  defp donor_name(_), do: ""

  # Suggest the type the combined total would earn; the admin decides.
  defp tile_tier_for_total(%{total: total}) do
    case SaunaTiles.tile_tier_for_amount(total) do
      :text_only -> "text_only"
      _ -> "clip_art"
    end
  end

  defp donation_options(lookup) do
    taken = MapSet.new(lookup.orders, & &1.payment_id)

    options =
      for payment <- lookup.donations, not MapSet.member?(taken, payment.id) do
        {"#{format_date(payment)}: #{Money.to_string!(payment.amount)}",
         payment.id}
      end

    [{"Not linked to a donation", ""} | options]
  end

  defp format_date(%{payment_date: %DateTime{} = date}),
    do: Calendar.strftime(date, "%b %-d, %Y")

  defp format_date(_), do: "Date unknown"

  defp order_summary(order) do
    "#{if order.tile_tier == :clip_art, do: "Text + clip art", else: "Text only"}, " <>
      String.replace(to_string(order.status), "_", " ")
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
        Issue a thank-you tile
      </.admin_page_header>

      <div class="w-full max-w-(--breakpoint-md) space-y-6">
        <p class="text-sm text-zinc-600">
          Kitchen Fund donors of $200 get a text tile and $250 a clip art tile
          automatically. Use this for a donor whose gifts add up to the minimum
          (you check the total), or to try out the editor. The donor is emailed
          their private design link.
        </p>

        <.form
          for={@lookup_form}
          id="sauna-tile-lookup-form"
          phx-submit="lookup"
          class="bg-white shadow-sm rounded-lg p-4 flex flex-wrap items-end gap-3"
        >
          <div class="grow">
            <.input
              field={@lookup_form[:email]}
              type="email"
              label="Donor email"
              placeholder="donor@example.com"
            />
          </div>
          <.button type="submit" phx-disable-with="Looking up...">Look up</.button>
        </.form>

        <div
          :if={@lookup}
          id="sauna-tile-lookup"
          class="bg-white shadow-sm rounded-lg p-4 space-y-4"
        >
          <p class="text-sm text-zinc-800">
            <strong>{@lookup.email}</strong>
            <span :if={@lookup.user}>
              : member {@lookup.user.first_name} {@lookup.user.last_name}
            </span>
            <span :if={!@lookup.user}>: no account found</span>
          </p>

          <div>
            <h2 class="text-sm font-semibold text-zinc-800">
              Kitchen Fund donations
            </h2>
            <p
              :if={@lookup.donations == []}
              id="sauna-tile-no-donations"
              class="text-sm text-zinc-500"
            >
              No kitchen fund donations found for this email.
            </p>
            <ul
              id="sauna-tile-donations"
              class="mt-1 divide-y divide-zinc-100 text-sm"
            >
              <li
                :for={payment <- @lookup.donations}
                id={"sauna-tile-donation-#{payment.id}"}
                class="flex justify-between py-1"
              >
                <span>{format_date(payment)}</span>
                <span>{Money.to_string!(payment.amount)}</span>
              </li>
            </ul>
            <p
              id="sauna-tile-total"
              class="mt-2 text-sm font-semibold text-zinc-800"
            >
              Combined total: {Money.to_string!(@lookup.total)}
            </p>
          </div>

          <div :if={@lookup.orders != []}>
            <h2 class="text-sm font-semibold text-zinc-800">
              Tiles already issued
            </h2>
            <ul
              id="sauna-tile-existing"
              class="mt-1 divide-y divide-zinc-100 text-sm"
            >
              <li
                :for={order <- @lookup.orders}
                id={"sauna-tile-existing-#{order.id}"}
                class="flex items-center justify-between gap-3 py-1"
              >
                <span>
                  {order_summary(order)}
                  <span :if={order.source == :admin} class="text-zinc-500">
                    (manual: {order.admin_note})
                  </span>
                </span>
                <button
                  id={"sauna-tile-resend-#{order.id}"}
                  type="button"
                  phx-click="resend"
                  phx-value-id={order.id}
                  class="text-blue-700 hover:underline"
                >
                  Resend link
                </button>
              </li>
            </ul>
          </div>
        </div>

        <div
          :if={@created}
          id="sauna-tile-created"
          class="bg-white shadow-sm rounded-lg p-4 space-y-2"
        >
          <p class="text-sm text-zinc-800">
            Tile issued for <strong>{@created.order.donor_name}</strong>.
            <%= if @created.emailed? do %>
              The design link was emailed to {@created.order.donor_email}.
            <% else %>
              No email address, so nothing was sent. Design link:
            <% end %>
          </p>
          <p class="text-sm break-all">
            <a
              id="sauna-tile-created-link"
              href={SaunaTiles.design_url(@created.order)}
              target="_blank"
              rel="noopener"
              class="text-blue-700 hover:underline"
            >
              {SaunaTiles.design_url(@created.order)}
            </a>
          </p>
        </div>

        <.form
          for={@form}
          id="admin-sauna-tile-form"
          phx-change="validate"
          phx-submit="issue"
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
          <.input
            :if={@lookup}
            id="tile_payment_id"
            name="tile[payment_id]"
            type="select"
            label="Link to a donation (optional)"
            value={@payment_id}
            options={donation_options(@lookup)}
          />
          <.input
            field={@form[:admin_note]}
            type="textarea"
            label="Note (required)"
            placeholder="e.g. top-up, total $225 across 2 donations"
          />
          <.button type="submit" phx-disable-with="Issuing...">
            Issue tile and email link
          </.button>
        </.form>
      </div>
    </.side_menu>
    """
  end
end
