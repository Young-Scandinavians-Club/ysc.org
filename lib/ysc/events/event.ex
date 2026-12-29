defmodule Ysc.Events.Event do
  @moduledoc """
  Event schema and changesets.

  Defines the Event database schema, validations, and changeset functions
  for event data manipulation.
  """
  use Ecto.Schema
  use Flop.Schema

  import Ecto.Changeset

  alias Ysc.Events.EventDateTime
  alias Ysc.ReferenceGenerator
  alias YscWeb.PlainText

  @reference_prefix "EVT"

  @flop_options [
    filterable: [
      :state,
      :organizer_id,
      :title
    ],
    sortable: [:state, :title, :start_date, :organizer_name, :inserted_at],
    default_limit: 50,
    max_limit: 200,
    default_order: %{
      order_by: [:inserted_at],
      order_directions: [:desc]
    },
    adapter_opts: [
      join_fields: [
        organizer_first: [
          binding: :organizer,
          field: :first_name,
          ecto_type: :string
        ],
        organizer_last: [
          binding: :organizer,
          field: :first_name,
          ecto_type: :string
        ]
      ],
      compound_fields: [
        organizer_name: [:organizer_first, :organizer_last]
      ]
    ]
  ]

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]
  schema "events" do
    field :reference_id, :string

    # Control publishing of the event
    # Draft: Not visible to the public
    # Published: Visible to the public
    field :state, Ysc.Events.EventState
    field :published_at, :utc_datetime
    field :publish_at, :utc_datetime
    # Whether publishing sends the member event-notification email. Chosen by
    # the admin when publishing/scheduling; off unless explicitly enabled.
    field :send_notification, :boolean, default: false
    field :notification_sent_at, :utc_datetime
    field :notification_recipient_count, :integer
    # Set when the pre-event reminder email went to ticket holders
    # (see `Ysc.Events.TicketReminders`).
    field :ticket_reminder_sent_at, :utc_datetime
    field :ticket_reminder_recipient_count, :integer

    # Who created the event (organizer)
    belongs_to :organizer, Ysc.Accounts.User,
      foreign_key: :organizer_id,
      references: :id

    # Who last saved a change to this event (any editor mutation)
    belongs_to :updated_by, Ysc.Accounts.User,
      foreign_key: :updated_by_id,
      references: :id

    field :title, :string
    # Short description that will be displayed in the event list
    # and in the calendar event tooltip
    field :description, :string

    # Optional: Puts a total limit on the number of attendees
    # across all ticket types if set to 0 or null then no limit
    # is enforced globally -- it will be enforced per ticet type instead.
    field :max_attendees, :integer
    # Virtual field for unlimited capacity checkbox
    field :unlimited_capacity, :boolean, virtual: true

    # Set by admin/event listing when enriching with registration vs capacity data
    field :capacity_info, :map, virtual: true
    # Optional: Age restriction for the event
    # if null or 0 then no age restriction
    field :age_restriction, :integer

    # If true, the participants list will be shown on the event page to signed-in and approved members
    field :show_participants, :boolean, default: false

    # Detailed information about the event
    field :raw_details, :string
    # Cache for the rich content in the details sections
    field :rendered_details, :string

    # Required: A cover image for the event to show in the list
    belongs_to :cover_image, Ysc.Media.Image,
      foreign_key: :image_id,
      references: :id

    # When event starts (California wall-clock calendar day + Pacific time)
    field :start_date, Ysc.Ecto.DateKind, kind: :california_calendar_datetime
    field :start_time, Ysc.Ecto.DateKind, kind: :pacific_time
    # When event ends (if null, then it's a single day event)
    field :end_date, Ysc.Ecto.DateKind, kind: :california_calendar_datetime
    field :end_time, Ysc.Ecto.DateKind, kind: :pacific_time

    # Location fields
    # Name of the location (e.g., "Central Park")
    field :location_name, :string
    # Full address (e.g., "59th St and 5th Ave, New York, NY")
    field :address, :string
    # Latitude for map display
    field :latitude, :float
    # Longitude for map display
    field :longitude, :float
    # Optional: External ID from a mapping service (e.g., Google Place ID)
    field :place_id, :string

    # Optional: Partiful event URL for external RSVP, shown alongside any ticket tiers
    field :partiful_link, :string

    # Events we list on behalf of another organization: tickets are sold on
    # their website, so the event page links out instead of selling tickets.
    field :external_ticket_url, :string
    # Name of that organization (e.g. "Swedish Club of San Francisco")
    field :external_organizer, :string

    # When true, show "Tickets Coming Soon" until first ticket tier is added
    field :tickets_tbd, :boolean, default: false

    # Offers a waitlist once the event sells out. The other two are set by
    # `Ysc.Waitlist`: when that first happened, and when the club last put seats
    # back.
    field :waitlist_enabled, :boolean, default: false
    field :waitlist_opened_at, :utc_datetime
    field :waitlist_seats_freed_at, :utc_datetime_usec

    has_many :faq_questions, Ysc.Events.FaqQuestion, on_replace: :delete
    has_many :agendas, Ysc.Events.Agenda, on_replace: :delete
    has_many :ticket_tiers, Ysc.Events.TicketTier, on_replace: :delete
    has_many :event_updates, Ysc.Events.EventUpdate

    many_to_many :hosts, Ysc.Accounts.User,
      join_through: "event_hosts",
      join_keys: [event_id: :id, user_id: :id],
      on_replace: :delete

    field :lock_version, :integer, default: 1

    timestamps()
  end

  # Columns needed to render event cards, admin lists, and dashboards.
  # Omits `raw_details` / `rendered_details` (event body HTML) and other
  # fields that are only used on the event editor / public event page.
  @summary_fields [
    :id,
    :reference_id,
    :state,
    :title,
    :description,
    :max_attendees,
    :start_date,
    :start_time,
    :end_date,
    :end_time,
    :location_name,
    :address,
    :image_id,
    :publish_at,
    :tickets_tbd,
    :external_ticket_url,
    :external_organizer,
    :waitlist_enabled,
    :waitlist_opened_at,
    :inserted_at,
    :organizer_id
  ]

  @doc false
  def summary_fields, do: @summary_fields

  # Public event page and staff preview on that layout.
  # Includes `rendered_details` (scrubbed body HTML the page renders). Omits
  # `raw_details` (Trix source) so Postgres does not detoast a second copy of
  # the same body. The editor writes both columns together.
  #
  # Explicit allowlist — not `__schema__(:fields) -- [:raw_details]` — so
  # admin-only columns added later (`send_notification`, notification
  # bookkeeping, `lock_version`, `place_id`, …) do not ride along on every
  # public page SELECT. Virtual fields are not columns and cannot be selected.
  @public_page_fields [
    :id,
    :reference_id,
    :state,
    :title,
    :description,
    :rendered_details,
    :max_attendees,
    :image_id,
    :start_date,
    :start_time,
    :end_date,
    :end_time,
    :location_name,
    :address,
    :latitude,
    :longitude,
    :partiful_link,
    :external_ticket_url,
    :external_organizer,
    :tickets_tbd,
    :waitlist_enabled,
    :waitlist_opened_at
  ]

  @doc false
  def public_page_fields, do: @public_page_fields

  # Ticket checkout re-read (`BookingLocker.lock_event/1`). Enough to reject
  # cancelled / unpublished / in-past events and enforce `max_attendees`.
  # Omits `raw_details` / `rendered_details` so Postgres does not detoast the
  # event body on a path that never renders it. Explicit allowlist — not
  # `__schema__(:fields) -- [:raw_details]` — so editor/admin columns added
  # later do not ride along on every booking SELECT.
  @booking_fields [
    :id,
    :state,
    :start_date,
    :start_time,
    :max_attendees,
    :waitlist_enabled,
    :waitlist_opened_at
  ]

  @doc false
  def booking_fields, do: @booking_fields

  @publish_control_fields [
    :state,
    :published_at,
    :publish_at,
    :organizer_id,
    :send_notification
  ]

  # Finding 70: tickets_tbd is a dedicated lifecycle flag (`Events.set_tickets_tbd/2`),
  # not an editorial auto-save field. Keep it on `changeset/2` so create/copy and
  # the TBD setter can persist it; omit it from `editor_changeset/2`.
  @tickets_tbd_fields [:tickets_tbd]

  # Finding 111: waitlist_opened_at is set only by `Ysc.Waitlist.Allocator`
  # when the event actually sells out. Keep it off both changesets so the
  # Details-tab auto-save cannot force-open the waitlist (club-seat offers
  # lock remaining public inventory).
  @editor_fields [
    :reference_id,
    :title,
    :description,
    :max_attendees,
    :unlimited_capacity,
    :age_restriction,
    :raw_details,
    :rendered_details,
    :image_id,
    :location_name,
    :address,
    :latitude,
    :longitude,
    :place_id,
    :partiful_link,
    :external_ticket_url,
    :external_organizer,
    :waitlist_enabled,
    :start_date,
    :start_time,
    :end_date,
    :end_time,
    :lock_version
  ]

  @doc """
  Changeset for the event with validations.
  """
  def changeset(event, attrs) do
    event
    |> cast(
      attrs,
      @editor_fields ++ @publish_control_fields ++ @tickets_tbd_fields
    )
    |> validate_required([
      :state,
      :organizer_id,
      :title
    ])
    |> shared_validations()
  end

  @doc """
  Changeset for admin editor auto-save and validate events.

  Publishing state, schedule, organizer, tickets_tbd, and waitlist_opened_at
  must use dedicated context functions (`publish_event/1`, `set_tickets_tbd/2`,
  `Ysc.Waitlist.Allocator`), not LiveView form params.
  """
  def editor_changeset(event, attrs) do
    event
    |> cast(attrs, @editor_fields)
    |> validate_required([:title])
    |> shared_validations()
  end

  @doc """
  Puts a new reference_id on the changeset (for retry after unique constraint).
  Call this when insert fails with a reference_id unique constraint.
  """
  def put_new_reference_id(changeset) do
    ReferenceGenerator.put_new_reference_id(changeset, @reference_prefix)
  end

  defp shared_validations(changeset) do
    changeset
    |> validate_length(:title, max: 100)
    |> validate_length(:description, max: 200)
    |> strip_description_html()
    |> handle_unlimited_capacity()
    |> ReferenceGenerator.put_reference_id(@reference_prefix)
    |> unique_constraint(:reference_id)
    |> validate_partiful_link()
    |> validate_external_ticketing()
    |> validate_publish_dates()
    |> validate_start_end()
    |> optimistic_lock(:lock_version)
  end

  defp validate_start_end(changeset) do
    start_date = get_field(changeset, :start_date)
    start_time = get_field(changeset, :start_time)
    end_date = get_field(changeset, :end_date)
    end_time = get_field(changeset, :end_time)

    start_datetime = EventDateTime.combine(start_date, start_time)
    end_datetime = EventDateTime.combine(end_date, end_time)

    if start_datetime && end_datetime &&
         DateTime.compare(start_datetime, end_datetime) == :gt do
      add_error(changeset, :start_date, "must be before the end date and time")
    else
      changeset
    end
  end

  defp validate_publish_dates(changeset) do
    publish_at = get_field(changeset, :publish_at)
    start_date = get_field(changeset, :start_date)
    start_time = get_field(changeset, :start_time)

    start_datetime = EventDateTime.combine(start_date, start_time)

    cond do
      is_nil(publish_at) or is_nil(start_datetime) ->
        changeset

      DateTime.compare(publish_at, start_datetime) != :gt ->
        changeset

      # Already-published events often keep a historical publish_at. Moving the
      # event earlier must not be blocked by that stale schedule — leave
      # publish_at unchanged and skip the ordering error. Use data.state so
      # scheduled→published transitions still validate publish_at vs start.
      changeset.data.state == :published and
          not changed?(changeset, :publish_at) ->
        changeset

      true ->
        add_error(
          changeset,
          :publish_at,
          "must be before the event start date and time"
        )
    end
  end

  @doc """
  True when tickets for this event are sold on another organization's website.

  Works on full events and on the slimmed list maps.
  """
  def external_ticketing?(event) do
    Map.get(event, :external_ticket_url) not in [nil, ""]
  end

  @doc """
  True when the event shows "Tickets Coming Soon".

  Externally ticketed events never do: their tickets are already on sale on
  the organizer's website, so the flag is ignored without clearing it (which
  would also fire save-the-date emails).
  """
  def tickets_tbd?(event) do
    Map.get(event, :tickets_tbd) == true and not external_ticketing?(event)
  end

  defp validate_external_ticketing(changeset) do
    changeset =
      changeset
      |> update_change(:external_ticket_url, &trim_to_nil/1)
      |> update_change(:external_organizer, &trim_to_nil/1)
      |> validate_length(:external_ticket_url, max: 2000)
      |> validate_length(:external_organizer, max: 100)

    case get_field(changeset, :external_ticket_url) do
      nil ->
        changeset

      link ->
        case URI.parse(link) do
          %URI{scheme: scheme, host: host, userinfo: nil}
          when scheme in ["http", "https"] and is_binary(host) and host != "" ->
            changeset

          _ ->
            add_error(
              changeset,
              :external_ticket_url,
              "must be a valid http(s) URL"
            )
        end
    end
  end

  defp trim_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_to_nil(value), do: value

  defp validate_partiful_link(changeset) do
    partiful_link = get_field(changeset, :partiful_link)

    case partiful_link do
      nil ->
        changeset

      "" ->
        changeset

      link when is_binary(link) ->
        link = String.trim(link)

        if link == "" do
          put_change(changeset, :partiful_link, nil)
        else
          changeset = put_change(changeset, :partiful_link, link)

          case URI.parse(link) do
            %URI{scheme: scheme, host: host, userinfo: userinfo} = uri
            when scheme in ["http", "https"] and is_binary(host) and host != "" and
                   userinfo in [nil, ""] ->
              if partiful_host?(host) and uri.port in [nil, 80, 443] do
                changeset
              else
                add_error(
                  changeset,
                  :partiful_link,
                  "must be a partiful.com URL"
                )
              end

            _ ->
              add_error(changeset, :partiful_link, "must be a valid URL")
          end
        end
    end
  end

  # Exact host or subdomain of partiful.com — never a suffix match.
  # `String.ends_with?(host, "partiful.com")` wrongly accepts lookalikes such as
  # `evilpartiful.com` and `not-partiful.com`, which then render as the trusted
  # public "RSVP on Partiful" CTA (Finding 78).
  defp partiful_host?(host) when is_binary(host) do
    host =
      host
      |> String.downcase()
      |> String.trim_trailing(".")

    host == "partiful.com" or String.ends_with?(host, ".partiful.com")
  end

  defp strip_description_html(changeset) do
    case get_change(changeset, :description) do
      nil ->
        changeset

      description ->
        put_change(changeset, :description, PlainText.from_html(description))
    end
  end

  # Handle the unlimited_capacity virtual field
  defp handle_unlimited_capacity(changeset) do
    unlimited_capacity = get_field(changeset, :unlimited_capacity)

    case unlimited_capacity do
      true ->
        # If unlimited_capacity is true, set max_attendees to nil
        put_change(changeset, :max_attendees, nil)

      false ->
        # If unlimited_capacity is false and max_attendees is nil, set a default
        current_max_attendees = get_field(changeset, :max_attendees)

        if is_nil(current_max_attendees) do
          put_change(changeset, :max_attendees, 100)
        else
          changeset
        end

      _ ->
        # If unlimited_capacity is nil or not set, don't change max_attendees
        changeset
    end
  end
end
