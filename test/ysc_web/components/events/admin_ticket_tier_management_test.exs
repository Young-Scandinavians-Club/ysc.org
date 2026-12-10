defmodule YscWeb.AdminEventsLive.TicketTierManagementTest do
  # Query-counter assertions must run with async: false — parallel tests can add
  # unrelated queries and make counts flaky in CI.
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.EventsFixtures
  import Ysc.TicketsFixtures
  import Ysc.AccountsFixtures

  alias YscWeb.AdminEventsLive.TicketTierManagement

  describe "rendering - empty state" do
    test "displays empty state when no tiers exist" do
      event = event_fixture()
      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user
        })

      assert html =~ ~s(id="ticket-tiers-empty")
      assert html =~ "No ticket tiers created yet."

      refute html =~
               "Click &quot;Add Ticket Tier&quot; to create your first ticket tier."
    end

    test "shows how to add a tier when the actor can create tiers" do
      event = event_fixture()
      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      assert html =~ ~s(id="ticket-tiers-empty")
      assert html =~ "No ticket tiers created yet."

      assert html =~
               "Click &quot;Add Ticket Tier&quot; to create your first ticket tier."
    end

    test "displays add tier button" do
      event = event_fixture()
      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      assert html =~ "Add" or html =~ "New"
    end
  end

  describe "rendering - tier list" do
    test "displays existing tiers" do
      event = event_fixture()
      user = user_fixture()

      _tier1 =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "General Admission"
        })

      _tier2 =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "VIP Pass"
        })

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user
        })

      assert html =~ "General Admission"
      assert html =~ "VIP Pass"
    end

    test "displays tier prices" do
      event = event_fixture()
      user = user_fixture()

      _tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          type: :paid,
          price: Money.new(2500, :USD)
        })

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user
        })

      assert html =~ "$2,500.00"
    end

    test "displays free tier indicator" do
      event = event_fixture()
      user = user_fixture()

      _tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          type: :free,
          price: Money.new(0, :USD),
          name: "Free Entry"
        })

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user
        })

      assert html =~ "Free Entry"
    end

    test "displays donation tier" do
      event = event_fixture()
      user = user_fixture()

      _tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          type: :donation,
          name: "Support Us"
        })

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user
        })

      assert html =~ "Support Us"
    end
  end

  describe "tier quantity display" do
    test "displays limited quantity tiers" do
      event = event_fixture()
      user = user_fixture()

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          quantity: 100
        })

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user
        })

      assert html =~ "100" or html =~ tier.name
    end

    test "displays unlimited quantity indicator" do
      event = event_fixture()
      user = user_fixture()

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          quantity: nil
        })

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user
        })

      # Should display tier
      assert html =~ tier.name
    end
  end

  describe "tier actions" do
    test "displays edit button for each tier" do
      event = event_fixture()
      user = user_fixture()
      _tier = ticket_tier_fixture(%{event_id: event.id})

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      assert html =~ "Edit" or html =~ "edit"
    end

    test "displays reserve button for each tier" do
      event = event_fixture()
      user = user_fixture()
      _tier = ticket_tier_fixture(%{event_id: event.id})

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      assert html =~ "Reserve" or html =~ "reserve"
    end
  end

  describe "purchases section" do
    test "renders component with purchase data" do
      event = event_fixture()
      user_admin = user_fixture()

      user =
        user_fixture(%{
          first_name: "John",
          last_name: "Doe"
        })

      tier = ticket_tier_fixture(%{event_id: event.id, name: "General"})

      _ticket_order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier
        })

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user_admin
        })

      # Component should render with tier name
      assert html =~ "General"
    end

    test "renders component with multiple tiers and purchases" do
      event = event_fixture()
      user_admin = user_fixture()
      user = user_fixture()
      tier = ticket_tier_fixture(%{event_id: event.id, name: "VIP"})

      _ticket_order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          quantity: 3
        })

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user_admin
        })

      # Component should render with tier name
      assert html =~ "VIP"
    end
  end

  describe "Partiful - coexists with ticket tiers" do
    test "shows a Partiful note but still displays configured ticket tiers when event has partiful_link" do
      event =
        event_fixture(%{
          partiful_link: "https://partiful.com/e/test-event-xyz"
        })

      _tier =
        ticket_tier_fixture(%{event_id: event.id, name: "General Admission"})

      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      assert html =~ ~s(id="partiful-link-notice")
      assert html =~ "hero-information-circle"
      assert html =~ "border-blue-200"
      assert html =~ "Partiful link"
      assert html =~ "https://partiful.com/e/test-event-xyz"
      assert html =~ "General Admission"
      assert html =~ "Add Ticket Tier"
    end

    test "does not show the Partiful note when event has no partiful_link" do
      event = event_fixture()
      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      refute html =~ ~s(id="partiful-link-notice")
      refute html =~ "Partiful link"
      assert html =~ "Add Ticket Tier"
    end
  end

  describe "external ticketing notice" do
    test "shows an external ticketing callout when event has external_ticket_url" do
      event =
        event_fixture(%{
          external_ticket_url: "https://example.org/tickets"
        })

      _tier =
        ticket_tier_fixture(%{event_id: event.id, name: "General Admission"})

      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      assert html =~ ~s(id="external-ticketing-notice")
      assert html =~ "hero-exclamation-triangle"
      assert html =~ "border-amber-200"
      assert html =~ "https://example.org/tickets"
      assert html =~ "the external ticket link"
      assert html =~ "General Admission"
    end

    test "does not show the external ticketing callout without an external_ticket_url" do
      event = event_fixture()
      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      refute html =~ ~s(id="external-ticketing-notice")
      refute html =~ "the external ticket link"
    end
  end

  describe "CSV export" do
    test "displays CSV export button" do
      event = event_fixture()
      user = user_fixture()
      _tier = ticket_tier_fixture(%{event_id: event.id})

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user
        })

      assert html =~ "Export" or html =~ "CSV"
    end
  end

  describe "reservation-only updates" do
    test "send_update with reservation_epoch reloads reservations only" do
      event = event_fixture()
      user = user_fixture()
      _tier = ticket_tier_fixture(%{event_id: event.id, name: "Reserved Tier"})

      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, flash: %{}}
      }

      {:ok, socket} =
        TicketTierManagement.update(
          %{
            id: "tier-management",
            event_id: event.id,
            current_user: user
          },
          socket
        )

      initial_tiers = socket.assigns.ticket_tiers

      {:ok, updated_socket} =
        TicketTierManagement.update(
          %{id: "tier-management", reservation_epoch: 1},
          socket
        )

      assert updated_socket.assigns.ticket_tiers == initial_tiers
      assert is_map(updated_socket.assigns.reservations_by_tier)
    end
  end

  describe "parent passthrough updates" do
    test "parent event assign refresh skips ticket tier reload queries" do
      event = event_fixture(%{max_attendees: 100})
      user = user_fixture()
      _tier = ticket_tier_fixture(%{event_id: event.id, name: "General"})

      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, flash: %{}}
      }

      {:ok, socket} =
        TicketTierManagement.update(
          %{
            id: "tier-management",
            event_id: event.id,
            event: event,
            current_user: user
          },
          socket
        )

      initial_tiers = socket.assigns.ticket_tiers
      updated_event = %{event | max_attendees: 150}

      {_updated_socket, query_count} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            TicketTierManagement.update(
              %{
                id: "tier-management",
                event_id: event.id,
                event: updated_event,
                current_user: user
              },
              socket
            )
          end,
          caller_pids: [self()]
        )

      assert query_count == 0

      {:ok, updated_socket} =
        TicketTierManagement.update(
          %{
            id: "tier-management",
            event_id: event.id,
            event: updated_event,
            current_user: user
          },
          socket
        )

      assert updated_socket.assigns.ticket_tiers == initial_tiers
      assert updated_socket.assigns.event.max_attendees == 150
    end
  end

  describe "ticket tier templates" do
    test "offers templates when the event has no tiers and the actor can create them" do
      event = event_fixture()
      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      assert html =~ "use-ticket-tier-template-btn-#{event.id}"
      assert html =~ "ticket-tier-template-picker"
      assert html =~ "ticket-tier-template-card-member_and_guest"
      assert html =~ "ticket-tier-template-card-member_and_guest_registration"
      assert html =~ "ticket-tier-template-card-member_and_guest_meal"
      assert html =~ "ticket-tier-template-card-early_bird_member_and_guest"
    end

    test "hides templates from someone who cannot create tiers" do
      event = event_fixture()
      user = user_fixture()

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :volunteer
        })

      refute html =~ "use-ticket-tier-template-btn-"
      refute html =~ "ticket-tier-template-picker"
    end

    test "keeps the template button and hides the empty-state cards once tiers exist" do
      event = event_fixture()
      user = user_fixture()
      ticket_tier_fixture(%{event_id: event.id})

      html =
        render_component(TicketTierManagement, %{
          id: "tier-management",
          event_id: event.id,
          current_user: user,
          admin_role: :admin
        })

      assert html =~ "use-ticket-tier-template-btn-#{event.id}"
      refute html =~ "ticket-tier-template-picker"
    end
  end
end
