defmodule YscWeb.WaiverSignLive do
  @moduledoc """
  Public, mobile-first page where one person signs the property waiver before
  arrival. Route: `/waivers/sign/:token`.

  The token (emailed/texted to that person by `WaiverInvitationWorker`) is the
  only credential: it is hashed to find the invitation, expires, and works
  once. The page shows the exact document the kiosk shows
  (`Ysc.Bookings.WaiverDocument`) with the same clickwrap rules:

    * the waiver is displayed inline and must be scrolled to the end
    * explicit consent to sign electronically (with a paper-book alternative)
    * a **separate** acknowledgment of the liability release
    * the signer's typed full name and a drawn signature (vector strokes)
    * guardians name each child they sign for; nobody signs for another adult

  Signing writes `CheckInSignature` rows through
  `Ysc.Bookings.WaiverInvitations.sign/3`.
  """
  use YscWeb, :live_view

  alias Ysc.Bookings.{PropertyDisplay, WaiverDocument, WaiverInvitations}
  alias YscWeb.WaiverMarkdown

  @impl true
  def mount(%{"token" => token}, session, socket) do
    socket =
      socket
      |> assign(:page_title, "Sign the cabin waiver")
      |> assign(:token, token)
      |> assign(:client_ip, client_ip(socket, session))
      |> assign(:user_agent, user_agent(socket))

    # Private token page: skip the invitation/booking/user load on the dead
    # render (email crawlers, link previews) and paint a shell first.
    if connected?(socket) do
      {:ok, load_invitation(socket, token)}
    else
      {:ok, assign(socket, :state, :loading)}
    end
  end

  defp load_invitation(socket, token) do
    case WaiverInvitations.fetch_by_token(token) do
      {:ok, invitation} -> init_form(socket, invitation)
      {:error, reason} -> assign(socket, :state, {:unavailable, reason})
    end
  end

  defp init_form(socket, invitation) do
    booking = invitation.booking
    waiver = WaiverDocument.build(booking.property)

    socket
    |> assign(:state, :form)
    |> assign(:invitation, invitation)
    |> assign(:booking, booking)
    |> assign(:waiver, waiver)
    |> assign(:read?, false)
    |> assign(:strokes, [])
    |> assign(:sig_width, nil)
    |> assign(:sig_height, nil)
    |> assign(:error, nil)
    |> assign(:guardian?, false)
    |> assign(:children, child_slots(booking))
    |> assign(:values, %{
      "full_name" => "",
      "consent_electronic" => "false",
      "liability_release_acknowledged" => "false",
      "receipt" => "false",
      "guardian" => "false",
      "minors" => %{}
    })
    |> assign_form()
  end

  # One slot per child on the booking: named children prefilled, the rest blank.
  defp child_slots(booking) do
    named =
      (booking.booking_guests || [])
      |> Enum.filter(& &1.is_child)
      |> Enum.sort_by(& &1.order_index)
      |> Enum.map(&%{first_name: &1.first_name, last_name: &1.last_name})

    blanks =
      List.duplicate(
        %{first_name: "", last_name: ""},
        max((booking.children_count || 0) - length(named), 0)
      )

    Enum.with_index(named ++ blanks, fn child, index ->
      Map.put(child, :index, index)
    end)
  end

  defp assign_form(socket),
    do: assign(socket, :form, to_form(socket.assigns.values, as: :sign))

  # ── Events ──────────────────────────────────────────────────────────────────

  @impl true
  def handle_event("waiver_read", _params, socket),
    do: {:noreply, assign(socket, :read?, true)}

  def handle_event(
        "signature",
        %{"strokes" => strokes, "width" => w, "height" => h},
        socket
      )
      when is_list(strokes) do
    {:noreply,
     socket
     |> assign(strokes: strokes, sig_width: w, sig_height: h)
     |> assign(:error, nil)}
  end

  def handle_event("validate", %{"sign" => params}, socket) do
    {:noreply, socket |> merge_values(params) |> assign_form()}
  end

  def handle_event("use_paper", _params, socket),
    do: {:noreply, assign(socket, :state, :paper)}

  # The signature pad remounts empty when the form comes back, so the stored
  # strokes must go too: otherwise the submit button stays enabled over a blank
  # pad and a stale signature gets submitted.
  def handle_event("back_to_form", _params, socket) do
    {:noreply,
     socket
     |> assign(:state, :form)
     |> assign(strokes: [], sig_width: nil, sig_height: nil)}
  end

  def handle_event("sign", %{"sign" => params}, socket) do
    socket = merge_values(socket, params)

    if can_sign?(socket.assigns) do
      attrs = sign_params(socket.assigns)

      meta = %{
        ip: socket.assigns.client_ip,
        user_agent: socket.assigns.user_agent
      }

      case WaiverInvitations.sign(socket.assigns.token, attrs, meta) do
        {:ok, %{signatures: signatures}} ->
          {:noreply,
           socket
           |> assign(:state, {:done, hd(signatures)})
           |> assign(:error, nil)}

        {:error, reason} ->
          {:noreply, handle_sign_error(socket, reason)}
      end
    else
      {:noreply,
       assign(
         socket,
         :error,
         "Please scroll to the end of the waiver, check both boxes, type your full name and draw your signature."
       )}
    end
  end

  defp handle_sign_error(socket, reason)
       when reason in [
              :consumed,
              :expired,
              :revoked,
              :invalid,
              :booking_cancelled
            ],
       do: assign(socket, :state, {:unavailable, reason})

  defp handle_sign_error(socket, :waiver_changed) do
    # The rules changed while the page was open: show the new text, require a re-read.
    waiver = WaiverDocument.build(socket.assigns.booking.property)

    socket
    |> assign(:waiver, waiver)
    |> assign(:read?, false)
    |> assign(
      :error,
      "The waiver was just updated. Please read the new version to the end, then sign again."
    )
  end

  defp handle_sign_error(socket, {:invalid, message}),
    do: assign(socket, :error, message)

  defp handle_sign_error(socket, %Ecto.Changeset{} = changeset) do
    message =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
        Enum.reduce(opts, msg, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
      |> Enum.map_join(" ", fn {field, msgs} ->
        "#{field |> to_string() |> String.replace("_", " ") |> String.capitalize()} #{Enum.join(msgs, ", ")}."
      end)

    assign(socket, :error, message)
  end

  defp handle_sign_error(socket, _other),
    do:
      assign(
        socket,
        :error,
        "We could not save your signature. Please try again."
      )

  defp merge_values(socket, params) do
    values =
      Map.merge(
        socket.assigns.values,
        Map.take(params, ~w(full_name consent_electronic
        liability_release_acknowledged receipt guardian))
      )

    values =
      if Map.has_key?(params, "minors"),
        do: Map.put(values, "minors", params["minors"]),
        else: values

    socket
    |> assign(:values, values)
    |> assign(:guardian?, values["guardian"] == "true")
  end

  defp sign_params(assigns) do
    values = assigns.values

    minors =
      if assigns.guardian? do
        values["minors"]
        |> Map.values()
        |> Enum.filter(&(&1["covered"] == "true"))
        |> Enum.map(&Map.take(&1, ["first_name", "last_name"]))
      else
        []
      end

    %{
      "waiver_sha256" => assigns.waiver.sha256,
      "full_name" => values["full_name"],
      "consent_electronic" => values["consent_electronic"] == "true",
      "liability_release_acknowledged" =>
        values["liability_release_acknowledged"] == "true",
      "receipt" => values["receipt"] == "true",
      "signature_strokes" => assigns.strokes,
      "signature_width" => assigns.sig_width,
      "signature_height" => assigns.sig_height,
      "minors" => minors
    }
  end

  @doc false
  def can_sign?(assigns), do: missing_requirements(assigns) == []

  # What still stands between the signer and the submit button, in the order
  # they meet it on the page. Drives both `can_sign?/1` and the hint under the
  # button, so the two can never disagree.
  @doc false
  def missing_requirements(assigns) do
    values = assigns.values

    [
      {assigns.read?, "scroll to the end of the waiver"},
      {String.length(String.trim(values["full_name"])) >= 2,
       "type your full legal name"},
      {values["consent_electronic"] == "true",
       "check the electronic signing box"},
      {values["liability_release_acknowledged"] == "true",
       "check the release of liability box"},
      {not assigns.guardian? or guardian_children_ready?(values["minors"]),
       "check each child you sign for and fill in their names"},
      {assigns.strokes != [], "draw your signature"}
    ]
    |> Enum.reject(fn {done?, _} -> done? end)
    |> Enum.map(fn {_, todo} -> todo end)
  end

  # A guardian must check at least one child and name every checked child.
  defp guardian_children_ready?(minors) do
    ticked = minors |> Map.values() |> Enum.filter(&(&1["covered"] == "true"))

    ticked != [] and
      Enum.all?(
        ticked,
        &(String.trim(&1["first_name"] || "") != "" and
            String.trim(&1["last_name"] || "") != "")
      )
  end

  # ── Render ──────────────────────────────────────────────────────────────────

  @impl true
  def render(%{state: :loading} = assigns) do
    ~H"""
    <div
      id="waiver-sign-loading"
      class="max-w-xl mx-auto px-4 py-10"
      role="status"
      aria-live="polite"
    >
      <.page_masthead
        size={:compact}
        eyebrow="Cabin waiver"
        title="Read and sign before you arrive"
        subtitle="Loading the waiver…"
      />
    </div>
    """
  end

  def render(%{state: {:unavailable, reason}} = assigns) do
    assigns = assign(assigns, :message, unavailable_message(reason))

    ~H"""
    <div id="waiver-sign-page" class="max-w-xl mx-auto px-4 py-10">
      <.page_masthead
        size={:compact}
        eyebrow="Cabin waiver"
        title={@message.title}
        subtitle={@message.body}
      />
    </div>
    """
  end

  def render(%{state: :paper} = assigns) do
    ~H"""
    <div id="waiver-sign-page" class="max-w-xl mx-auto px-4 py-10">
      <.page_masthead
        size={:compact}
        eyebrow="Cabin waiver"
        title="Use the paper sign-in book"
        subtitle="That's fine. You do not have to sign electronically. When you arrive, sign the paper sign-in book at the cabin instead."
      />
      <button
        id="waiver-back-to-form"
        type="button"
        phx-click="back_to_form"
        class="text-blue-700 underline text-sm"
      >
        Actually, I'll sign on my phone
      </button>
    </div>
    """
  end

  def render(%{state: {:done, signature}} = assigns) do
    assigns = assign(assigns, :signature, signature)

    ~H"""
    <div id="waiver-sign-page" class="max-w-xl mx-auto px-4 py-10">
      <.page_masthead
        size={:compact}
        eyebrow="Cabin waiver"
        title="Thank you. You're signed."
        subtitle={"Signed by #{@signature.full_name} for #{PropertyDisplay.short_name(@booking.property)}."}
      />
      <div id="waiver-signed-next-steps" class="space-y-3 text-zinc-700">
        <p>
          Your waiver stays valid for {WaiverDocument.validity_months()} months, as long as the
          club does not change the rules or the release.
        </p>
        <p>
          At the cabin kiosk choose
          <strong>"Have you signed in here before?"</strong>
          and enter this name with the {if @invitation.email,
            do: "email address",
            else: "phone number"} this link was sent to,
          and you can skip reading it again.
        </p>
        <p :if={@signature.receipt_email}>
          A copy is on its way to {@signature.receipt_email}.
        </p>
        <p :if={@invitation.role == "adult_guest"} class="text-sm text-zinc-500">
          Each adult signs for themselves. Anyone else coming should use their own link.
        </p>
      </div>
    </div>
    """
  end

  def render(%{state: :form} = assigns) do
    assigns = assign(assigns, :missing, missing_requirements(assigns))

    ~H"""
    <div id="waiver-sign-page" class="max-w-2xl mx-auto px-4 py-8 space-y-6">
      <.page_masthead
        size={:compact}
        eyebrow="Cabin waiver"
        title="Read and sign before you arrive"
        subtitle={"#{PropertyDisplay.full_name(@booking.property)} · #{Calendar.strftime(@booking.checkin_date, "%b %-d")} – #{Calendar.strftime(@booking.checkout_date, "%b %-d, %Y")}"}
      />

      <p class="text-zinc-700">
        <%= if @invitation.role == "member" do %>
          Please read the property rules and liability release below, then sign.
        <% else %>
          {(@booking.user && @booking.user.first_name) || "A YSC member"} added you to this stay.
          Please read the property rules and liability release below, then sign <strong>for yourself</strong>. Nobody else can sign this for you.
        <% end %>
      </p>

      <section
        id="waiver-document"
        phx-hook="WaiverScrollGate"
        data-version={@waiver.version}
        data-sha256={@waiver.sha256}
        class="max-h-[60vh] overflow-y-auto rounded-xl border border-zinc-200 bg-white p-5 space-y-6 text-zinc-800 text-base leading-relaxed"
        tabindex="0"
        aria-label="Property rules and liability release"
      >
        <div :for={section <- @waiver.sections} id={"waiver-section-#{section.id}"}>
          <h2 class={[
            "type-subhead mb-2",
            section.kind == "release" && "text-red-900"
          ]}>
            {section.title}
          </h2>
          <div class={[
            "space-y-3",
            section.kind == "release" &&
              "rounded-lg border-2 border-red-300 bg-red-50 p-4"
          ]}>
            {WaiverMarkdown.to_html(section.body)}
          </div>
        </div>
        <p class="text-xs text-zinc-500">
          Waiver version {@waiver.version}. Reference {String.slice(
            @waiver.sha256,
            0,
            12
          )}.
        </p>
      </section>

      <p :if={!@read?} id="waiver-scroll-hint" class="text-sm text-amber-800">
        Scroll to the end of the waiver to continue.
      </p>

      <.form
        for={@form}
        id="waiver-sign-form"
        phx-change="validate"
        phx-submit="sign"
        class="space-y-5"
      >
        <.input
          field={@form[:full_name]}
          id="waiver-full-name"
          type="text"
          label="Your full legal name"
          placeholder={@invitation.full_name}
          autocomplete="name"
          disabled={!@read?}
        />

        <.input
          field={@form[:consent_electronic]}
          id="waiver-consent-electronic"
          type="checkbox"
          label="I have read the property rules and I agree to sign electronically. I understand my typed name and drawn signature are legally the same as a handwritten signature."
          disabled={!@read?}
        />

        <div class="rounded-lg border-2 border-red-300 bg-red-50 p-3">
          <.input
            field={@form[:liability_release_acknowledged]}
            id="waiver-release-ack"
            type="checkbox"
            label="I have read the RELEASE OF LIABILITY above and I understand I am giving up legal rights, including claims arising from the Club's ordinary negligence."
            disabled={!@read?}
          />
        </div>

        <div
          :if={@booking.children_count > 0}
          id="waiver-guardian"
          class="space-y-3"
        >
          <.input
            field={@form[:guardian]}
            id="waiver-guardian-toggle"
            type="checkbox"
            label="I am the parent or legal guardian of children on this booking and I am signing for them too."
            disabled={!@read?}
          />
          <div
            :if={@guardian?}
            class="space-y-3 rounded-lg border border-zinc-200 p-3"
          >
            <p class="text-sm text-zinc-600">
              Check the box for each child you are the parent or legal guardian of. You cannot sign for someone else's child.
            </p>
            <div
              :for={child <- @children}
              id={"waiver-child-#{child.index}"}
              class="space-y-2"
            >
              <.input
                type="checkbox"
                id={"waiver-child-#{child.index}-covered"}
                name={"sign[minors][#{child.index}][covered]"}
                value={minor_value(@values, child.index, "covered", "false")}
                label={"I sign for child #{child.index + 1}"}
              />
              <div class="grid grid-cols-2 gap-2">
                <.input
                  type="text"
                  id={"waiver-child-#{child.index}-first-name"}
                  name={"sign[minors][#{child.index}][first_name]"}
                  value={
                    minor_value(
                      @values,
                      child.index,
                      "first_name",
                      child.first_name
                    )
                  }
                  placeholder="First name"
                />
                <.input
                  type="text"
                  id={"waiver-child-#{child.index}-last-name"}
                  name={"sign[minors][#{child.index}][last_name]"}
                  value={
                    minor_value(@values, child.index, "last_name", child.last_name)
                  }
                  placeholder="Last name"
                />
              </div>
            </div>
          </div>
        </div>

        <div>
          <p class="text-sm font-medium text-zinc-800 mb-1">
            Sign with your finger
          </p>
          <div id="waiver-signature-pad" phx-hook="SignaturePad" phx-update="ignore">
            <canvas
              id="waiver-signature-canvas"
              class="w-full h-40 rounded-lg border-2 border-dashed border-zinc-300 bg-white touch-none"
              aria-label="Signature drawing area"
            ></canvas>
            <button
              type="button"
              data-clear
              class="mt-1 text-sm text-blue-700 underline"
            >
              Clear signature
            </button>
          </div>
        </div>

        <.input
          :if={@invitation.email}
          field={@form[:receipt]}
          id="waiver-receipt"
          type="checkbox"
          label={"Email me a copy of what I signed (to #{@invitation.email})"}
        />

        <.form_notice :if={@error} kind={:error} id="waiver-error">
          {@error}
        </.form_notice>

        <.button
          id="waiver-sign-button"
          type="submit"
          class="w-full py-3 text-lg"
          disabled={@missing != []}
          phx-disable-with="Signing..."
        >
          I Agree & Sign
        </.button>

        <p
          :if={@missing != []}
          id="waiver-missing"
          class="text-sm text-amber-800"
          aria-live="polite"
        >
          To continue: {Enum.join(@missing, ", ")}.
        </p>

        <p class="text-xs text-zinc-500">
          By tapping "I Agree & Sign" you consent to sign electronically. This is legally the same as
          signing on paper.
        </p>
      </.form>

      <div class="border-t border-zinc-200 pt-4 text-sm text-zinc-600">
        Prefer paper?
        <button
          id="waiver-use-paper"
          type="button"
          phx-click="use_paper"
          class="text-blue-700 underline"
        >
          Use the paper sign-in book at the cabin instead
        </button>
      </div>
    </div>
    """
  end

  defp minor_value(values, index, key, default) do
    get_in(values, ["minors", Integer.to_string(index), key]) || default
  end

  defp unavailable_message(:expired),
    do: %{
      title: "This link has expired",
      body:
        "Ask the member who added you to send a new link, or sign the paper sign-in book when you arrive."
    }

  defp unavailable_message(:consumed),
    do: %{
      title: "This waiver has already been signed",
      body:
        "Each link works once, and it has been used. If you did not sign, tell the member who added you so they can send a new link."
    }

  defp unavailable_message(:revoked),
    do: %{
      title: "This link is no longer active",
      body:
        "Ask the member who added you for a new link, or sign the paper book at the cabin."
    }

  defp unavailable_message(:booking_cancelled),
    do: %{
      title: "This stay is no longer active",
      body: "The booking this link belongs to was cancelled."
    }

  defp unavailable_message(_),
    do: %{
      title: "We can't find that link",
      body:
        "Check that you opened the whole link from your email or text, or sign the paper book at the cabin."
    }

  defp client_ip(socket, session) do
    socket
    |> YscWeb.ClientIP.from_socket(session)
    |> :inet.ntoa()
    |> to_string()
  rescue
    _ -> nil
  end

  defp user_agent(socket) do
    if connected?(socket), do: get_connect_info(socket, :user_agent)
  end
end
