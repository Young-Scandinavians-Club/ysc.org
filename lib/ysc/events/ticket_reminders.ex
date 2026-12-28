defmodule Ysc.Events.TicketReminders do
  @moduledoc """
  The reminder email promised in the ticket confirmation: "You'll receive a
  reminder email 24 hours before the event".

  `YscWeb.Workers.EventReminderWorker` runs every few minutes and, for each
  published event whose reminder time has arrived, sends one email per person
  holding a ticket and records `ticket_reminder_sent_at` on the event so it is
  never sent twice.

  ## When it goes out

    * Timed events: 24 hours before `start_date` + `start_time`.
    * Date-only events (no `start_time`): 9:00 AM Pacific the day before, rather
      than midnight, so nobody is emailed in the middle of the night.
    * Never within an hour of the start, and never once the event has begun
      (a late deploy or outage must not send a reminder for an event already
      under way).

  Because the schedule is derived from the event on every run, there are no
  jobs to cancel or reschedule when an admin moves, cancels or unpublishes an
  event: the next run simply sees the current state.

  ## Who gets it

  Anyone holding a confirmed, non-donation ticket, one email per address:

    * the purchaser (member or guest checkout), with a link to every ticket in
      the order;
    * each other attendee whose email was given on a ticket, with a link to
      just their tickets.

  Orders completed after the reminder time are skipped: they bought inside the
  24-hour window and their confirmation email already served as the reminder.
  """

  import Ecto.Query

  alias Ysc.Accounts.User
  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Events.Ticket
  alias Ysc.Events.TicketDetail
  alias Ysc.Events.TicketTier
  alias Ysc.Events.TicketTierHelpers
  alias Ysc.Repo
  alias Ysc.Tickets.AccessToken
  alias Ysc.Tickets.TicketOrder
  alias YscWeb.Emails.Helpers, as: EmailHelpers
  alias YscWeb.Emails.TicketAccessHelpers

  @timezone "America/Los_Angeles"
  @lead_seconds 24 * 60 * 60
  @min_notice_seconds 60 * 60
  @date_only_send_time ~T[09:00:00]

  # `start_date` is stored as Pacific calendar day (midnight UTC), so a window
  # of a few days either side is a safe superset of "starts within 24 hours";
  # `due?/2` makes the precise decision.
  @candidate_window_days 3

  @event_fields [
    :id,
    :state,
    :title,
    :start_date,
    :start_time,
    :end_date,
    :end_time,
    :location_name,
    :address,
    :age_restriction,
    :ticket_reminder_sent_at,
    :image_id,
    :waitlist_enabled
  ]

  # Recipient list needs order identity + buyer contact, ticket ids for
  # sign-in-free links, tier `type` to skip donations, and registration
  # email/name for guest attendees. Skip grant notes, tier `description` /
  # `attendee_questions`, and registration `answers` (jsonb / TOAST).
  @order_fields [:id, :user_id, :guest_email, :guest_first_name]
  @ticket_fields [:id, :status, :ticket_tier_id, :ticket_order_id]
  @tier_fields [:id, :type]
  @registration_fields [:id, :ticket_id, :email, :first_name]
  @user_fields [:id, :email, :first_name]

  @doc """
  UTC instant at which the event's reminder should go out, or `nil` when the
  event has no start date.
  """
  def scheduled_at(%Event{start_date: nil}), do: nil

  def scheduled_at(%Event{start_time: nil, start_date: start_date}) do
    start_date
    |> calendar_date()
    |> Date.add(-1)
    |> DateTime.new!(@date_only_send_time, @timezone)
    |> DateTime.shift_zone!("Etc/UTC")
  end

  def scheduled_at(%Event{} = event) do
    event
    |> EventDateTime.starts_at()
    |> DateTime.add(-@lead_seconds, :second)
  end

  @doc """
  Whether the reminder for `event` should be sent at `now`.
  """
  def due?(%Event{} = event, now \\ DateTime.utc_now()) do
    with %DateTime{} = send_at <- scheduled_at(event),
         %DateTime{} = starts_at <- EventDateTime.starts_at(event) do
      is_nil(event.ticket_reminder_sent_at) and
        event.state in [:published, "published"] and
        DateTime.compare(now, send_at) != :lt and
        DateTime.diff(starts_at, now, :second) >= @min_notice_seconds
    else
      _ -> false
    end
  end

  @doc """
  Published events whose reminder has not been sent and that are due at `now`.
  """
  def list_due_events(now \\ DateTime.utc_now()) do
    now
    |> candidate_events_query()
    |> Repo.all()
    |> Enum.filter(&due?(&1, now))
  end

  @doc false
  def candidate_events_query(now) do
    # An event late in the Pacific evening starts up to ~32h after its stored
    # midnight-UTC `start_date`, so reach back two days.
    from_date = DateTime.add(now, -2 * 24 * 60 * 60, :second)
    to_date = DateTime.add(now, @candidate_window_days * 24 * 60 * 60, :second)

    from(e in Event,
      where: e.state == :published,
      where: is_nil(e.ticket_reminder_sent_at),
      where: not is_nil(e.start_date),
      where: e.start_date >= ^from_date and e.start_date <= ^to_date,
      select: struct(e, ^@event_fields)
    )
  end

  @doc """
  One entry per email address to remind for `event`:

      %{email: email, first_name: name | nil, user_id: id | nil,
        ticket_count: n, ticket_links: [url]}

  `ticket_links` open the tickets without signing in.
  """
  def list_recipients(%Event{} = event) do
    event
    |> reminder_orders(scheduled_at(event))
    |> Enum.flat_map(&order_recipients/1)
    |> Enum.group_by(&String.downcase(&1.email))
    |> Enum.map(fn {_email, entries} -> merge_entries(entries) end)
    |> Enum.sort_by(&String.downcase(&1.email))
  end

  @doc false
  def reminder_orders_query(event_id, cutoff) do
    tiers = from(tt in TicketTier, select: struct(tt, ^@tier_fields))

    registrations =
      from(td in TicketDetail, select: struct(td, ^@registration_fields))

    tickets =
      from(t in Ticket,
        where: t.status == :confirmed,
        select: struct(t, ^@ticket_fields),
        preload: [ticket_tier: ^tiers, registration: ^registrations]
      )

    users = from(u in User, select: struct(u, ^@user_fields))

    from(o in TicketOrder,
      where: o.event_id == ^event_id and o.status == :completed,
      where: is_nil(o.completed_at) or o.completed_at <= ^cutoff,
      select: struct(o, ^@order_fields),
      preload: [tickets: ^tickets, user: ^users]
    )
  end

  defp reminder_orders(%Event{id: event_id}, %DateTime{} = cutoff) do
    event_id |> reminder_orders_query(cutoff) |> Repo.all()
  end

  defp reminder_orders(_event, nil), do: []

  defp order_recipients(%TicketOrder{tickets: tickets} = order) do
    case Enum.filter(tickets, &TicketTierHelpers.check_in_ticket?/1) do
      [] ->
        []

      _check_in_tickets ->
        purchaser_entries(order) ++ guest_entries(order)
    end
  end

  defp purchaser_entries(%TicketOrder{} = order) do
    case TicketAccessHelpers.normalize_email(TicketOrder.buyer_email(order)) do
      nil ->
        []

      email ->
        [
          %{
            email: email,
            first_name: purchaser_first_name(order),
            user_id: order.user_id,
            ticket_count: count_check_in_tickets(order.tickets),
            ticket_links: [TicketAccessHelpers.order_tickets_url(order.id)]
          }
        ]
    end
  end

  defp guest_entries(%TicketOrder{} = order) do
    Enum.map(TicketAccessHelpers.guest_groups(order), fn group ->
      token = AccessToken.sign_tickets(Enum.map(group.tickets, & &1.id))

      %{
        email: group.email,
        first_name: group.first_name,
        user_id: nil,
        ticket_count: length(group.tickets),
        ticket_links: [EmailHelpers.absolute_url("/t/" <> token)]
      }
    end)
  end

  defp purchaser_first_name(%TicketOrder{user: %{first_name: name}}), do: name
  defp purchaser_first_name(%TicketOrder{guest_first_name: name}), do: name

  defp count_check_in_tickets(tickets),
    do: Enum.count(tickets, &TicketTierHelpers.check_in_ticket?/1)

  # The same person can be the purchaser of one order and an attendee on
  # another: they still get a single email, with a link for each.
  defp merge_entries([entry]), do: entry

  defp merge_entries(entries) do
    # Entries holding an account come first so the greeting and the
    # preference checks follow the member rather than a guest listing.
    [first | _] = sorted = Enum.sort_by(entries, &is_nil(&1.user_id))

    %{
      first
      | first_name: Enum.find_value(sorted, & &1.first_name),
        ticket_count: sorted |> Enum.map(& &1.ticket_count) |> Enum.sum(),
        ticket_links: sorted |> Enum.flat_map(& &1.ticket_links) |> Enum.uniq()
    }
  end

  @doc """
  Latest UTC instant at which a reminder may still be delivered: the minimum
  notice before the start. Email retries after this are discarded so a failed
  delivery can't land after the event is under way.
  """
  def delivery_deadline(%Event{} = event) do
    event
    |> EventDateTime.starts_at()
    |> DateTime.add(-@min_notice_seconds, :second)
  end

  @doc """
  Atomically claims the reminder for `event`, looks up who to remind and
  enqueues their emails, all in one transaction.

  `build_jobs` receives the recipients from `list_recipients/1` and returns the
  enqueued jobs. Looking them up after the claim keeps the list as fresh as the
  send, so a ticket refunded a moment ago is not reminded about.

  The claim only succeeds while `ticket_reminder_sent_at` is still `nil` and
  the event is published, so two workers racing on one event (or a retry after
  a crash) cannot both send. An event with nobody to remind is left unclaimed:
  if it is moved or tickets are sold under a new schedule, it is reconsidered.

  Returns `{:ok, job_count}`, `:already_sent` when another run won or the event
  is no longer published, or `:no_recipients`.
  """
  def claim_and_enqueue(%Event{id: event_id} = event, build_jobs)
      when is_function(build_jobs, 1) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    Repo.transaction(fn ->
      {claimed, _} =
        from(e in Event,
          where: e.id == ^event_id and e.state == :published,
          where: is_nil(e.ticket_reminder_sent_at)
        )
        |> Repo.update_all(set: [ticket_reminder_sent_at: now])

      if claimed == 0, do: Repo.rollback(:already_sent)

      recipients = list_recipients(event)
      if recipients == [], do: Repo.rollback(:no_recipients)

      count = recipients |> build_jobs.() |> length()

      from(e in Event, where: e.id == ^event_id)
      |> Repo.update_all(set: [ticket_reminder_recipient_count: count])

      count
    end)
    |> case do
      {:ok, count} -> {:ok, count}
      {:error, reason} -> reason
    end
  end

  defp calendar_date(%DateTime{} = datetime), do: DateTime.to_date(datetime)
  defp calendar_date(%Date{} = date), do: date

  @doc false
  def ci_query_explain_query do
    candidate_events_query(Ysc.Ci.QueryExplain.Fixtures.now())
  end

  @doc false
  def ci_query_explain_reminder_orders_query do
    reminder_orders_query(
      Ysc.Ci.QueryExplain.Fixtures.ulid(),
      Ysc.Ci.QueryExplain.Fixtures.now()
    )
  end
end
