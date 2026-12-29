defmodule Ysc.Social do
  @moduledoc """
  Shares news posts to the club's Facebook page and Instagram account.

  An admin picks the networks and edits the captions in the post
  editor. Each network gets its own `Ysc.Social.Share`, sent in the background
  by `YscWeb.Workers.SocialShareWorker`, so one can fail without the other.
  """

  import Ecto.Query, warn: false

  alias Ysc.Accounts.User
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

  @doc "True when the page is connected and `user` may post to it."
  def available_to?(user),
    do: enabled?() and Policy.authorize(:post_share, user) == :ok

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

  @doc "The post's shares, as a map keyed by platform."
  def shares_by_platform(nil), do: %{}

  def shares_by_platform(post_id) do
    from(s in Share, where: s.post_id == ^post_id)
    |> Repo.all()
    |> Map.new(&{&1.platform, &1})
  end

  @doc "Public address of a post."
  def post_url(%Post{} = post),
    do: SEO.absolute_url("/posts/#{post.url_name || post.id}")

  @doc """
  Suggested caption per platform. Facebook shows a card that links to the post;
  Instagram has no links, so its caption spells out the address.
  """
  def default_captions(%Post{} = post) do
    text =
      [post.title, excerpt(post)]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join("\n\n")

    address = post |> post_url() |> String.replace(~r{^https?://}, "")

    %{
      "facebook" => text,
      "instagram" => "#{text}\n\nRead more at #{address}"
    }
  end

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
  Queues a published post for the platforms in `captions` (platform to caption).

  Platforms the post was already shared to, or is being shared to, are left
  alone. Either every new share is queued or none is.
  """
  def share_post(%Post{} = post, captions, %User{} = user) do
    with :ok <- Policy.authorize(:post_share, user, post),
         :ok <- ensure_published(post) do
      Repo.transaction(fn ->
        captions
        |> Enum.sort()
        |> Enum.flat_map(fn {platform, caption} ->
          queue_share(post, platform, caption, user)
        end)
      end)
    end
  end

  defp ensure_published(%Post{state: :published}), do: :ok
  defp ensure_published(_), do: {:error, :not_published}

  defp queue_share(post, platform, caption, user) do
    existing =
      Repo.one(
        from s in Share,
          where: s.post_id == ^post.id and s.platform == ^platform,
          lock: "FOR UPDATE"
      )

    if Share.sendable?(existing) do
      share =
        (existing || %Share{post_id: post.id, platform: platform})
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

  @doc "Loads a share with the post and image the worker needs."
  def get_share(id) do
    Share |> Repo.get(id) |> Repo.preload(post: :featured_image)
  end

  @doc "Records progress on a share and tells open editors about it."
  def update_share(%Share{} = share, attrs) do
    share = share |> Share.progress_changeset(attrs) |> Repo.update!()

    YscWeb.Endpoint.broadcast(
      "post_saved:#{share.post_id}",
      "share_updated",
      share.id
    )

    share
  end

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
