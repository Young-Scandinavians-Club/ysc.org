defmodule YscWeb.AnalyticsTracker do
  @moduledoc """
  `on_mount` hook that counts views of public LiveViews with `Ysc.Analytics`.

  Counting happens over the LiveView socket, so crawlers that do not run
  JavaScript are never seen. Staff, impersonation sessions, bots and draft
  previews are not counted.

  For a counted page it assigns `:analytics_page`, which makes the app layout
  render the `Analytics` JS hook. That hook reports the view, scroll depth and
  sections seen.

  Apply buttons link to `/users/register?from=<button>` and the application
  page records the click when it opens. A click event from the browser would
  be lost: the link leaves this `live_session`, the page reloads and the
  socket closes before the server has stored it.

  Only add it to a `live_session` that also has
  `session: {YscWeb.ClientIP, :live_session, []}`, or every visitor behind the
  proxy shares one address.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView

  alias Ysc.Analytics
  alias Ysc.ReportingPeriods
  alias YscWeb.ClientIP

  # A page that reports more than this is not a person reading it.
  @max_events_per_socket 200

  def on_mount(:default, _params, session, socket) do
    socket = assign(socket, :analytics_page, nil)

    with true <- connected?(socket),
         %{} = visitor <- visitor(socket, session) do
      {:cont,
       socket
       |> put_private(:analytics, %{visitor: visitor, events: 0, views: %{}})
       |> attach_hook(:analytics_page, :handle_params, &handle_params/3)
       |> attach_hook(:analytics_events, :handle_event, &handle_event/3)}
    else
      _ -> {:cont, socket}
    end
  end

  @doc "Records an action for this socket's visitor, if they are counted."
  def record_action(socket, name, placement \\ "", subject_id \\ nil) do
    case socket.private do
      %{analytics: %{visitor: visitor}} ->
        Analytics.record_action(visitor, name, placement, subject_id)

      _ ->
        :ok
    end

    socket
  end

  defp visitor(socket, session) do
    user = socket.assigns[:current_user]
    user_agent = get_connect_info(socket, :user_agent)

    cond do
      socket.assigns[:impersonating?] -> nil
      user && user.role in [:admin, :volunteer] -> nil
      not Analytics.browser?(user_agent) -> nil
      true -> visitor_attrs(socket, session, user, user_agent)
    end
  end

  defp visitor_attrs(socket, session, user, user_agent) do
    %{
      ip:
        socket
        |> ClientIP.from_socket(session)
        |> :inet.ntoa()
        |> to_string(),
      user_agent: user_agent,
      audience: if(user, do: :member, else: :visitor)
    }
  end

  defp handle_params(params, uri, socket) do
    page = page(socket, params, URI.parse(uri))

    with %{name: "apply"} <- page,
         from when is_binary(from) <- params["from"],
         true <- from in Analytics.apply_placements() do
      record_action(socket, "apply_click", from)
    end

    {:cont, assign(socket, :analytics_page, page)}
  end

  defp page(socket, params, uri) do
    with name when is_binary(name) <- page_name(socket.view),
         false <- socket.assigns[:content_preview?] == true,
         {:ok, subject_id} <- subject_id(name, socket.assigns) do
      %{
        # Names the hook element: a patch within one page keeps it, so it is
        # one view; another page replaces it and is counted again.
        key: [name, subject_id] |> Enum.reject(&is_nil/1) |> Enum.join("-"),
        name: name,
        subject_id: subject_id,
        path: uri.path,
        host: uri.host,
        utm_source: string_param(params, "utm_source"),
        click_ids: Map.take(params, ["fbclid", "igshid", "igsh"]),
        utm_medium: string_param(params, "utm_medium"),
        utm_campaign: string_param(params, "utm_campaign")
      }
    else
      _ -> nil
    end
  end

  defp page_name(YscWeb.HomeLive), do: "home"
  defp page_name(YscWeb.EventsLive), do: "events"
  defp page_name(YscWeb.EventDetailsLive), do: "event"
  defp page_name(YscWeb.NewsLive), do: "news"
  defp page_name(YscWeb.PostLive), do: "post"
  defp page_name(YscWeb.UserRegistrationLive), do: "apply"
  defp page_name(YscWeb.UserLoginLive), do: "login"
  defp page_name(YscWeb.TahoeBookingLive), do: "tahoe"
  defp page_name(YscWeb.ClearLakeBookingLive), do: "clear_lake"
  defp page_name(YscWeb.ContactLive), do: "contact"
  defp page_name(YscWeb.VolunteerLive), do: "volunteer"
  defp page_name(_view), do: nil

  defp subject_id("event", %{event: %{id: id}}), do: {:ok, id}
  defp subject_id("post", %{post: %{id: id}}), do: {:ok, id}
  defp subject_id(name, _assigns) when name in ["event", "post"], do: :error
  defp subject_id(_name, _assigns), do: {:ok, nil}

  defp handle_event("analytics:" <> kind, params, socket) do
    %{events: events} = analytics = socket.private.analytics

    if events < @max_events_per_socket do
      analytics =
        record(kind, params, analytics, socket.assigns.analytics_page)

      {:halt,
       put_private(socket, :analytics, %{analytics | events: events + 1})}
    else
      {:halt, socket}
    end
  end

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  # Each view remembers the visitor hash it was stored with. The hash changes
  # at midnight, so progress on a page opened before then would otherwise no
  # longer match its view.
  defp record("view", %{"id" => id} = params, analytics, %{} = page) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> record_view(analytics, id, params, page)
      :error -> analytics
    end
  end

  defp record("progress", %{"id" => id} = params, analytics, _page) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %{"scroll" => scroll, "sections" => sections}
         when is_integer(scroll) and is_list(sections) <- params do
      # A socket that reconnected has forgotten its views; today's hash is
      # then the best guess.
      hash =
        Map.get_lazy(analytics.views, id, fn ->
          Analytics.visitor_hash(analytics.visitor, ReportingPeriods.today())
        end)

      Analytics.record_progress(hash, id, scroll, sections)
    end

    analytics
  end

  defp record(_kind, _params, analytics, _page), do: analytics

  defp record_view(analytics, id, params, page) do
    visitor = analytics.visitor
    referrer = referrer_host(params["referrer"])
    internal? = referrer == bare_host(page.host)
    hash = Analytics.visitor_hash(visitor, ReportingPeriods.today())

    Analytics.record_view(visitor, %{
      id: id,
      page: page.name,
      subject_id: page.subject_id,
      path: page.path,
      referrer_host: if(internal?, do: nil, else: referrer),
      utm_source:
        page.utm_source ||
          Analytics.inferred_source(visitor.user_agent, page.click_ids),
      utm_medium: page.utm_medium,
      utm_campaign: page.utm_campaign,
      entry: params["entry"] == true and not internal?
    })

    put_in(analytics, [:views, id], hash)
  end

  defp referrer_host(referrer) when is_binary(referrer) do
    case URI.new(referrer) do
      {:ok, %URI{host: host}} when is_binary(host) and host != "" ->
        bare_host(host)

      _ ->
        nil
    end
  end

  defp referrer_host(_), do: nil

  defp bare_host(nil), do: nil

  defp bare_host(host),
    do: host |> String.downcase() |> String.replace_prefix("www.", "")

  defp string_param(params, key) when is_map(params) do
    case params[key] do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  defp string_param(_params, _key), do: nil
end
