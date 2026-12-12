defmodule YscWeb.Components.Events.AuditHistoryTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Ysc.Events.AuditLog
  alias YscWeb.Components.Events.AuditHistory

  defp log(attrs) do
    struct!(
      %AuditLog{
        id: Ecto.ULID.generate(),
        actor: %{first_name: "Elsa", last_name: "Putur"},
        action: :updated,
        subject_type: :event,
        subject_label: "Dinner",
        changes: %{},
        inserted_at: ~U[2026-12-12 05:19:04.000000Z]
      },
      attrs
    )
  end

  defp render_history(logs, limit \\ nil) do
    render_component(&AuditHistory.audit_history/1, logs: logs, limit: limit)
  end

  test "shows an empty state" do
    html = render_history([])
    assert html =~ "event-audit-history-empty"
  end

  test "shows old and new values of an update, with the actor" do
    html =
      render_history([log(%{changes: %{"max_attendees" => [80, 82]}})])

    assert html =~ "Elsa Putur updated the event"
    assert html =~ "Maximum attendees"
    assert html =~ "80"
    assert html =~ "82"
  end

  test "shows only the new values of a created entry" do
    html =
      render_history([
        log(%{
          action: :created,
          subject_type: :ticket_tier,
          subject_label: "Member",
          changes: %{"price" => [nil, "USD 110.00"], "quantity" => [nil, 40]}
        })
      ])

    assert html =~ "created ticket tier “Member”"
    assert html =~ "USD 110.00"
    refute html =~ "line-through"
  end

  test "shows only the last values of a deleted entry, from the system" do
    html =
      render_history([
        log(%{
          action: :deleted,
          actor: nil,
          subject_type: :ticket_tier,
          subject_label: nil,
          changes: %{"name" => ["Guest", nil], "tags" => [["a"], nil]}
        })
      ])

    assert html =~ "System deleted a ticket tier"
    assert html =~ "Guest"
    refute html =~ "line-through"
  end

  test "renders empty values and notes when the list is capped" do
    html =
      render_history(
        [log(%{changes: %{"title" => [nil, ""]}})],
        1
      )

    assert html =~ "(empty)"
    assert html =~ "event-audit-history-limit"
  end
end
