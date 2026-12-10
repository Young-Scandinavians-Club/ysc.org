defmodule YscWeb.AdminEventsLive.TicketTierTemplateFormTest do
  use YscWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  alias Ysc.Events
  alias Ysc.Events.TicketTierTemplates
  alias Ysc.MoneyHelper
  alias YscWeb.AdminEventsLive.TicketTierTemplateForm

  setup %{conn: conn} do
    admin = user_fixture(%{role: "admin"})
    event = event_on(Date.add(TicketTierTemplates.pacific_today(), 30), admin)

    {:ok, view, _html} =
      live(log_in_user(conn, admin), ~p"/admin/events/#{event.id}/tickets")

    %{view: view, event: event}
  end

  describe "rendering" do
    test "shows the selected template's options" do
      event = event_fixture()

      html =
        render_component(TicketTierTemplateForm, %{
          id: "template-form",
          event_id: event.id,
          template_key: "member_and_guest_meal",
          admin_role: :admin
        })

      assert html =~ "Ticket tier template"
      assert html =~ "Member + Guest, with a meal choice"
      assert html =~ "template-meal-options"
      assert html =~ "Meat"
      assert html =~ "Each ticket asks for a name, email, and a meal choice."
    end
  end

  describe "creating tiers" do
    test "opens from the template button and creates member and guest tiers", %{
      view: view,
      event: event
    } do
      view
      |> element("#use-ticket-tier-template-btn-#{event.id}")
      |> render_click()

      assert has_element?(view, "#ticket-tier-template-form")
      refute has_element?(view, "#template-early-bird")
      refute has_element?(view, "#template-meal")

      view
      |> form("#ticket-tier-template-form", %{
        "ticket_tier_template" => %{
          "template_key" => "member_and_guest",
          "pricing" => "paid",
          "member_price" => "30.00",
          "guest_price" => "45.00",
          "max_per_buyer" => "1"
        }
      })
      |> render_submit()

      refute has_element?(view, "#ticket-tier-template-form")
      assert has_element?(view, "h4", "Member")
      assert has_element?(view, "h4", "Guest of Member")

      [member, guest] = Events.list_ticket_tiers_for_event(event.id)
      assert member.name == "Member"
      assert guest.name == "Guest of Member"
      assert guest.max_per_buyer == 1
      assert Money.equal?(member.price, MoneyHelper.parse_money("30.00"))
    end

    test "keeps the modal open and creates nothing when prices are missing", %{
      view: view,
      event: event
    } do
      view
      |> element("#use-ticket-tier-template-btn-#{event.id}")
      |> render_click()

      html =
        view
        |> form("#ticket-tier-template-form")
        |> render_submit()

      assert html =~ "is required"
      assert has_element?(view, "#ticket-tier-template-form")
      assert Events.list_ticket_tiers_for_event(event.id) == []
    end

    test "a meal template collects the choices the admin edits", %{
      view: view,
      event: event
    } do
      view
      |> element("#ticket-tier-template-card-member_and_guest_meal")
      |> render_click()

      assert has_element?(view, "#template-meal-options")

      view
      |> form("#ticket-tier-template-form", %{
        "ticket_tier_template" => %{
          "template_key" => "member_and_guest_meal",
          "pricing" => "paid",
          "member_price" => "30.00",
          "guest_price" => "45.00",
          "include_meal" => "true",
          "requires_registration" => "true",
          "meal_options_text" => "Beef\nVegan"
        }
      })
      |> render_submit()

      tiers = Events.list_ticket_tiers_for_event(event.id)
      assert length(tiers) == 2

      assert Enum.all?(tiers, fn tier ->
               labels = Enum.map(tier.attendee_questions, & &1.label)

               labels == ["Meal choice"] and
                 hd(tier.attendee_questions).options == ["Beef", "Vegan"]
             end)
    end

    test "switching to early bird asks for the cutoff and the discounted prices",
         %{
           view: view,
           event: event
         } do
      view
      |> element("#use-ticket-tier-template-btn-#{event.id}")
      |> render_click()

      view
      |> form("#ticket-tier-template-form", %{
        "ticket_tier_template" => %{
          "template_key" => "early_bird_member_and_guest"
        }
      })
      |> render_change()

      assert has_element?(view, "#template-early-bird")
      assert has_element?(view, "#template-early-bird-member-price")
      assert render(view) =~ "Early Bird Member"

      end_on = Date.add(TicketTierTemplates.pacific_today(), 5)
      pick_early_bird_end(view, end_on)

      view
      |> form("#ticket-tier-template-form", %{
        "ticket_tier_template" => %{
          "template_key" => "early_bird_member_and_guest",
          "pricing" => "paid",
          "member_price" => "40.00",
          "guest_price" => "50.00",
          "early_bird_member_price" => "25.00",
          "early_bird_guest_price" => "35.00",
          "standard_after_early_bird" => "true"
        }
      })
      |> render_submit()

      tiers = Events.list_ticket_tiers_for_event(event.id)

      assert Enum.map(tiers, & &1.name) == [
               "Early Bird Member",
               "Early Bird Guest",
               "Member",
               "Guest of Member"
             ]

      early = Enum.find(tiers, &(&1.name == "Early Bird Member"))
      member = Enum.find(tiers, &(&1.name == "Member"))

      assert early.end_date
      assert member.start_date
      assert DateTime.compare(member.start_date, early.end_date) == :gt
      assert Money.equal?(early.price, MoneyHelper.parse_money("25.00"))
      assert Money.equal?(member.price, MoneyHelper.parse_money("40.00"))
    end
  end

  describe "event updates while the form is open" do
    test "moves the early bird limit without clearing prices" do
      admin = user_fixture(%{role: "admin"})
      event = event_on(Date.add(TicketTierTemplates.pacific_today(), 30), admin)
      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}}}

      {:ok, socket} =
        TicketTierTemplateForm.update(
          %{
            id: "template-form",
            event_id: event.id,
            event: event,
            template_key: "early_bird_member_and_guest",
            admin_role: :admin
          },
          socket
        )

      {:noreply, socket} =
        TicketTierTemplateForm.handle_event(
          "validate",
          %{
            "ticket_tier_template" => %{
              "template_key" => "early_bird_member_and_guest",
              "pricing" => "paid",
              "member_price" => "25.00",
              "guest_price" => "40.00"
            }
          },
          socket
        )

      later = Date.add(DateTime.to_date(event.start_date), 40)

      updated = %{
        event
        | start_date: DateTime.new!(later, ~T[00:00:00], "Etc/UTC")
      }

      {:ok, socket} =
        TicketTierTemplateForm.update(
          %{
            id: "template-form",
            event_id: event.id,
            event: updated,
            template_key: "early_bird_member_and_guest",
            admin_role: :admin
          },
          socket
        )

      assert socket.assigns.event_start_date == later

      assert Money.equal?(
               socket.assigns.form[:member_price].value,
               MoneyHelper.parse_money("25.00")
             )

      assert Money.equal?(
               socket.assigns.form[:guest_price].value,
               MoneyHelper.parse_money("40.00")
             )
    end
  end

  # The early-bird field is a date picker. Its hidden input only accepts the
  # value the picker itself writes, so the test has to choose the day.
  defp pick_early_bird_end(view, %Date{} = day) do
    picker = "#template-early-bird-end"

    view
    |> element("#{picker} [phx-click='open-calendar']")
    |> render_click()

    selector =
      "#{picker} button[phx-click='pick-date'][phx-value-date='#{Date.to_iso8601(day)}T00:00:00Z']"

    selector =
      Enum.reduce_while(1..3, selector, fn _, selector ->
        if has_element?(view, selector) do
          {:halt, selector}
        else
          view |> element("#{picker}-next-month") |> render_click()
          {:cont, selector}
        end
      end)

    view |> element(selector) |> render_click()

    view
    |> element("#{picker} button[phx-click='close-calendar']")
    |> render_click()
  end

  defp event_on(%Date{} = day, admin) do
    start_date = DateTime.new!(day, ~T[00:00:00], "Etc/UTC")

    event_fixture(%{
      organizer_id: admin.id,
      start_date: start_date,
      end_date: DateTime.add(start_date, 1, :day)
    })
  end
end
