defmodule YscWeb.UserRegistrationTelemetryTest do
  # Telemetry handlers are global: run alone so events from other
  # registration tests can't reach these assertions.
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @prefix [:ysc, :membership_application]
  @events for event <- [
                :started,
                :step_reached,
                :submitted,
                :field_rejected,
                :abandoned,
                :stuck_check
              ],
              do: @prefix ++ [event]

  setup do
    ref = :telemetry_test.attach_event_handlers(self(), @events)
    on_exit(fn -> :telemetry.detach(ref) end)
    %{telemetry_ref: ref}
  end

  defp application_params(overrides \\ %{}) do
    Map.merge(
      %{
        "email" => "telemetry#{System.unique_integer([:positive])}@example.com",
        "first_name" => "Tele",
        "last_name" => "Metry",
        "registration_form" => %{
          "membership_type" => "single",
          "membership_eligibility" => ["born_in_scandinavia"],
          "birth_date" => "1990-01-01",
          "address" => "10 Oak St",
          "city" => "SF",
          "region" => "CA",
          "country" => "US",
          "postal_code" => "94105",
          "place_of_birth" => "SE",
          "citizenship" => "SE",
          "most_connected_nordic_country" => "SE",
          "agreed_to_bylaws" => "true",
          "link_to_scandinavia" => "Born in Stockholm"
        }
      },
      overrides
    )
  end

  defp event(name), do: @prefix ++ [name]

  test "a connected mount starts a session on step 0", %{
    conn: conn,
    telemetry_ref: ref
  } do
    {:ok, _lv, _html} = live(conn, ~p"/users/register")

    started = event(:started)
    step_reached = event(:step_reached)

    assert_receive {^started, ^ref, %{count: 1},
                    %{remount: false, via_invite: false}}

    assert_receive {^step_reached, ^ref, %{count: 1}, %{step: 0}}
  end

  test "each step is reported once, the first time it is reached", %{
    conn: conn,
    telemetry_ref: ref
  } do
    {:ok, lv, _html} = live(conn, ~p"/users/register")
    params = application_params()
    step_reached = event(:step_reached)
    assert_receive {^step_reached, ^ref, _, %{step: 0}}

    render_change(form(lv, "#registration_form"), %{"user" => params})
    render_click(lv, "next-step")
    assert_receive {^step_reached, ^ref, _, %{step: 1}}

    render_click(lv, "prev-step")
    render_click(lv, "next-step")
    refute_receive {^step_reached, ^ref, _, %{step: 1}}
  end

  test "a successful submit reports created and no stuck check", %{
    conn: conn,
    telemetry_ref: ref
  } do
    {:ok, lv, _html} = live(conn, ~p"/users/register")

    render_submit(lv, "save", %{"user" => application_params()})

    submitted = event(:submitted)
    abandoned = event(:abandoned)

    assert_receive {^submitted, ^ref, %{count: 1, duration: duration},
                    %{
                      outcome: :created,
                      membership_type: "single",
                      attempt: "1"
                    }}

    assert is_integer(duration)
    assert {_path, _flash} = assert_redirect(lv)
    refute_receive {^abandoned, ^ref, _, _}
  end

  test "a failed submit reports the rejected fields and flags the session", %{
    conn: conn,
    telemetry_ref: ref
  } do
    {:ok, lv, _html} = live(conn, ~p"/users/register")

    params =
      application_params()
      |> put_in(["registration_form", "postal_code"], "")

    render_submit(lv, "save", %{"user" => params})

    submitted = event(:submitted)
    field_rejected = event(:field_rejected)
    stuck_check = event(:stuck_check)

    assert_receive {^submitted, ^ref, _,
                    %{outcome: :invalid, error_step: 1, attempt: "1"}}

    assert_receive {^field_rejected, ^ref, %{count: 1},
                    %{step: 1, field: :postal_code, source: :save}}

    # Oban runs inline in tests, so the delayed check runs right away and
    # finds no application.
    assert_receive {^stuck_check, ^ref, _,
                    %{outcome: :stuck, state: "failed_submit"}}
  end

  test "a rate-limited submit is reported and flags the session", %{
    conn: conn,
    telemetry_ref: ref
  } do
    n = System.unique_integer([:positive])
    ip = {172, 31, rem(div(n, 256), 256), rem(n, 256)}

    for _ <- 1..Ysc.RegistrationRateLimit.ip_limit() do
      {:ok, _} = Ysc.RegistrationRateLimit.reserve_application(ip)
    end

    {:ok, lv, _html} = live(%{conn | remote_ip: ip}, ~p"/users/register")

    render_submit(lv, "save", %{"user" => application_params()})

    submitted = event(:submitted)
    field_rejected = event(:field_rejected)
    stuck_check = event(:stuck_check)

    assert_receive {^submitted, ^ref, %{duration: 0},
                    %{outcome: :rate_limited, membership_type: "single"}}

    assert_receive {^stuck_check, ^ref, _,
                    %{outcome: :stuck, state: "failed_submit"}}

    refute_receive {^field_rejected, ^ref, _, _}
  end

  test "a family member's bad birth date is reported on step 1", %{
    conn: conn,
    telemetry_ref: ref
  } do
    {:ok, lv, _html} = live(conn, ~p"/users/register")

    params =
      application_params(%{
        "family_members" => %{
          "0" => %{
            "type" => "spouse",
            "first_name" => "Nicklas",
            "last_name" => "Metry",
            "birth_date" => "1865-04-24"
          }
        }
      })
      |> put_in(["registration_form", "membership_type"], "family")

    render_submit(lv, "save", %{"user" => params})

    field_rejected = event(:field_rejected)

    assert_receive {^field_rejected, ^ref, _,
                    %{step: 1, field: :family_members, source: :save}}
  end

  test "clicking a disabled Next button reports what blocks the step", %{
    conn: conn,
    telemetry_ref: ref
  } do
    {:ok, lv, _html} = live(conn, ~p"/users/register")

    # Touch the form without choosing a plan: step 0 is invalid.
    render_change(form(lv, "#registration_form"), %{
      "user" => %{"registration_form" => %{"occupation" => ""}}
    })

    assert has_element?(lv, "#registration-next-step[disabled]")

    lv |> element("#registration-next-step-blocked") |> render_click()

    field_rejected = event(:field_rejected)

    assert_receive {^field_rejected, ^ref, _,
                    %{step: 0, field: :membership_type, source: :blocked_click}}

    refute_receive {^field_rejected, ^ref, _,
                    %{step: 1, source: :blocked_click}}
  end

  test "an enabled button has no click catcher", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/users/register")

    render_change(form(lv, "#registration_form"), %{
      "user" => application_params()
    })

    refute has_element?(lv, "#registration-next-step-blocked")
  end

  test "leaving a complete form without submitting reports a ready session",
       %{conn: conn, telemetry_ref: ref} do
    {:ok, lv, _html} = live(conn, ~p"/users/register")
    form = form(lv, "#registration_form")
    params = application_params()

    render_change(form, %{"user" => params})
    render_click(lv, "next-step")
    render_change(form, %{"user" => params})
    render_click(lv, "next-step")
    render_change(form, %{"user" => params})

    assert has_element?(lv, "#registration-submit")
    refute has_element?(lv, "#registration-submit-blocked")

    stuck_check = event(:stuck_check)
    assert_receive {^stuck_check, ^ref, _, %{state: "ready"}}

    # The view is linked to the test through its client proxy.
    Process.flag(:trap_exit, true)
    GenServer.stop(lv.pid, {:shutdown, :closed})

    abandoned = event(:abandoned)

    assert_receive {^abandoned, ^ref, %{count: 1},
                    %{
                      last_step: 2,
                      state: :ready,
                      reason: :closed,
                      submit_failures: "0"
                    }}
  end

  test "leaving early reports an incomplete session and schedules no check",
       %{conn: conn, telemetry_ref: ref} do
    {:ok, lv, _html} = live(conn, ~p"/users/register")

    # The view is linked to the test through its client proxy.
    Process.flag(:trap_exit, true)
    GenServer.stop(lv.pid, {:shutdown, :left})

    abandoned = event(:abandoned)
    stuck_check = event(:stuck_check)

    assert_receive {^abandoned, ^ref, _,
                    %{last_step: 0, state: :incomplete, reason: :left}}

    refute_receive {^stuck_check, ^ref, _, _}
  end
end
