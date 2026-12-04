defmodule YscWeb.WaiverInvitationsComponent do
  @moduledoc """
  Member-facing panel on the booking receipt: send each adult guest a private
  link to sign the property waiver on their own phone before arrival.

  The member enters each guest's own email and/or mobile number and sees who has
  signed. The member never sees or handles a link: the delivery worker mints
  the token and sends it straight to the guest, which is what keeps signing
  personal. Each adult signs for themselves; a parent/guardian additionally
  names their children on the signing page.
  """
  use YscWeb, :live_component

  alias Ysc.Bookings.{WaiverComms, WaiverInvitation, WaiverInvitations}

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:errors, fn -> %{} end)
      |> assign_new(:notice, fn -> nil end)
      |> subscribe()
      |> load()

    {:ok, socket}
  end

  # Delivery and signing happen in other processes (the delivery worker, the
  # guest's phone). The parent LiveView relays these notifications back as an
  # update to this component (`refresh`), so the panel never goes stale.
  defp subscribe(socket) do
    booking_id = socket.assigns.booking.id

    if connected?(socket) and socket.assigns[:subscribed_to] != booking_id do
      WaiverInvitations.subscribe(booking_id)
      assign(socket, :subscribed_to, booking_id)
    else
      socket
    end
  end

  defp load(socket) do
    booking = socket.assigns.booking
    invitations = WaiverInvitations.list_for_booking(booking.id)
    live = Enum.reject(invitations, & &1.revoked_at)

    invited_names =
      live |> Enum.map(&String.downcase(&1.full_name)) |> MapSet.new()

    suggestions =
      (booking.booking_guests || [])
      |> Enum.reject(&(&1.is_child or &1.is_booking_user))
      |> Enum.sort_by(& &1.order_index)
      |> Enum.map(
        &%{key: &1.id, name: String.trim("#{&1.first_name} #{&1.last_name}")}
      )
      |> Enum.reject(&MapSet.member?(invited_names, String.downcase(&1.name)))

    socket
    |> assign(:invitations, live)
    |> assign(:suggestions, suggestions)
    |> assign(:member_invited?, Enum.any?(live, &(&1.role == "member")))
  end

  @doc "Whether this panel should show for the booking and viewer."
  def visible?(booking, user) do
    WaiverComms.enabled?() and user != nil and booking.user_id == user.id and
      booking.status == :complete and
      Date.compare(
        booking.checkout_date,
        DateTime.now!("America/Los_Angeles") |> DateTime.to_date()
      ) ==
        :gt
  end

  # ── Events (all re-check ownership: never trust the client) ────────────────

  @impl true
  def handle_event("invite", %{"invite" => params}, socket) do
    if authorize(socket) == :ok do
      case WaiverInvitations.invite(socket.assigns.booking, params) do
        {:ok, invitation} ->
          {:noreply,
           socket
           |> assign(:errors, %{})
           |> assign(:notice, "Link sent to #{invitation.full_name}.")
           |> load()}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, assign(socket, errors: errors(changeset), notice: nil)}

        {:error, reason} ->
          {:noreply,
           assign(socket, errors: %{base: reason_message(reason)}, notice: nil)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("invite_self", _params, socket) do
    with :ok <- authorize(socket),
         {:ok, _} <- WaiverInvitations.invite_member(socket.assigns.booking) do
      {:noreply,
       socket
       |> assign(errors: %{}, notice: "We emailed you your link.")
       |> load()}
    else
      {:error, reason} when is_atom(reason) ->
        {:noreply, assign(socket, errors: %{base: reason_message(reason)})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("resend", %{"id" => id}, socket) do
    with :ok <- authorize(socket),
         %WaiverInvitation{} = invitation <- own_invitation(socket, id) do
      case WaiverInvitations.resend(invitation) do
        {:ok, _job} ->
          {:noreply,
           socket
           |> assign(
             errors: %{},
             notice: "Link re-sent to #{invitation.full_name}."
           )
           |> load()}

        {:error, :too_soon} ->
          {:noreply,
           assign(socket,
             errors: %{
               base:
                 "That link was just sent. Wait a few minutes before sending it again."
             }
           )}

        {:error, _} ->
          {:noreply,
           assign(socket, errors: %{base: "That invitation can't be re-sent."})}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    with :ok <- authorize(socket),
         %WaiverInvitation{} = invitation <- own_invitation(socket, id) do
      WaiverInvitations.revoke(invitation)
      {:noreply, socket |> assign(errors: %{}, notice: nil) |> load()}
    else
      _ -> {:noreply, socket}
    end
  end

  defp authorize(socket) do
    if visible?(socket.assigns.booking, socket.assigns.current_user),
      do: :ok,
      else: :error
  end

  defp own_invitation(socket, id) do
    case WaiverInvitations.get(id) do
      %WaiverInvitation{booking_id: booking_id} = invitation
      when booking_id == socket.assigns.booking.id ->
        invitation

      _ ->
        nil
    end
  end

  defp errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, _opts} -> msg end)
    |> Map.new(fn {field, msgs} ->
      {field, "#{field_label(field)} #{Enum.join(msgs, ", ")}"}
    end)
  end

  defp field_label(:full_name), do: "Name"
  defp field_label(:email), do: "Email"
  defp field_label(:phone), do: "Mobile number"
  defp field_label(other), do: other |> to_string() |> String.capitalize()

  defp reason_message(:comms_disabled),
    do: "Waiver links aren't available yet."

  defp reason_message(:booking_ended), do: "This stay is over."

  defp reason_message(:booking_not_confirmed),
    do: "This booking is not confirmed."

  defp reason_message(_), do: "Something went wrong. Please try again."

  # ── Render ──────────────────────────────────────────────────────────────────

  @impl true
  def render(assigns) do
    ~H"""
    <section id="waiver-invitations" class="space-y-4">
      <div>
        <h2 class="text-lg type-subhead text-zinc-900">
          Waivers before you arrive
        </h2>
        <p class="text-sm text-zinc-600 mt-1">
          Every adult signs the property waiver for themselves. Send each guest a private link to read
          and sign on their phone; it works once and expires. A parent or legal guardian can also sign for the
          children on that page. Anyone who hasn't signed can still sign on the kiosk when they arrive.
        </p>
      </div>

      <p :if={@notice} id="waiver-invitations-notice" class="text-sm text-green-700">
        {@notice}
      </p>
      <p
        :if={@errors[:base]}
        id="waiver-invitations-error"
        class="text-sm text-red-700"
      >
        {@errors[:base]}
      </p>

      <div class="divide-y divide-zinc-200 border border-zinc-200 rounded-xl bg-white overflow-hidden">
        <div
          :if={!@member_invited?}
          class="flex items-center justify-between gap-3 px-5 py-4"
        >
          <div class="text-sm">
            <p class="font-semibold text-zinc-900">You</p>
            <p class="text-zinc-600">Get your own link by email.</p>
          </div>
          <button
            id="waiver-invite-self"
            type="button"
            phx-click="invite_self"
            phx-target={@myself}
            class="text-sm font-semibold text-blue-600 hover:underline"
          >
            Email me my link
          </button>
        </div>

        <div
          :for={invitation <- @invitations}
          id={"waiver-invitation-#{invitation.id}"}
          class="flex items-center justify-between gap-3 px-5 py-4"
        >
          <div class="min-w-0 text-sm">
            <p class="font-semibold text-zinc-900 truncate">
              {invitation.full_name}
              <span
                :if={invitation.role == "member"}
                class="text-xs font-normal text-zinc-500"
              >(you)</span>
            </p>
            <p class="text-zinc-500 truncate">{contact_summary(invitation)}</p>
          </div>
          <div class="flex items-center gap-3 shrink-0">
            <span class={[
              "text-xs font-medium px-2 py-1 rounded-sm",
              status_class(status(invitation))
            ]}>
              {status_label(status(invitation))}
            </span>
            <button
              :if={status(invitation) in [:sent, :expired, :pending]}
              id={"waiver-resend-#{invitation.id}"}
              type="button"
              phx-click="resend"
              phx-value-id={invitation.id}
              phx-target={@myself}
              class="text-sm text-blue-600 hover:underline"
            >
              Resend
            </button>
            <button
              :if={status(invitation) in [:sent, :expired, :pending]}
              id={"waiver-revoke-#{invitation.id}"}
              type="button"
              phx-click="revoke"
              phx-value-id={invitation.id}
              phx-target={@myself}
              data-confirm="Cancel this link? They will need a new one."
              class="text-sm text-zinc-500 hover:underline"
            >
              Cancel
            </button>
          </div>
        </div>
      </div>

      <.form
        :for={suggestion <- @suggestions}
        for={%{}}
        as={:invite}
        id={"waiver-invite-form-#{suggestion.key}"}
        phx-submit="invite"
        phx-target={@myself}
        class="rounded-xl border border-zinc-200 bg-white p-4 space-y-2"
      >
        <p class="text-sm font-semibold text-zinc-900">{suggestion.name}</p>
        <input type="hidden" name="invite[full_name]" value={suggestion.name} />
        <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
          <.input
            type="email"
            id={"waiver-email-#{suggestion.key}"}
            name="invite[email]"
            value=""
            placeholder="Their email"
          />
          <.input
            type="tel"
            id={"waiver-phone-#{suggestion.key}"}
            name="invite[phone]"
            value=""
            placeholder="Their mobile (optional)"
          />
        </div>
        <.button
          type="submit"
          phx-disable-with="Sending..."
          class="w-full sm:w-auto"
        >
          Send {suggestion.name} their link
        </.button>
      </.form>

      <.form
        for={%{}}
        as={:invite}
        id="waiver-invite-form"
        phx-submit="invite"
        phx-target={@myself}
        class="rounded-xl border border-dashed border-zinc-300 bg-white p-4 space-y-2"
      >
        <p class="text-sm font-semibold text-zinc-900">Add another adult</p>
        <.input
          type="text"
          id="waiver-invite-name"
          name="invite[full_name]"
          value=""
          placeholder="Their full name"
        />
        <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
          <.input
            type="email"
            id="waiver-invite-email"
            name="invite[email]"
            value=""
            placeholder="Their email"
          />
          <.input
            type="tel"
            id="waiver-invite-phone"
            name="invite[phone]"
            value=""
            placeholder="Their mobile (optional)"
          />
        </div>
        <p
          :for={{field, message} <- @errors}
          :if={field != :base}
          class="text-sm text-red-700"
        >
          {message}
        </p>
        <.button
          type="submit"
          phx-disable-with="Sending..."
          class="w-full sm:w-auto"
        >
          Send link
        </.button>
        <p class="text-xs text-zinc-500">
          Use the guest's own email or mobile number, not yours. We text a one-time link; message and data rates may apply.
        </p>
      </.form>
    </section>
    """
  end

  defp status(invitation), do: WaiverInvitations.status(invitation)

  defp status_label(:signed), do: "Signed"
  defp status_label(:sent), do: "Link sent"
  defp status_label(:pending), do: "Sending…"
  defp status_label(:expired), do: "Link expired"
  defp status_label(:revoked), do: "Cancelled"

  defp status_class(:signed), do: "bg-green-100 text-green-800"
  defp status_class(:expired), do: "bg-amber-100 text-amber-800"
  defp status_class(_), do: "bg-blue-100 text-blue-800"

  defp contact_summary(invitation) do
    [mask_email(invitation.email), mask_phone(invitation.phone)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp mask_email(nil), do: nil

  defp mask_email(email) do
    case String.split(email, "@", parts: 2) do
      [local, domain] -> String.first(local) <> "***@" <> domain
      _ -> email
    end
  end

  defp mask_phone(nil), do: nil

  defp mask_phone(phone),
    do:
      "•••" <>
        String.slice(
          WaiverInvitation.normalize_phone(phone) || phone,
          -4..-1//1
        )
end
