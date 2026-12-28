defmodule YscWeb.Components.Events.AuditHistory do
  @moduledoc """
  Edit history for the admin event History tab: who changed the event or one of
  its ticket tiers, when, and the old and new values.
  """
  use Phoenix.Component

  import YscWeb.CoreComponents

  alias YscWeb.TimeZone

  attr :logs, :list,
    required: true,
    doc: "`Ysc.Events.AuditLog` rows, newest first"

  attr :limit, :integer,
    default: nil,
    doc: "the page size, to tell when older edits are hidden"

  def audit_history(assigns) do
    ~H"""
    <div id="event-audit-history" class="rounded-sm p-6 border border-zinc-200">
      <h2 class="text-lg text-zinc-800 mb-1 type-subhead">Edit history</h2>
      <p class="text-sm text-zinc-500 mb-6">
        Changes to this event and its ticket tiers, newest first.
      </p>

      <p
        :if={@logs == []}
        id="event-audit-history-empty"
        class="text-sm text-zinc-500"
      >
        No edits recorded yet.
      </p>

      <ol :if={@logs != []} class="space-y-6">
        <li
          :for={log <- @logs}
          id={"audit-log-#{log.id}"}
          class="border-b border-zinc-100 pb-6 last:border-b-0 last:pb-0"
        >
          <div class="flex flex-wrap items-baseline gap-x-2 gap-y-1">
            <h3 class="text-sm text-zinc-900 type-subhead">
              {actor_name(log)} {verb(log.action)} {subject(log)}
            </h3>
            <time
              class="text-xs text-zinc-500"
              datetime={DateTime.to_iso8601(log.inserted_at)}
            >
              {format_datetime(log.inserted_at)}
            </time>
          </div>

          <dl class="mt-2 space-y-1 text-sm">
            <div
              :for={{field, [old, new]} <- Enum.sort(log.changes)}
              class="flex flex-wrap gap-x-2"
            >
              <dt class="text-zinc-500">{field_label(field)}</dt>
              <dd class="text-zinc-900">
                <%= if log.action == :created do %>
                  {display(new)}
                <% else %>
                  <%= if log.action == :deleted do %>
                    {display(old)}
                  <% else %>
                    <span class="text-zinc-500 line-through">{display(old)}</span>
                    <.icon
                      name="hero-arrow-right"
                      class="w-3 h-3 inline-block mx-1 text-zinc-400"
                    />
                    <span class="font-semibold">{display(new)}</span>
                  <% end %>
                <% end %>
              </dd>
            </div>
          </dl>
        </li>
      </ol>

      <p
        :if={@limit && length(@logs) >= @limit}
        id="event-audit-history-limit"
        class="mt-6 text-xs text-zinc-500"
      >
        Showing the latest {@limit} edits.
      </p>
    </div>
    """
  end

  defp actor_name(%{actor: %{first_name: first, last_name: last}}),
    do: String.trim("#{first} #{last}")

  defp actor_name(_), do: "System"

  defp verb(:created), do: "created"
  defp verb(:updated), do: "updated"
  defp verb(:deleted), do: "deleted"

  defp subject(%{subject_type: :event}), do: "the event"
  defp subject(%{subject_label: nil}), do: "a ticket tier"
  defp subject(%{subject_label: label}), do: "ticket tier “#{label}”"

  @field_labels %{
    "max_attendees" => "Maximum attendees",
    "quantity" => "Quantity",
    "sale_audience" => "Sold to",
    "max_per_buyer" => "Max per buyer",
    "start_date" => "Start date",
    "end_date" => "End date",
    "raw_details" => "Details",
    "tickets_tbd" => "Tickets TBD",
    "waitlist_enabled" => "Waitlist offered"
  }

  defp field_label(field),
    do: Map.get(@field_labels, field, Phoenix.Naming.humanize(field))

  defp display(nil), do: "(empty)"
  defp display(""), do: "(empty)"
  defp display(value) when is_binary(value), do: value

  defp display(value) when is_list(value) or is_map(value),
    do: Jason.encode!(value)

  defp display(value), do: to_string(value)

  defp format_datetime(%DateTime{} = dt) do
    dt
    |> TimeZone.shift(TimeZone.default())
    |> Calendar.strftime("%b %d, %Y at %I:%M %p")
  end

  defp format_datetime(_), do: ""
end
