defmodule YscWeb.UserRegistrationLive do
  alias Ecto.Changeset
  use YscWeb, :live_view

  alias Ysc.Accounts

  alias Ysc.Accounts.{
    FamilyInvites,
    FamilyMember,
    SignupApplication,
    User,
    UserDisplay
  }

  alias Ysc.RegistrationRateLimit
  alias YscWeb.AnalyticsTracker
  alias YscWeb.MembershipApplicationTelemetry, as: Telemetry
  alias YscWeb.Workers.CreateStripeCustomerWorker
  alias YscWeb.Workers.StuckApplicantCheckWorker

  require Ysc.Logging

  # Which wizard step shows each field. Errors on any other field are shown
  # on no step, so the applicant can't see them (telemetry tags them
  # `unmapped`).
  @step_0_registration_fields [:membership_type, :membership_eligibility]
  @step_1_user_fields [:email, :password, :first_name, :last_name]
  @step_1_registration_fields [
    :birth_date,
    :address,
    :city,
    :country,
    :postal_code,
    :base
  ]
  @step_2_registration_fields [
    :place_of_birth,
    :citizenship,
    :most_connected_nordic_country,
    :link_to_scandinavia,
    :lived_in_scandinavia,
    :spoken_languages,
    :agreed_to_bylaws
  ]

  def render(assigns) do
    ~H"""
    <div id="registration-wrapper" class="max-w-xl mx-auto py-4 px-4">
      <.home_logo_link id="registration-home-logo" class="w-full p-8" />
      <div class="w-full px-2">
        <.stepper
          active_step={@current_step}
          steps={["Eligibility", "About you", "Questions"]}
        />
      </div>

      <div id="registration-form" class="px-2 pt-8 pb-4">
        <div :if={@current_step === 0} id="step-0-header">
          <.header class="text-left">
            Apply for membership
            <:subtitle>
              Already a member?
              <.link
                navigate={~p"/users/log-in"}
                class="font-semibold text-blue-700 hover:underline"
              >
                Sign in
              </.link>
              to your account.
            </:subtitle>
          </.header>

          <p class="mt-2 mb-6 text-sm leading-6 text-zinc-600">
            We are excited to have you join us! The application is quick—we'll email you when the board has reviewed your application.
          </p>
        </div>

        <%!-- novalidate: the steps the applicant has left stay in the DOM but
             hidden, and a browser can't show its message on a hidden field,
             so a native validation failure there silently cancels the
             submit. The server validates every field and shows its errors
             on the right step instead. --%>
        <.form
          for={@form}
          id="registration_form"
          novalidate
          phx-hook="MembershipApplicationForm"
          phx-submit="save"
          phx-change="validate"
          phx-auto-recover="recover_wizard"
          phx-trigger-action={@trigger_submit}
          method="post"
        >
          <div class="space-y-4 min-h-112">
            <p class="text-right text-xs text-zinc-500">* Required fields</p>
            <.error :if={@check_errors}>
              Some required information is missing or incorrect. Check the highlighted fields on this page, then use
              <strong>Previous step</strong>
              to review earlier sections if needed.
            </.error>

            <div id="step-0-content" class={if @current_step !== 0, do: "hidden"}>
              <div class="pt-4 pb-8">
                <.icon name="hero-user" class="hidden" />
                <.icon name="hero-user-group" class="hidden" />
                <.inputs_for :let={rf} field={@form[:registration_form]}>
                  <fieldset class="mb-4">
                    <legend class="mb-4 text-sm font-semibold leading-6 text-zinc-800">
                      Who is applying for membership today?*
                    </legend>
                    <.radio_fieldset
                      field={rf[:membership_type]}
                      options={[
                        single: %{
                          option: "single",
                          subtitle: "Myself",
                          icon: "user",
                          footer:
                            YscWeb.MembershipPlanDisplay.price_per_year(:single)
                        },
                        family: %{
                          option: "family",
                          subtitle: "You, your partner, and children under 18",
                          icon: "user-group",
                          footer:
                            YscWeb.MembershipPlanDisplay.price_per_year(:family)
                        }
                      ]}
                      checked_value={rf.params["membership_type"]}
                    />
                  </fieldset>
                  <p
                    id="registration-no-charge-note"
                    class="mb-8 text-sm leading-6 text-zinc-600"
                  >
                    Applying is free. You're only charged if the board approves your application, and your membership starts once your dues are paid.
                  </p>

                  <.checkgroup
                    field={rf[:membership_eligibility]}
                    label="How do you qualify for membership? Check all that describe you — you only need to meet one to qualify.*"
                    options={SignupApplication.eligibility_options()}
                  />
                  <p class="text-sm leading-6 text-zinc-600 mt-4">
                    When we say Scandinavia or Scandinavian countries, we mean Denmark, Finland, Iceland, Norway, and Sweden.
                  </p>
                </.inputs_for>
              </div>
            </div>

            <div
              id="step-1-content"
              class={
                if @current_step !== 1,
                  do: "hidden",
                  else: "flex flex-col space-y-3 pb-8"
              }
            >
              <.header tag="h2" class="text-left">Account Information</.header>
              <.callout
                :if={@email_already_taken}
                type="warning"
                role="alert"
              >
                <:title>This email is already registered.</:title>
                <p class="text-amber-700">
                  If this is you, sign in to your account. Forgot your password? Use the link below.
                </p>
                <:actions>
                  <.link
                    navigate={~p"/users/log-in"}
                    class="inline-flex items-center rounded-md bg-amber-600 px-3 py-2 text-sm font-semibold text-white shadow-xs hover:bg-amber-500"
                  >
                    Sign in
                  </.link>
                  <.link
                    navigate={~p"/users/reset-password"}
                    class="inline-flex items-center rounded-md border border-amber-300 bg-white px-3 py-2 text-sm font-semibold text-amber-700 hover:bg-amber-50"
                  >
                    Forgot password
                  </.link>
                </:actions>
              </.callout>
              <.input
                field={@form[:email]}
                type="email"
                label="Email*"
                placeholder="you@example.com"
                autocomplete="email"
                required
              />
              <% reg_base_msgs = registration_form_base_messages(@form) %>
              <div
                :if={reg_base_msgs != []}
                id="registration-form-base-errors"
                role="alert"
                class="space-y-1"
              >
                <%= for msg <- reg_base_msgs do %>
                  <.error>{msg}</.error>
                <% end %>
              </div>
              <.header tag="h2" class="text-left pt-6">
                Personal Information
              </.header>
              <.input
                field={@form[:first_name]}
                label="First Name*"
                autocomplete="given-name"
                required
              />
              <.input
                field={@form[:last_name]}
                label="Last Name*"
                autocomplete="family-name"
                required
              />

              <.inputs_for :let={rf} field={@form[:registration_form]}>
                <.input
                  field={rf[:birth_date]}
                  label="Birth Date*"
                  type="date"
                  max={@today_max}
                  required
                />
                <.input field={rf[:occupation]} label="Occupation" />
              </.inputs_for>

              <div :if={@show_family_input} id="family-members" class="pt-4">
                <.header tag="h2" class="text-left pb-4">
                  Family
                  <:subtitle>
                    List your spouse or partner and children under 18 who will be included on this family membership.
                  </:subtitle>
                </.header>

                <div :if={!@trigger_submit}>
                  <.inputs_for :let={nested_f} field={@form[:family_members]}>
                    <div class="relative mb-2 last:mb-0 rounded-lg border border-zinc-200 p-3 pr-10">
                      <input
                        type="hidden"
                        name="user[family_members_order][]"
                        value={nested_f.index}
                      />
                      <%!-- Row 1: Type + First Name + Last Name --%>
                      <div class="grid grid-cols-2 gap-3 sm:grid-cols-[7.5rem_1fr_1fr]">
                        <div class="col-span-2 sm:col-span-1">
                          <.input
                            type="select"
                            options={[
                              "Spouse or partner": "spouse",
                              Child: "child"
                            ]}
                            field={nested_f[:type]}
                            label="Relationship"
                          />
                        </div>
                        <.input
                          type="text"
                          field={nested_f[:first_name]}
                          placeholder="First Name"
                          label="First Name"
                        />
                        <.input
                          type="text"
                          field={nested_f[:last_name]}
                          placeholder="Last Name"
                          label="Last Name"
                        />
                      </div>
                      <%!-- Row 2: Birth Date --%>
                      <div class="mt-3">
                        <.input
                          type="date-text"
                          field={nested_f[:birth_date]}
                          placeholder="Birth Date"
                          label="Birth Date"
                          max={@today_max}
                        />
                      </div>
                      <%!-- Delete button: always absolute top-right --%>
                      <label
                        class="absolute top-2.5 right-2.5 cursor-pointer"
                        aria-label="Remove this family member"
                      >
                        <input
                          type="checkbox"
                          name="user[family_members_delete][]"
                          value={nested_f.index}
                          class="hidden"
                        />
                        <.icon
                          name="hero-x-circle"
                          class="w-6 h-6 text-red-400 transition duration-150 hover:text-red-600 hover:scale-125 active:scale-95"
                        />
                      </label>
                    </div>
                  </.inputs_for>
                </div>

                <div class="w-full py-4">
                  <label class="w-full flex items-center justify-center gap-x-1.5 border border-dashed border-zinc-300 cursor-pointer rounded-sm hover:bg-zinc-50 py-2 px-3 transition duration-200 ease-in-out text-sm font-semibold leading-6 text-zinc-700 active:text-zinc-700/80">
                    <input
                      type="checkbox"
                      name="user[family_members_order][]"
                      class="hidden"
                    />
                    <.icon name="hero-plus-circle" class="w-5 h-5" />
                    Add Family Member
                  </label>
                </div>
              </div>

              <.inputs_for :let={rf} field={@form[:registration_form]}>
                <.header tag="h2" class="text-left pt-6">
                  Mailing Address
                </.header>
                <.input
                  field={rf[:address]}
                  label="Address*"
                  autocomplete="address-line1"
                  required
                />
                <.input
                  field={rf[:city]}
                  label="City*"
                  autocomplete="address-level2"
                  required
                />
                <.input
                  field={rf[:region]}
                  label="State/Province"
                  autocomplete="address-level1"
                />
                <.input
                  prompt="Select country/region"
                  type="country-select"
                  field={rf[:country]}
                  label="Country/Region*"
                  autocomplete="country"
                  required
                />
                <.input
                  field={rf[:postal_code]}
                  label="ZIP/Postal Code*"
                  autocomplete="postal-code"
                  required
                />
              </.inputs_for>
            </div>

            <div
              id="step-2-content"
              class={
                if @current_step !== 2,
                  do: "hidden",
                  else: "flex flex-col space-y-3 pb-8"
              }
            >
              <.header tag="h2" class="text-left">Additional Questions</.header>
              <.inputs_for :let={rf} field={@form[:registration_form]}>
                <.input
                  prompt="Select country"
                  type="country-select"
                  field={rf[:place_of_birth]}
                  label="Country of birth*"
                  required
                />
                <.input
                  prompt="Select country"
                  type="country-select"
                  field={rf[:citizenship]}
                  label="Citizenship*"
                  required
                />
                <.input
                  prompt="Select country"
                  field={rf[:most_connected_nordic_country]}
                  label="Which Scandinavian country do you feel most connected to?*"
                  type="select"
                  options={[
                    Sweden: "SE",
                    Norway: "NO",
                    Finland: "FI",
                    Iceland: "IS",
                    Denmark: "DK"
                  ]}
                  required
                />
                <div id="scandinavia-connection-questions" class="space-y-3">
                  <.header tag="h3" class="text-left pt-4">
                    Tell us about your connection to Scandinavia
                    <:subtitle>
                      Answer at least one of these three questions.
                    </:subtitle>
                  </.header>
                  <.input
                    field={rf[:link_to_scandinavia]}
                    label="Tell us about your connection to Scandinavia/the Nordics, such as citizenship, it being your birthplace, or family ties."
                    type="textarea"
                  />
                  <.input
                    field={rf[:lived_in_scandinavia]}
                    label="If you have lived in a Scandinavian country, where and for how long?"
                    type="textarea"
                  />
                  <.input
                    field={rf[:spoken_languages]}
                    label="Which Scandinavian languages do you speak, if any?"
                    type="textarea"
                  />
                </div>
                <div id="how-did-you-hear" class="pt-4">
                  <.input
                    field={rf[:hear_about_the_club]}
                    label="How did you hear about the Young Scandinavians Club (YSC)? (optional)"
                    type="textarea"
                  />
                  <p class="mt-1 text-sm text-zinc-500">
                    This does not count as one of the three connection questions above.
                  </p>
                </div>

                <% field = rf[:agreed_to_bylaws] %>
                <% checked =
                  Phoenix.HTML.Form.normalize_value("checkbox", field.value) %>
                <div class="pt-4">
                  <%!-- items-start + inline label text so the sentence wraps
                       on narrow screens instead of overflowing the form --%>
                  <div class="flex items-start gap-2">
                    <input type="hidden" name={field.name} value="false" />
                    <input
                      type="checkbox"
                      id={field.id}
                      name={field.name}
                      value="true"
                      checked={checked}
                      class="mt-0.5 rounded-sm border-zinc-300 text-blue-600 focus:ring-blue-400 w-5 h-5 shrink-0"
                    />
                    <label
                      for={field.id}
                      class="text-sm leading-6 text-zinc-600 cursor-pointer"
                    >
                      I have read and agree to the
                      <.link
                        navigate={~p"/bylaws"}
                        target="_blank"
                        rel="noopener noreferrer"
                        class="text-blue-600 hover:underline"
                      >
                        Young Scandinavians Club Bylaws<.icon
                          name="hero-arrow-top-right-on-square"
                          class="ml-1 w-4 h-4 -mt-0.5 align-middle"
                        />
                      </.link>
                    </label>
                  </div>
                  <.error :for={
                    msg <-
                      if(Phoenix.Component.used_input?(field),
                        do: Enum.map(field.errors, &translate_error(&1)),
                        else: []
                      )
                  }>
                    {msg}
                  </.error>
                </div>
              </.inputs_for>
            </div>

            <div
              id="registration-actions"
              class="sticky bottom-0 z-10 flex flex-row flex-wrap justify-between items-center gap-y-2 -mx-6 px-6 sm:mx-0 sm:px-0 py-3 bg-white border-t border-zinc-100 mt-2"
            >
              <p
                :if={@blocked_hint_fields != []}
                id="registration-blocked-hint"
                role="alert"
                class="basis-full flex gap-2 text-sm leading-6 text-rose-600"
              >
                <.icon
                  name="hero-exclamation-circle-mini"
                  class="mt-0.5 h-5 w-5 flex-none"
                />
                <span>{blocked_hint_text(@blocked_hint_fields)}</span>
              </p>
              <div>
                <div :if={@current_step > 0}>
                  <.button
                    id="registration-prev-step"
                    type="button"
                    variant="outline"
                    color="zinc"
                    phx-click="prev-step"
                    class="min-h-0! border-0! bg-transparent! shadow-none! hover:bg-zinc-100! text-zinc-800!"
                  >
                    <.icon name="hero-arrow-left-solid" class="w-4 h-4 shrink-0" />
                    Previous step
                  </.button>
                </div>
              </div>

              <div class={[@current_step > 1 && "flex-1 sm:flex-none ml-3"]}>
                <div :if={@current_step < 2} class="relative">
                  <% next_step_disabled? =
                    disable_next_button(
                      @current_step,
                      @step_0_invalid,
                      @step_1_invalid,
                      @step_2_invalid
                    ) %>
                  <.button
                    id="registration-next-step"
                    type="button"
                    phx-click="next-step"
                    disabled={next_step_disabled?}
                    aria-disabled={next_step_disabled?}
                  >
                    Next step
                    <.icon name="hero-arrow-right-solid" class="w-4 h-4 shrink-0" />
                  </.button>
                  <.blocked_click_catcher
                    :if={next_step_disabled?}
                    id="registration-next-step-blocked"
                  />
                </div>

                <div :if={@current_step > 1} class="relative w-full">
                  <.button
                    id="registration-submit"
                    phx-disable-with="Submitting application..."
                    class="w-full"
                    disabled={@step_2_invalid}
                    aria-disabled={@step_2_invalid}
                  >
                    Submit Application
                  </.button>
                  <.blocked_click_catcher
                    :if={@step_2_invalid}
                    id="registration-submit-blocked"
                  />
                </div>
              </div>
            </div>
          </div>
        </.form>
      </div>
    </div>
    """
  end

  # Disabled buttons swallow clicks, so a transparent layer over one tells
  # the server the applicant tried it (see the "blocked-click" event). Hidden
  # from assistive tech: the button underneath is still announced as disabled.
  attr :id, :string, required: true

  defp blocked_click_catcher(assigns) do
    ~H"""
    <div
      id={@id}
      phx-click="blocked-click"
      aria-hidden="true"
      class="absolute inset-0 cursor-not-allowed"
    >
    </div>
    """
  end

  def mount(params, session, socket) do
    browser_timezone = YscWeb.TimeZone.from_connect_params(socket)

    # Today in user's timezone for date input max (so "today" is correct for their locale)
    today_max =
      browser_timezone
      |> DateTime.now!()
      |> DateTime.to_date()
      |> Date.to_iso8601()

    # Check for family invite link (from logout-required flow)
    family_invite = get_family_invite_from_params(params)

    initial_attrs =
      if family_invite do
        %{
          "email" => family_invite.email,
          "registration_form" => %{"family_invite_id" => family_invite.id}
        }
      else
        %{}
      end

    changeset = Accounts.change_user_registration(%User{}, initial_attrs)

    socket =
      socket
      |> assign(:page_title, "Apply for Membership")
      |> assign(:family_invite, family_invite)
      |> assign(
        :meta_description,
        "Join the Young Scandinavians Club. Apply for membership and become part of our vibrant Scandinavian community in the Bay Area."
      )
      |> assign(:current_step, 0)
      |> assign(:step_0_invalid, false)
      |> assign(:step_1_invalid, false)
      |> assign(:step_2_invalid, false)
      |> assign(:blocked_hint_fields, [])
      |> assign(:show_family_input, false)
      |> assign(:browser_timezone, browser_timezone)
      |> assign(:today_max, today_max)
      |> assign(:remote_ip, YscWeb.ClientIP.from_socket(socket, session))
      |> assign(
        trigger_submit: false,
        check_errors: false,
        email_already_taken: false
      )
      |> assign_new(:started, fn -> DateTime.to_string(DateTime.utc_now()) end)
      |> assign_form(changeset)
      |> assign_funnel()

    if connected?(socket) do
      Telemetry.started(
        remount: remount?(socket),
        via_invite: not is_nil(family_invite)
      )

      Telemetry.step_reached(0)
    end

    {:ok, socket, temporary_assigns: [form: nil]}
  end

  # Per-session funnel state for telemetry and the stuck-applicant check.
  defp assign_funnel(socket) do
    assign(socket,
      session_id: Ecto.UUID.generate(),
      session_started_at: DateTime.utc_now(),
      max_step_reached: 0,
      analytics_steps: MapSet.new(),
      blocking_fields: [],
      submit_attempts: 0,
      submit_failures: 0,
      blocked_clicks: 0,
      rejected_fields: [],
      last_outcome: nil,
      applicant_email: nil,
      membership_type: nil,
      stuck_check_state: nil,
      application_created?: false
    )
  end

  # LiveView counts mounts in the connect params; more than one means the
  # socket reconnected (deploy, network drop) and this is not a new visitor.
  defp remount?(socket) do
    case get_connect_params(socket) do
      %{"_mounts" => mounts} when is_integer(mounts) -> mounts > 0
      _ -> false
    end
  end

  # Called by LiveView when the applicant leaves or the socket closes (not on
  # a crash; those reach Sentry on their own).
  def terminate(reason, socket) do
    if not socket.assigns.application_created? do
      Telemetry.abandoned(%{
        last_step: socket.assigns.max_step_reached,
        state: session_state(socket.assigns),
        reason: terminate_reason(reason),
        submit_failures: socket.assigns.submit_failures
      })
    end

    :ok
  end

  defp terminate_reason({:shutdown, :closed}), do: :closed
  defp terminate_reason({:shutdown, :left}), do: :left
  defp terminate_reason({:shutdown, _other}), do: :shutdown
  defp terminate_reason(:shutdown), do: :shutdown
  defp terminate_reason(_reason), do: :other

  # How far the applicant got, worst problem first.
  defp session_state(assigns) do
    cond do
      assigns.submit_failures > 0 -> :failed_submit
      assigns.blocked_clicks > 0 -> :blocked
      ready_to_submit?(assigns) -> :ready
      true -> :incomplete
    end
  end

  # On the last step with every step valid: the Submit button is enabled.
  defp ready_to_submit?(assigns) do
    assigns.max_step_reached == 2 and
      not (assigns.step_0_invalid or assigns.step_1_invalid or
             assigns.step_2_invalid)
  end

  # Moves to `step`, recording the first visit to each step. The blocked
  # hint belongs to a step, so it resets only when the step changes: a
  # stepper click that is refused (current step invalid) keeps it.
  defp go_to_step(socket, step) do
    socket =
      if step == socket.assigns.current_step,
        do: socket,
        else:
          socket
          |> assign(:current_step, step)
          |> assign(:blocked_hint_fields, [])

    socket =
      if step in 0..2 and step > socket.assigns.max_step_reached do
        Telemetry.step_reached(step)
        assign(socket, :max_step_reached, step)
      else
        socket
      end

    record_step_for_today(socket, step)
  end

  # Analytics counts a step once per day, so someone who comes back to the
  # form after midnight is a visitor of that day too. `max_step_reached` stays
  # the session's maximum, for telemetry.
  defp record_step_for_today(socket, step) when step in 0..2 do
    key = {Ysc.ReportingPeriods.today(), step}

    if MapSet.member?(socket.assigns.analytics_steps, key) do
      socket
    else
      # The step counts as recorded only once it is stored, so a failed write
      # is tried again on the next visit to the step.
      case AnalyticsTracker.store_action(
             socket,
             "application_step",
             "#{step}"
           ) do
        :ok ->
          assign(
            socket,
            :analytics_steps,
            MapSet.put(socket.assigns.analytics_steps, key)
          )

        :error ->
          socket
      end
    end
  end

  defp record_step_for_today(socket, _step), do: socket

  # Schedules a stuck-applicant check for a session that just hit a problem
  # (or filled in the whole form); the job reports to Sentry if no
  # application exists by the time it runs. Never lets a failure here break
  # the form.
  # `force` reschedules for a new problem (another failed submit or blocked
  # click) in the same state; form edits never do.
  defp maybe_schedule_stuck_check(socket, force \\ false) do
    state = session_state(socket.assigns)

    cond do
      state == :incomplete -> socket
      not force and state == socket.assigns.stuck_check_state -> socket
      true -> schedule_stuck_check(socket, state)
    end
  end

  defp schedule_stuck_check(socket, state) do
    assigns = socket.assigns

    args = %{
      "session_id" => assigns.session_id,
      "started_at" => DateTime.to_iso8601(assigns.session_started_at),
      "state" => Atom.to_string(state),
      "email" => assigns.applicant_email,
      "last_step" => assigns.max_step_reached,
      "submit_failures" => assigns.submit_failures,
      "blocked_clicks" => assigns.blocked_clicks,
      "rejected_fields" => assigns.rejected_fields,
      "last_outcome" => assigns.last_outcome && to_string(assigns.last_outcome),
      "membership_type" =>
        assigns.membership_type && to_string(assigns.membership_type)
    }

    case StuckApplicantCheckWorker.schedule(args) do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Ysc.Logging.warning("Could not schedule stuck applicant check",
          reason: inspect(reason)
        )
    end

    assign(socket, :stuck_check_state, state)
  rescue
    error ->
      Ysc.Logging.warning("Could not schedule stuck applicant check",
        reason: Exception.message(error)
      )

      socket
  end

  # "step:field" strings, e.g. "1:family_members", for the stuck report.
  defp field_labels(fields) do
    Enum.map(fields, fn {step, field} -> "#{step}:#{field}" end)
  end

  defp track_applicant(socket, user_params) do
    email =
      case user_params["email"] do
        email when is_binary(email) and email != "" -> String.trim(email)
        _ -> socket.assigns.applicant_email
      end

    membership_type =
      case get_in(user_params, ["registration_form", "membership_type"]) do
        type when type in ["single", "family"] -> type
        _ -> socket.assigns.membership_type
      end

    assign(socket, applicant_email: email, membership_type: membership_type)
  end

  # Turnstile is off for the application form until the sandbox issues are
  # fixed; YscWeb.GuestTurnstile's docs list the steps to turn it back on.
  # Applications are rate limited per client IP instead: a slot is reserved
  # before saving and released if validation fails, so only successful
  # applications count.
  @spec handle_event(<<_::32, _::_*32>>, map(), any()) :: {:noreply, any()}
  def handle_event("save", %{"user" => user_params}, socket) do
    socket =
      socket
      |> update(:submit_attempts, &(&1 + 1))
      |> track_applicant(user_params)

    case RegistrationRateLimit.reserve_application(socket.assigns.remote_ip) do
      {:ok, reservation} ->
        save_application(socket, user_params, reservation)

      {:error, :rate_limited, retry_after_seconds} ->
        Telemetry.submitted(:rate_limited, 0, submit_metadata(socket))

        {:noreply,
         socket
         |> record_failed_submit(:rate_limited, [])
         |> YscWeb.Flash.put_toast(
           :error,
           rate_limited_message(retry_after_seconds),
           title: "Application"
         )}
    end
  end

  def handle_event("validate", %{"user" => user_params}, socket) do
    form_data =
      User.registration_changeset(
        %User{},
        user_params,
        hash_password: false,
        validate_email: false
      )

    re_val =
      assign_form(socket, Map.put(form_data, :action, :validate))
      |> assign(:email_already_taken, false)
      |> track_applicant(user_params)

    {:noreply,
     re_val
     |> evaluate_steps()
     |> show_family_input?(user_params)
     |> maybe_schedule_stuck_check()}
  end

  # The Next / Submit button is disabled while its step is invalid; a
  # transparent layer over it catches clicks so we can see what blocked the
  # applicant.
  def handle_event("blocked-click", _params, socket) do
    fields = current_step_blocking_fields(socket.assigns)

    Telemetry.fields_rejected(fields, :blocked_click)

    {:noreply,
     socket
     |> update(:blocked_clicks, &(&1 + 1))
     |> assign(:rejected_fields, field_labels(fields))
     # Errors on fields the applicant hasn't touched stay hidden, so a
     # disabled button alone doesn't say what's missing. Name it.
     |> assign(:blocked_hint_fields, Enum.map(fields, &elem(&1, 1)))
     |> maybe_schedule_stuck_check(true)}
  end

  def handle_event("recover_wizard", %{"user" => user_params}, socket) do
    # Custom recovery handler for multi-step wizard form
    # Restores both form data and determines the appropriate step based on filled fields
    form_data =
      User.registration_changeset(
        %User{},
        user_params,
        hash_password: false,
        validate_email: false
      )

    # Determine which step the user should be on based on filled fields
    current_step = determine_step_from_params(user_params)

    re_val =
      socket
      |> assign_form(Map.put(form_data, :action, :validate))
      |> assign(:current_step, current_step)
      |> update(:max_step_reached, &max(&1, current_step))
      |> track_applicant(user_params)
      |> evaluate_steps()
      |> show_family_input?(user_params)

    {:noreply, re_val}
  end

  def handle_event("set-step", %{"step" => step}, socket) do
    assigns = socket.assigns
    int_step = String.to_integer(step)
    current_step = assigns.current_step

    new_step =
      case int_step do
        1 ->
          if assigns.step_0_invalid, do: current_step, else: int_step

        2 ->
          if assigns.step_0_invalid || assigns.step_1_invalid,
            do: current_step,
            else: int_step

        _ ->
          int_step
      end

    {:noreply,
     socket
     |> go_to_step(new_step)
     |> push_event("scroll-to-top", %{})
     |> push_event("focus-first-input", %{id: "step-#{new_step}-content"})}
  end

  def handle_event("prev-step", _value, socket) do
    new_step = max(socket.assigns.current_step - 1, 0)

    {:noreply,
     socket
     |> go_to_step(new_step)
     |> push_event("scroll-to-top", %{})
     |> push_event("focus-first-input", %{id: "step-#{new_step}-content"})}
  end

  def handle_event("next-step", _values, socket) do
    current_step = socket.assigns.current_step

    # Step 2 is the last; there is no Next button there.
    new_step = min(current_step + 1, 2)

    {:noreply,
     socket
     |> go_to_step(new_step)
     |> push_event("scroll-to-top", %{})
     |> push_event("focus-first-input", %{id: "step-#{new_step}-content"})}
  end

  defp save_application(socket, user_params, reservation) do
    reg_form_updated =
      user_params["registration_form"]
      |> Map.put("started", socket.assigns[:started])
      |> Map.put("browser_timezone", socket.assigns[:browser_timezone])

    # Filter out empty family members (those without first_name, last_name, or birth_date)
    # Handle both map and list formats - Phoenix forms can return maps with numeric string keys
    family_members_list =
      case user_params["family_members"] do
        nil -> []
        %{} = map -> Map.values(map)
        list when is_list(list) -> list
      end

    filtered_family_members =
      family_members_list
      |> Enum.filter(fn fm ->
        first_name = Map.get(fm, "first_name", "") || ""
        last_name = Map.get(fm, "last_name", "") || ""
        birth_date = Map.get(fm, "birth_date", "") || ""

        String.trim(first_name) != "" &&
          String.trim(last_name) != "" &&
          String.trim(birth_date) != ""
      end)

    reg_form_with_invite =
      if family_invite = socket.assigns[:family_invite] do
        Map.put(reg_form_updated, "family_invite_id", family_invite.id)
      else
        reg_form_updated
      end

    # Kept as an index-keyed map, like the form sends it, so a failed save
    # re-renders each row with its params and its errors show. The form's
    # sort and drop params point at the indexes before filtering, so they go.
    family_members_params =
      filtered_family_members
      |> Enum.with_index()
      |> Map.new(fn {fm, index} -> {Integer.to_string(index), fm} end)

    updated_user_params =
      user_params
      |> Map.replace("registration_form", reg_form_with_invite)
      |> Map.drop(["family_members_order", "family_members_delete"])
      |> Map.put("family_members", family_members_params)
      |> Map.put(
        "most_connected_country",
        reg_form_updated["most_connected_nordic_country"]
      )

    {micros, result} =
      :timer.tc(fn -> Accounts.register_user(updated_user_params) end)

    duration_ms = div(micros, 1000)

    case result do
      {:ok, user} ->
        Telemetry.submitted(:created, duration_ms, submit_metadata(socket))

        socket =
          socket
          |> assign(:application_created?, true)
          |> AnalyticsTracker.record_action("application_submitted")

        Accounts.deliver_application_submitted_notification(user)

        # Create Stripe customer in background so it's ready when user visits settings
        %{"user_id" => user.id}
        |> CreateStripeCustomerWorker.new()
        |> Oban.insert()

        YscWeb.Emails.Notifier.schedule_email_to_board(
          "#{user.id}",
          "New Membership Application Received - Action Needed",
          "admin_application_submitted",
          %{
            applicant_name: UserDisplay.full_name(user),
            submission_date:
              Timex.format!(
                Timex.now("America/Los_Angeles"),
                "{Mshort} {D}, {YYYY} at {h12}:{m} {AM}"
              ),
            review_url:
              YscWeb.Endpoint.url() <> "/admin/users/#{user.id}/review"
          }
        )

        # After successful registration, redirect to account setup flow
        {:noreply,
         socket
         |> YscWeb.Flash.put_toast(
           :info,
           "Application received! Check your email for a 6-digit code to finish setting up your account.",
           title: "Application submitted"
         )
         |> redirect(
           to:
             YscWeb.AccountSetupAccess.setup_path(user.id, %{
               "from_signup" => "true"
             })
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        email_taken? = email_already_taken_error?(changeset)

        # No account was created, so a plain validation failure (typo, weak
        # password) doesn't count toward the limit. An "email already
        # registered" failure keeps its slot: that message reveals whether an
        # address has an account, so those probes must be rate limited.
        unless email_taken? do
          RegistrationRateLimit.release_application(reservation)
        end

        step_with_error = step_with_first_error(changeset)
        show_family = show_family_input_from_changeset?(changeset)
        outcome = if email_taken?, do: :email_taken, else: :invalid
        rejected = error_fields(changeset)

        Telemetry.submitted(
          outcome,
          duration_ms,
          Map.put(submit_metadata(socket), :error_step, step_with_error)
        )

        Telemetry.fields_rejected(rejected, :save)

        {:noreply,
         socket
         |> assign(check_errors: true, email_already_taken: email_taken?)
         |> go_to_step(step_with_error)
         |> assign(:show_family_input, show_family)
         |> assign_form(changeset)
         |> evaluate_steps()
         |> record_failed_submit(outcome, rejected)
         |> push_event("scroll-to-top", %{})}
    end
  end

  defp submit_metadata(socket) do
    %{
      membership_type: socket.assigns.membership_type || :unknown,
      attempt: socket.assigns.submit_attempts
    }
  end

  defp record_failed_submit(socket, outcome, rejected_fields) do
    socket
    |> update(:submit_failures, &(&1 + 1))
    |> assign(
      last_outcome: outcome,
      rejected_fields: field_labels(rejected_fields)
    )
    |> maybe_schedule_stuck_check(true)
  end

  defp rate_limited_message(retry_after_seconds) do
    minutes = max(1, div(retry_after_seconds + 59, 60))

    "We've received several applications from your network recently. " <>
      "Please try again in #{minutes} #{if minutes == 1, do: "minute", else: "minutes"}, " <>
      "or email info@ysc.org if you need help."
  end

  defp registration_form_base_messages(%Phoenix.HTML.Form{
         source: %Ecto.Changeset{} = user_cs
       }) do
    case Ecto.Changeset.get_change(user_cs, :registration_form) do
      %Ecto.Changeset{} = reg_cs ->
        reg_cs.errors
        |> Keyword.get_values(:base)
        |> Enum.map(&translate_error/1)

      _ ->
        []
    end
  end

  defp registration_form_base_messages(_), do: []

  # Which step (0, 1, or 2) has the first validation error; used to jump to that step on save failure
  defp step_with_first_error(changeset) do
    reg_form_errors =
      case changeset.changes do
        %{registration_form: reg_cs} when is_struct(reg_cs, Ecto.Changeset) ->
          reg_cs.errors

        _ ->
          []
      end

    reg_keys = Keyword.keys(reg_form_errors)
    base_keys = Keyword.keys(changeset.errors)

    step_0_error? = Enum.any?(reg_keys, &(&1 in @step_0_registration_fields))

    step_1_error? =
      Enum.any?(base_keys, &(&1 in @step_1_user_fields)) or
        Enum.any?(reg_keys, &(&1 in @step_1_registration_fields)) or
        family_members_invalid?(changeset)

    step_2_error? = Enum.any?(reg_keys, &(&1 in @step_2_registration_fields))

    cond do
      step_0_error? -> 0
      step_1_error? -> 1
      step_2_error? -> 2
      true -> 2
    end
  end

  defp show_family_input_from_changeset?(changeset) do
    case Ecto.Changeset.get_change(changeset, :registration_form) do
      # MembershipType casts "family" to the atom :family.
      %Ecto.Changeset{} = reg_cs ->
        Ecto.Changeset.get_field(reg_cs, :membership_type) == :family

      _ ->
        false
    end
  end

  defp email_already_taken_error?(changeset) do
    case Keyword.get(changeset.errors, :email) do
      {msg, _opts} when is_binary(msg) ->
        msg_lower = String.downcase(msg)

        String.contains?(msg_lower, "already") or
          String.contains?(msg_lower, "taken")

      _ ->
        false
    end
  end

  # Determine the appropriate step based on which fields are filled
  defp determine_step_from_params(user_params) do
    reg_form = user_params["registration_form"] || %{}

    # Step 0: membership_type and membership_eligibility
    has_step_0 =
      (reg_form["membership_type"] && reg_form["membership_type"] != "") ||
        (reg_form["membership_eligibility"] &&
           reg_form["membership_eligibility"] != [])

    # Step 1: user fields and address fields
    has_step_1 =
      (user_params["email"] && user_params["email"] != "") ||
        (user_params["first_name"] && user_params["first_name"] != "") ||
        (reg_form["birth_date"] && reg_form["birth_date"] != "") ||
        (reg_form["address"] && reg_form["address"] != "")

    # Step 2: place_of_birth, citizenship, scandinavia connection fields, etc.
    has_step_2 =
      (reg_form["place_of_birth"] && reg_form["place_of_birth"] != "") ||
        (reg_form["citizenship"] && reg_form["citizenship"] != "") ||
        (reg_form["most_connected_nordic_country"] &&
           reg_form["most_connected_nordic_country"] != "") ||
        (reg_form["link_to_scandinavia"] &&
           reg_form["link_to_scandinavia"] != "") ||
        (reg_form["lived_in_scandinavia"] &&
           reg_form["lived_in_scandinavia"] != "") ||
        (reg_form["spoken_languages"] && reg_form["spoken_languages"] != "")

    cond do
      has_step_2 -> 2
      has_step_1 -> 1
      has_step_0 -> 0
      true -> 0
    end
  end

  defp evaluate_steps(socket) do
    base_errors = socket.assigns.form.errors

    reg_form_errors =
      case socket.assigns.form.source.changes do
        %{registration_form: reg_form_changeset} -> reg_form_changeset.errors
        _ -> []
      end

    reg_keys = Keyword.keys(reg_form_errors)

    step_0_invalid = Enum.any?(reg_keys, &(&1 in @step_0_registration_fields))

    step_1_invalid =
      Enum.any?(Keyword.keys(base_errors), &(&1 in @step_1_user_fields)) ||
        Enum.any?(reg_keys, &(&1 in @step_1_registration_fields)) ||
        family_members_invalid?(socket.assigns.form.source)

    step_2_invalid = Enum.any?(reg_keys, &(&1 in @step_2_registration_fields))

    socket
    |> assign(:step_0_invalid, step_0_invalid)
    |> assign(:step_1_invalid, step_1_invalid)
    |> assign(:step_2_invalid, step_2_invalid)
    # `form` is a temporary assign, so keep what blocks each step for
    # telemetry on clicks of a disabled button.
    |> assign(:blocking_fields, error_fields(socket.assigns.form.source))
    |> refresh_blocked_hint()
  end

  # Once shown, the "to continue, fill in" hint follows the form: fields drop
  # off it as the applicant fixes them.
  defp refresh_blocked_hint(%{assigns: %{blocked_hint_fields: []}} = socket),
    do: socket

  defp refresh_blocked_hint(socket) do
    fields = current_step_blocking_fields(socket.assigns)
    assign(socket, :blocked_hint_fields, Enum.map(fields, &elem(&1, 1)))
  end

  defp current_step_blocking_fields(assigns) do
    step = assigns.current_step

    Enum.filter(assigns.blocking_fields, fn {field_step, _field} ->
      field_step == step or field_step == :unmapped
    end)
  end

  @blocked_hint_labels %{
    membership_type: "who is applying",
    membership_eligibility: "how you qualify",
    email: "email",
    password: "password",
    first_name: "first name",
    last_name: "last name",
    birth_date: "birth date",
    address: "address",
    city: "city",
    country: "country/region",
    postal_code: "ZIP/postal code",
    family_members: "family member details",
    place_of_birth: "country of birth",
    citizenship: "citizenship",
    most_connected_nordic_country:
      "the Scandinavian country you feel most connected to",
    link_to_scandinavia: "at least one connection question",
    lived_in_scandinavia: "at least one connection question",
    spoken_languages: "at least one connection question",
    agreed_to_bylaws: "agreement to the bylaws"
  }

  defp blocked_hint_text(fields) do
    labels =
      fields
      |> Enum.map(fn field ->
        Map.get_lazy(@blocked_hint_labels, field, fn ->
          field |> Atom.to_string() |> String.replace("_", " ")
        end)
      end)
      |> Enum.uniq()

    "To continue, fill in: " <> Enum.join(labels, ", ") <> "."
  end

  # Every `{step, field}` with an error. Family-member rows count only when
  # they block (see `family_members_invalid?/1`).
  defp error_fields(%Ecto.Changeset{} = changeset) do
    registration_fields =
      case changeset.changes do
        %{registration_form: %Ecto.Changeset{errors: errors}} ->
          Enum.map(Keyword.keys(errors), &{registration_field_step(&1), &1})

        _ ->
          []
      end

    user_fields =
      Enum.map(Keyword.keys(changeset.errors), &{user_field_step(&1), &1})

    family_fields =
      if family_members_invalid?(changeset),
        do: [{1, :family_members}],
        else: []

    Enum.uniq(user_fields ++ registration_fields ++ family_fields)
  end

  defp error_fields(_changeset), do: []

  defp user_field_step(field) when field in @step_1_user_fields, do: 1
  defp user_field_step(_field), do: :unmapped

  defp registration_field_step(field)
       when field in @step_0_registration_fields,
       do: 0

  defp registration_field_step(field)
       when field in @step_1_registration_fields,
       do: 1

  defp registration_field_step(field)
       when field in @step_2_registration_fields,
       do: 2

  defp registration_field_step(_field), do: :unmapped

  # Family members are entered on step 1. A row blocks the application when
  # its birth date is wrong (unparseable, in the future or before 1900), or
  # when it is filled in (and so kept on save) but still invalid. Blank or
  # half-typed rows don't block: `save_application/3` drops them, and the
  # form always renders one empty row.
  defp family_members_invalid?(%Ecto.Changeset{
         changes: %{family_members: members}
       })
       when is_list(members) do
    Enum.any?(members, &family_member_blocking?/1)
  end

  defp family_members_invalid?(_changeset), do: false

  defp family_member_blocking?(%Ecto.Changeset{valid?: false} = member) do
    Keyword.has_key?(member.errors, :birth_date) or
      family_member_filled_in?(member)
  end

  defp family_member_blocking?(_member), do: false

  defp family_member_filled_in?(member) do
    Enum.all?([:first_name, :last_name, :birth_date], fn field ->
      Changeset.get_field(member, field) not in [nil, ""]
    end)
  end

  defp disable_next_button(
         current_step,
         step_0_invalid,
         step_1_invalid,
         step_2_invalid
       ) do
    case current_step do
      0 -> step_0_invalid
      1 -> step_1_invalid
      2 -> step_2_invalid
    end
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    # Check if family_members association is loaded or if it's in changeset changes
    # Only add empty family member during form editing/validation, not after successful save
    patched_changset =
      cond do
        # If association is in changeset changes, use that (preserve validation state)
        Map.has_key?(changeset.changes, :family_members) ->
          case Map.get(changeset.changes, :family_members) do
            [] ->
              # Add empty family member to existing changes using put_assoc
              # This preserves the validation state and errors
              Ecto.Changeset.put_assoc(changeset, :family_members, [
                %FamilyMember{}
              ])

            _ ->
              changeset
          end

        # If association is loaded, check its value
        Ecto.assoc_loaded?(changeset.data.family_members) ->
          case Changeset.get_field(changeset, :family_members) do
            [] ->
              Ecto.Changeset.put_assoc(changeset, :family_members, [
                %FamilyMember{}
              ])

            _ ->
              changeset
          end

        # Association not loaded and not in changes
        # Only add empty family member if this is a new changeset (not a persisted user)
        # After successful registration, the user is persisted and we don't need to add empty family member
        true ->
          # If the user is persisted (has an ID), don't try to add empty family member
          # This happens after successful registration when we're about to redirect
          if changeset.data.id do
            # Persisted user - just return changeset as-is
            changeset
          else
            # New changeset during form editing - add empty family member using cast_assoc
            # We need to preserve all existing changes from the changeset
            # Extract all changes and merge with family_members
            existing_attrs = changeset_to_attrs(changeset)
            attrs = Map.put(existing_attrs, "family_members", [%{}])

            User.registration_changeset(
              changeset.data,
              attrs,
              hash_password: false,
              validate_email: false
            )
            # Preserve the action from the original changeset
            |> Map.put(:action, changeset.action)
          end
      end

    form = to_form(patched_changset, as: "user")

    if patched_changset.valid? do
      assign(socket, form: form, check_errors: false)
    else
      assign(socket, form: form)
    end
  end

  defp show_family_input?(socket, %{"registration_form" => reg_form}) do
    socket
    |> assign(
      :show_family_input,
      reg_form["membership_type"] === "family"
    )
  end

  # Convert changeset changes to attrs format (string keys) for use in cast_assoc
  defp changeset_to_attrs(changeset) do
    changeset.changes
    |> Enum.map(fn
      {key, value} when is_atom(key) ->
        {Atom.to_string(key), convert_value_to_attrs(value)}

      {key, value} ->
        {key, convert_value_to_attrs(value)}
    end)
    |> Enum.into(%{})
  end

  # Recursively convert changeset values to attrs format
  defp convert_value_to_attrs(%Ecto.Changeset{} = nested_changeset) do
    # For nested changesets (like registration_form), extract their changes
    changeset_to_attrs(nested_changeset)
  end

  defp convert_value_to_attrs(list) when is_list(list) do
    # For lists, convert each item
    Enum.map(list, fn
      %Ecto.Changeset{} = cs -> changeset_to_attrs(cs)
      %{} = map -> map_to_string_keys(map)
      value -> value
    end)
  end

  defp convert_value_to_attrs(value), do: value

  # Convert a map with atom keys to string keys
  @dialyzer {:nowarn_function, map_to_string_keys: 1}
  defp map_to_string_keys(map) when is_map(map) do
    map
    |> Enum.map(fn
      {key, value} when is_atom(key) ->
        {Atom.to_string(key), convert_value_to_attrs(value)}

      {key, value} ->
        {key, convert_value_to_attrs(value)}
    end)
    |> Enum.into(%{})
  end

  defp get_family_invite_from_params(params) do
    case params["invite"] do
      nil ->
        nil

      token when is_binary(token) and token != "" ->
        invite = FamilyInvites.get_invite_by_token(token)

        if invite && Ysc.Accounts.FamilyInvite.valid?(invite) do
          invite
        else
          nil
        end

      _ ->
        nil
    end
  end
end
