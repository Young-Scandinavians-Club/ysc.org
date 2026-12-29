defmodule Ysc.Social do
  @moduledoc """
  Shares news posts and events to the club's Facebook page and Instagram account.

  An admin picks the networks and edits the captions in the post or event
  editor. Events become ordinary posts that link to the event page, never
  Facebook events: sign-ups happen on the website. Each network gets its own
  `Ysc.Social.Share`, sent in the background by
  `YscWeb.Workers.SocialShareWorker`, so one can fail without the other.
  """

  import Ecto.Query, warn: false

  alias Ysc.Accounts.User
  alias Ysc.Events
  alias Ysc.Events.DateTimeFormatter
  alias Ysc.Events.Event
  alias Ysc.Events.EventDateTime
  alias Ysc.Posts.Post
  alias Ysc.Repo
  alias Ysc.Social.MetaClient
  alias Ysc.Social.Share
  alias YscWeb.Authorization.Policy
  alias YscWeb.PlainText
  alias YscWeb.SEO
  alias YscWeb.Workers.SocialShareWorker

  @excerpt_length 400

  @doc "True when the Facebook page is connected."
  defdelegate enabled?, to: MetaClient, as: :configured?

  @doc "True when the page is connected and `user` may share posts / events to it."
  def available_to?(user, kind) when kind in [:post, :event],
    do: enabled?() and Policy.authorize(share_action(kind), user) == :ok

  defp share_action(:post), do: :post_share
  defp share_action(:event), do: :event_share

  defdelegate platforms, to: Share
  defdelegate sendable?(share), to: Share
  defdelegate stalled?(share), to: Share

  def platform_name("facebook"), do: "Facebook"
  def platform_name("instagram"), do: "Instagram"

  @doc "Form fields for choosing a platform and for its caption."
  def platform_field("facebook"), do: :facebook
  def platform_field("instagram"), do: :instagram

  def caption_field("facebook"), do: :facebook_caption
  def caption_field("instagram"), do: :instagram_caption

  @doc "The shares of a post or event, as a map keyed by platform."
  def shares_by_platform(%{id: nil}), do: %{}

  def shares_by_platform(subject) do
    from(s in Share, where: ^subject_key(subject))
    |> Repo.all()
    |> Map.new(&{&1.platform, &1})
  end

  defp subject_key(%Post{id: id}), do: [post_id: id]
  defp subject_key(%Event{id: id}), do: [event_id: id]

  @doc "Public address of a post or event."
  def page_url(%Post{} = post),
    do: SEO.absolute_url("/posts/#{post.url_name || post.id}")

  def page_url(%Event{} = event), do: SEO.absolute_url("/events/#{event.id}")

  @doc """
  Suggested caption per platform. Facebook links addresses and shows a card for
  the page. Instagram has no links, so its captions name an address people can
  type: a post's own, or the list of events, as an event's address is an id.
  """
  def default_captions(%Post{} = post) do
    text = paragraphs([post.title, excerpt(post)])

    %{
      "facebook" => text,
      "instagram" => "#{text}\n\nRead more at #{typed_address(page_url(post))}"
    }
  end

  def default_captions(%Event{} = event) do
    text =
      paragraphs([
        event.title,
        [
          DateTimeFormatter.format_event_start(event, default: nil),
          event_place(event)
        ]
        |> Enum.reject(&blank?/1)
        |> Enum.join("\n"),
        event.description
      ])

    invitation = event_invitation(event)
    events_address = "/events" |> SEO.absolute_url() |> typed_address()

    %{
      "facebook" => "#{text}\n\n#{invitation}: #{page_url(event)}",
      "instagram" => "#{text}\n\n#{invitation} at #{events_address}"
    }
  end

  defp event_place(event) do
    if blank?(event.location_name),
      do: event.address,
      else: event.location_name
  end

  # Some events have no tickets on the website, or none yet.
  defp event_invitation(event) do
    cond do
      Event.tickets_tbd?(event) -> "Tickets coming soon. Details"
      Event.external_ticketing?(event) -> "Details and tickets"
      sells_tickets?(event) -> "Get your tickets"
      true -> "Details"
    end
  end

  defp sells_tickets?(event) do
    event.id
    |> Events.list_ticket_tiers_for_event()
    |> Enum.any?(&(&1.type not in [:donation, "donation"]))
  end

  defp paragraphs(parts),
    do: parts |> Enum.reject(&blank?/1) |> Enum.join("\n\n")

  defp blank?(text), do: is_nil(text) or String.trim(text) == ""

  defp typed_address(url), do: String.replace(url, ~r{^https?://}, "")

  @doc """
  Form errors for a map of platform to caption, e.g.
  `[instagram_caption: {"is too long", []}]`.
  """
  def caption_errors(captions) do
    Enum.flat_map(captions, fn {platform, caption} ->
      changeset = Share.request_changeset(%Share{platform: platform}, caption)

      for {:caption, error} <- changeset.errors,
          do: {caption_field(platform), error}
    end)
  end

  @doc """
  Queues a published post or event for the platforms in `captions` (platform to
  caption).

  Platforms it was already shared to, or is being shared to, are left alone.
  Either every new share is queued or none is.
  """
  def share(subject, captions, %User{} = user) do
    with :ok <- Policy.authorize(share_action(kind(subject)), user, subject),
         :ok <- ensure_shareable(subject) do
      Repo.transaction(fn ->
        captions
        |> Enum.sort()
        |> Enum.flat_map(fn {platform, caption} ->
          queue_share(subject, platform, caption, user)
        end)
      end)
    end
  end

  @doc "`:post` or `:event`."
  def kind(%Post{}), do: :post
  def kind(%Event{}), do: :event

  @doc "False for events that are over: there is nothing left to invite people to."
  def worth_sharing?(%Post{}), do: true
  def worth_sharing?(%Event{} = event), do: not EventDateTime.ended?(event)

  defp ensure_shareable(%{state: :published} = subject) do
    if worth_sharing?(subject), do: :ok, else: {:error, :ended}
  end

  defp ensure_shareable(_), do: {:error, :not_published}

  defp queue_share(subject, platform, caption, user) do
    key = subject_key(subject)

    existing =
      Repo.one(
        from s in Share,
          where: ^key,
          where: s.platform == ^platform,
          lock: "FOR UPDATE"
      )

    if Share.sendable?(existing) do
      share =
        (existing || struct!(Share, [platform: platform] ++ key))
        |> Share.request_changeset(caption)
        |> Ecto.Changeset.put_change(:requested_by_id, user.id)
        |> insert_or_rollback(&Repo.insert_or_update/1)

      cancel_old_jobs(share)

      %{share_id: share.id}
      |> SocialShareWorker.new()
      |> insert_or_rollback(&Oban.insert/1)

      [share]
    else
      []
    end
  end

  # A job cut off by a shutdown stays `executing` for hours. The worker's
  # uniqueness would match it, and nothing new would be queued.
  defp cancel_old_jobs(share) do
    worker = Oban.Worker.to_string(SocialShareWorker)

    {:ok, _count} =
      Oban.cancel_all_jobs(
        from j in Oban.Job,
          where: j.worker == ^worker,
          where: fragment("? @> ?", j.args, ^%{share_id: share.id})
      )
  end

  defp insert_or_rollback(changeset, insert) do
    case insert.(changeset) do
      {:ok, record} -> record
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  @doc "Loads a share with the post or event and the image the worker needs."
  def get_share(id) do
    Share
    |> Repo.get(id)
    |> Repo.preload(post: :featured_image, event: :cover_image)
  end

  @doc "The post or event of a share from `get_share/1`."
  def subject(%Share{post: %Post{} = post}), do: post
  def subject(%Share{event: %Event{} = event}), do: event

  @doc "Topic that announces progress (`\"share_updated\"`) on an event's shares."
  def event_topic(event_id), do: "event_shares:#{event_id}"

  @doc "Records progress on a share and tells open editors about it."
  def update_share(%Share{} = share, attrs) do
    share = share |> Share.progress_changeset(attrs) |> Repo.update!()

    YscWeb.Endpoint.broadcast(
      topic(share),
      "share_updated",
      share.id
    )

    share
  end

  defp topic(%Share{post_id: nil, event_id: event_id}),
    do: event_topic(event_id)

  defp topic(%Share{post_id: post_id}), do: "post_saved:#{post_id}"

  # Uploads in a post carry their file name and size as a caption.
  defp drop_attachments(html) when is_binary(html) do
    case Floki.parse_fragment(html) do
      {:ok, tree} ->
        tree
        |> Floki.traverse_and_update(fn
          {"figure", _attrs, _children} -> {"br", [], []}
          node -> node
        end)
        |> Floki.raw_html()

      {:error, _} ->
        nil
    end
  end

  defp drop_attachments(_), do: nil

  defp excerpt(post) do
    text =
      post
      |> Map.update!(:rendered_body, &drop_attachments/1)
      |> Map.put(:raw_body, nil)
      |> PlainText.from_post()
      |> String.replace(~r/\n{3,}/, "\n\n")
      |> String.trim()

    if String.length(text) > @excerpt_length do
      cut = String.slice(text, 0, @excerpt_length)
      # Drop the last, probably incomplete, word.
      String.replace(cut, ~r/\s+\S*\z/u, "") <> "…"
    else
      text
    end
  end
end
