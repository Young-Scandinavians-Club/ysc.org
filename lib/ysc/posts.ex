defmodule Ysc.Posts do
  @moduledoc """
  The Posts context.
  """

  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.Posts.Post
  alias Ysc.Posts.Comment
  alias YscWeb.Authorization.Policy
  alias Ysc.Accounts.User
  alias Ysc.Avatars.Avatar
  alias Ysc.Media.Image
  alias YscWeb.Authorization

  # Home / news cards: title, preview/excerpt, reading time, author identity,
  # cover. Omits `deleted_on` and `raw_body` (Trix source). Author skips
  # hashed_password / bios / Stripe ids that
  # `preload([{:author, :current_avatar}, :featured_image])` would SELECT.
  # Cards without `preview_text` excerpt `rendered_body`.
  @public_post_card_fields [
    :id,
    :title,
    :url_name,
    :preview_text,
    :rendered_body,
    :published_on,
    :board_position_at_publish,
    :image_id,
    :user_id,
    :featured_post,
    :comment_count,
    :inserted_at,
    :updated_at
  ]
  @public_feed_post_fields [
    :id,
    :title,
    :url_name,
    :preview_text,
    :rendered_body,
    :published_on,
    :inserted_at,
    :updated_at,
    :user_id
  ]
  @admin_post_list_fields [
    :id,
    :title,
    :url_name,
    :state,
    :featured_post,
    :published_on,
    :inserted_at,
    :comment_count,
    :user_id
  ]
  @public_post_author_fields [
    :id,
    :first_name,
    :last_name,
    :email,
    :most_connected_country,
    :current_avatar_id
  ]
  @public_post_author_name_fields [:id, :first_name, :last_name]
  # Admin dashboard "recent discussions": title + permalink. Omits `raw_body`.
  @latest_comment_post_fields [:id, :title, :url_name, :state]
  @public_post_avatar_fields [
    :id,
    :user_id,
    :processing_state,
    :thumb_path,
    :profile_path,
    :large_path
  ]
  @public_post_image_fields [
    :id,
    :title,
    :alt_text,
    :optimized_image_path,
    :raw_image_path,
    :thumbnail_path,
    :blur_hash
  ]

  def get_post(id, preloads \\ []) do
    case Ecto.ULID.cast(id) do
      {:ok, id} -> Repo.get(Post, id) |> Repo.preload(preloads)
      :error -> nil
    end
  end

  @doc """
  Loads posts by id in one query. Returns records in the same order as `ids`
  (including duplicates; skipping nil, invalid, and missing ids).
  """
  def list_posts_by_ids(ids, preloads \\ []) when is_list(ids) do
    ids =
      ids
      |> Enum.reject(&is_nil/1)
      |> Enum.flat_map(fn id ->
        case Ecto.ULID.cast(id) do
          {:ok, id} -> [id]
          :error -> []
        end
      end)

    if ids == [] do
      []
    else
      from(p in Post, where: p.id in ^ids)
      |> Repo.all()
      |> Repo.preload(preloads)
      |> order_records_by_ids(ids)
    end
  end

  defp order_records_by_ids(records, ids) do
    by_id = Map.new(records, &{&1.id, &1})

    Enum.flat_map(ids, fn id ->
      case Map.fetch(by_id, id) do
        {:ok, record} -> [record]
        :error -> []
      end
    end)
  end

  def get_post!(id) do
    case Ecto.ULID.cast(id) do
      {:ok, id} ->
        Repo.get!(Post, id)

      :error ->
        raise Ecto.NoResultsError, queryable: Post
    end
  end

  # Publish copies `author.board_position` onto the post. Keep it on the
  # author preload so a later `update_post/3` does not need a second User load.
  @editor_author_fields [:id, :first_name, :last_name, :board_position]

  @doc """
  Gets a post with the associations the admin post editor renders: its
  featured image, author and last editor. Raises like `get_post!/1`.

  Author and last editor skip hashed passwords, bios, and avatars.
  `author.board_position` stays so publish can stamp it without reloading.
  """
  def get_post_for_editor!(id) do
    id |> get_post!() |> Repo.preload(editor_preloads())
  end

  defp editor_preloads do
    [
      :featured_image,
      author: editor_author_preload_query(),
      updated_by: Ysc.Avatars.name_user_preload_query()
    ]
  end

  defp editor_author_preload_query do
    from(u in User, select: struct(u, ^@editor_author_fields))
  end

  def get_post_by_url_name(url_name, preloads \\ []) do
    Repo.get_by(Post, url_name: url_name) |> Repo.preload(preloads)
  end

  def get_post_by_url_name!(url_name) do
    Repo.get_by!(Post, url_name: url_name)
  end

  @doc """
  Returns a published post by id for public pages, or nil if missing or not published.

  Returns `nil` for invalid ULID values instead of raising `Ecto.Query.CastError`.

  Selects `Post.public_page_fields/0` so the post page never TOASTs
  `raw_body` (Trix source) and never loads admin-only columns. The page
  renders `rendered_body`. Author and featured image are slim-preloaded
  (no `hashed_password` / `upload_data`).
  """
  def get_public_post(id) do
    case Ecto.ULID.cast(id) do
      {:ok, id} ->
        id
        |> public_post_query()
        |> Repo.one()

      :error ->
        nil
    end
  end

  @doc """
  Returns a published post by url_name for public pages, or nil if missing or not published.

  See `get_public_post/1` for the column set.
  """
  def get_public_post_by_url_name(url_name) do
    url_name
    |> public_post_by_url_name_query()
    |> Repo.one()
  end

  @staff_preview_post_states [:draft]

  @doc """
  Returns a post for the public post page.

  Published posts are visible to everyone. Admins and volunteers may also preview
  draft posts on the public page layout.
  """
  def get_post_for_page(id, viewer) do
    case get_public_post(id) do
      %Post{} = post ->
        post

      nil ->
        get_staff_preview_post(id, viewer)
    end
  end

  @doc """
  Returns a post by url_name for the public post page.

  See `get_post_for_page/2`.
  """
  def get_post_for_page_by_url_name(url_name, viewer) do
    case get_public_post_by_url_name(url_name) do
      %Post{} = post ->
        post

      nil ->
        get_staff_preview_post_by_url_name(url_name, viewer)
    end
  end

  defp get_staff_preview_post(id, viewer) do
    if Authorization.can?(viewer, :post_read_unpublished) do
      case Ecto.ULID.cast(id) do
        {:ok, id} ->
          id
          |> staff_preview_post_query()
          |> Repo.one()

        :error ->
          nil
      end
    end
  end

  defp get_staff_preview_post_by_url_name(url_name, viewer) do
    if Authorization.can?(viewer, :post_read_unpublished) do
      url_name
      |> staff_preview_post_by_url_name_query()
      |> Repo.one()
    end
  end

  defp public_post_query(id) do
    from(p in Post, where: p.id == ^id and p.state == :published)
    |> public_post_page_query()
  end

  defp public_post_by_url_name_query(url_name) do
    from(p in Post, where: p.url_name == ^url_name and p.state == :published)
    |> public_post_page_query()
  end

  defp staff_preview_post_query(id) do
    from(p in Post,
      where: p.id == ^id and p.state in ^@staff_preview_post_states
    )
    |> public_post_page_query()
  end

  defp staff_preview_post_by_url_name_query(url_name) do
    from(p in Post,
      where: p.url_name == ^url_name and p.state in ^@staff_preview_post_states
    )
    |> public_post_page_query()
  end

  defp public_post_page_query(query) do
    query
    |> select([p], struct(p, ^Post.public_page_fields()))
    |> preload(
      author: ^public_post_author_query(),
      featured_image: ^public_post_image_query()
    )
  end

  def get_post_by_id_or_url_name(value) do
    case Ecto.ULID.cast(value) do
      {:ok, id} ->
        Repo.one(
          from p in Post, where: p.id == ^id, or_where: p.url_name == ^value
        )

      :error ->
        Repo.one(from p in Post, where: p.url_name == ^value)
    end
  end

  def get_featured_post() do
    Repo.one(
      from p in Post,
        where: p.state == :published,
        where: p.featured_post == true
    )
  end

  @doc """
  Featured published post for the public news page.

  Same column set as `list_posts/1` so the cache does not SELECT a full
  `users` / `images` row. Keep `get_featured_post/0` for admin pin/unpin,
  which updates the full row.
  """
  def get_featured_post_for_listing do
    from(p in Post,
      where: p.state == :published,
      where: p.featured_post == true
    )
    |> public_post_card_query()
    |> Repo.one()
  end

  def count_published_posts() do
    Post
    |> where(state: :published)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Counts posts that have a publish date, whatever their current state.

  The admin dashboard's "published" tile. It is deliberately not
  `count_published_posts/0`, which counts by `:published` state.

  Wraps `post_stats/0`. Do not pair this with `count_draft_posts/0` on the
  volunteer dashboard — that re-runs the combined query.
  """
  def count_posts_with_publish_date do
    {with_publish_date, _drafts} = post_stats()
    with_publish_date
  end

  @doc """
  Counts posts still in the `:draft` state.

  Wraps `post_stats/0`. Do not pair this with `count_posts_with_publish_date/0`
  on the volunteer dashboard — that re-runs the combined query.
  """
  def count_draft_posts do
    {_with_publish_date, drafts} = post_stats()
    drafts
  end

  @doc """
  Returns `{with_publish_date, drafts}` for the volunteer dashboard.

  `with_publish_date` is any post with a `published_on` timestamp, whatever
  its current state. `drafts` is posts still in `:draft`. One `COUNT` with
  `FILTER` instead of two sequential scans of `posts`.
  """
  def post_stats do
    %{with_publish_date: with_publish_date, drafts: drafts} =
      Repo.one!(post_stats_query())

    {with_publish_date, drafts}
  end

  @doc false
  def post_stats_query do
    from(p in Post,
      select: %{
        with_publish_date: count(p.id) |> filter(not is_nil(p.published_on)),
        drafts: count(p.id) |> filter(p.state == :draft)
      }
    )
  end

  def list_posts(nil, limit) do
    from(p in Post,
      where: p.state == :published,
      where: p.featured_post == false,
      order_by: [desc: p.published_on],
      limit: ^limit
    )
    |> public_post_card_query()
    |> Repo.all()
  end

  def list_posts(%DateTime{} = cursor, limit) do
    from(p in Post,
      where: p.state == :published,
      where: p.featured_post == false,
      where: p.published_on < ^cursor,
      order_by: [desc: p.published_on],
      limit: ^limit
    )
    |> public_post_card_query()
    |> Repo.all()
  end

  def list_posts(limit) when is_integer(limit), do: list_posts(nil, limit)

  @doc """
  Published posts for Atom feeds: includes featured posts, newest first by publish time.

  Keeps `rendered_body` for entry HTML and summary fallback. Omits `raw_body`
  (Trix source), cover images, and author columns the feed never renders.
  """
  def list_recent_published_posts_for_feed(limit \\ 50) do
    from(p in Post,
      where: p.state == :published,
      order_by: [
        desc: fragment("COALESCE(?, ?)", p.published_on, p.inserted_at)
      ],
      limit: ^limit,
      select: struct(p, ^@public_feed_post_fields),
      preload: [author: ^public_post_author_name_query()]
    )
    |> Repo.all()
  end

  def list_posts_paginated(params, opts \\ []) do
    opts = normalize_list_posts_opts(opts)
    date_from = Keyword.get(opts, :date_from, "")
    date_to = Keyword.get(opts, :date_to, "")
    search_term = Keyword.get(opts, :search_term)

    query =
      if search_term in [nil, ""] do
        Post
        |> where([p], p.state not in [:deleted])
        |> maybe_filter_posted_from(date_from)
        |> maybe_filter_posted_to(date_to)
        |> join(:left, [p], u in assoc(p, :author), as: :author)
        |> select([p], struct(p, ^@admin_post_list_fields))
        |> preload(author: ^Ysc.Avatars.chip_user_preload_query())
      else
        search_term = String.trim(search_term)

        fuzzy_search_posts(search_term)
        |> maybe_filter_posted_from(date_from)
        |> maybe_filter_posted_to(date_to)
      end

    query
    |> Flop.validate_and_run(params, for: Post)
  end

  defp normalize_list_posts_opts(search_term)
       when is_binary(search_term) or is_nil(search_term),
       do: [search_term: search_term]

  defp normalize_list_posts_opts(opts) when is_list(opts), do: opts

  defp maybe_filter_posted_from(query, ""), do: query

  defp maybe_filter_posted_from(query, date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, date} ->
        datetime = DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
        where(query, [p], p.inserted_at >= ^datetime)

      _ ->
        query
    end
  end

  defp maybe_filter_posted_to(query, ""), do: query

  defp maybe_filter_posted_to(query, date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, date} ->
        datetime = DateTime.new!(date, ~T[23:59:59], "Etc/UTC")
        where(query, [p], p.inserted_at <= ^datetime)

      _ ->
        query
    end
  end

  defp fuzzy_search_posts(search_term) do
    search_like = "%" <> Ysc.Text.escape_like(search_term) <> "%"

    from(p in Post,
      left_join: u in assoc(p, :author),
      as: :author,
      where:
        p.state not in [:deleted] and
          (ilike(p.title, ^search_like) or
             ilike(coalesce(p.preview_text, ""), ^search_like) or
             (not is_nil(u.id) and
                (ilike(coalesce(u.first_name, ""), ^search_like) or
                   ilike(coalesce(u.last_name, ""), ^search_like) or
                   ilike(
                     fragment(
                       "coalesce(?, '') || ' ' || coalesce(?, '')",
                       u.first_name,
                       u.last_name
                     ),
                     ^search_like
                   )))),
      select: struct(p, ^@admin_post_list_fields),
      preload: [author: ^Ysc.Avatars.chip_user_preload_query()]
    )
  end

  defp public_post_card_query(query) do
    query
    |> select([p], struct(p, ^@public_post_card_fields))
    |> preload(
      author: ^public_post_author_query(),
      featured_image: ^public_post_image_query()
    )
  end

  defp public_post_author_query do
    from(u in User,
      select: struct(u, ^@public_post_author_fields),
      preload: [current_avatar: ^public_post_avatar_query()]
    )
  end

  defp public_post_author_name_query do
    from(u in User, select: struct(u, ^@public_post_author_name_fields))
  end

  defp comment_author_query do
    from(u in User, select: struct(u, ^@public_post_author_fields))
  end

  defp latest_comment_post_query do
    from(p in Post, select: struct(p, ^@latest_comment_post_fields))
  end

  defp comments_for_post_query(post_id) do
    from(c in Comment,
      where: c.post_id == ^post_id,
      order_by: [desc: :inserted_at]
    )
  end

  defp latest_comments_query(limit) do
    from(c in Comment,
      join: p in Post,
      on: c.post_id == p.id,
      where: p.state == :published,
      preload: [
        author: ^public_post_author_name_query(),
        post: ^latest_comment_post_query()
      ],
      order_by: [desc: c.inserted_at],
      limit: ^limit
    )
  end

  defp preload_comment_assocs(nil, _preloads), do: nil
  defp preload_comment_assocs(comments, []), do: comments

  defp preload_comment_assocs(comments, preloads) do
    Repo.preload(comments, slim_comment_preloads(preloads))
  end

  defp slim_comment_preloads(preloads) when is_list(preloads) do
    Enum.map(preloads, &slim_comment_preload/1)
  end

  defp slim_comment_preload(:author), do: {:author, comment_author_query()}

  defp slim_comment_preload({:author, :current_avatar}),
    do: {:author, public_post_author_query()}

  defp slim_comment_preload(other), do: other

  defp public_post_avatar_query do
    from(a in Avatar, select: struct(a, ^@public_post_avatar_fields))
  end

  defp public_post_image_query do
    from(i in Image, select: struct(i, ^@public_post_image_fields))
  end

  def update_post(post, params, %User{} = current_user, opts \\ []) do
    with :ok <- Policy.authorize(:post_update, current_user, post) do
      params = maybe_set_board_position_at_publish(post, params)
      was_public? = published_in_db?(post)

      result =
        post
        |> Post.update_post_changeset(params, opts)
        |> Ecto.Changeset.put_change(:updated_by_id, current_user.id)
        |> Repo.update()

      maybe_invalidate_public_post_cache(result, was_public?)
      result
    end
  end

  @doc """
  Soft-deletes a draft post.

  Published posts must be unpublished (or left published) rather than deleted
  from the editor, matching the posts-list delete affordance. Prevents
  volunteers from wiping live Club News via the editor menu (Finding 62).
  """
  def soft_delete_post(%Post{} = post, %User{} = current_user) do
    if post.state == :draft do
      update_post(
        post,
        %{
          state: :deleted,
          deleted_on: Timex.now(),
          published_on: nil,
          featured_post: false
        },
        current_user
      )
    else
      {:error, :invalid_state}
    end
  end

  @doc """
  Restores a soft-deleted post back to draft.

  Only deleted posts can be restored. `restore-post` used to apply this
  transition to any state, so a volunteer could unpublish live Club News and
  then `delete-post` it (Finding 62 only blocked delete while `state` was
  still `:published`) — Finding 69.
  """
  def restore_post(%Post{} = post, %User{} = current_user) do
    if post.state == :deleted do
      update_post(
        post,
        %{
          state: :draft,
          published_on: nil,
          deleted_on: nil,
          featured_post: false
        },
        current_user
      )
    else
      {:error, :invalid_state}
    end
  end

  @doc """
  Updates editorial post fields from the admin editor auto-save path.

  Ignores mass-assigned lifecycle controls (`state`, `published_on`, `deleted_on`,
  `featured_post`, etc.).
  """
  def update_post_editor(post, params, %User{} = current_user, opts \\ []) do
    with :ok <- Policy.authorize(:post_update, current_user, post) do
      was_public? = published_in_db?(post)

      result =
        post
        |> Post.editor_changeset(params, opts)
        |> Ecto.Changeset.put_change(:updated_by_id, current_user.id)
        |> Repo.update()

      maybe_invalidate_public_post_cache(result, was_public?)
      result
    end
  end

  defp maybe_set_board_position_at_publish(post, params) do
    new_state = Map.get(params, "state") || Map.get(params, :state)

    going_published =
      new_state in ["published", :published] && post.state != :published

    already_set =
      Map.has_key?(params, "board_position_at_publish") ||
        Map.has_key?(params, :board_position_at_publish)

    if going_published && !already_set do
      post = Repo.preload(post, :author)
      position = post.author && post.author.board_position
      position_str = if position, do: to_string(position), else: nil

      # Use same key type as params so Ecto.Changeset.cast does not get mixed keys
      key =
        if Map.has_key?(params, :state),
          do: :board_position_at_publish,
          else: "board_position_at_publish"

      Map.put(params, key, position_str)
    else
      params
    end
  end

  def create_post(params, %User{} = current_user) do
    with :ok <- Policy.authorize(:post_create, current_user) do
      new_params =
        params
        |> Map.drop(["rendered_body", :rendered_body])
        |> Map.put("user_id", current_user.id)
        |> put_scrubbed_rendered_body()

      result =
        Post.new_post_changeset(%Post{}, new_params)
        |> Ecto.Changeset.put_change(:updated_by_id, current_user.id)
        |> Repo.insert()

      maybe_invalidate_public_post_cache(result)
      result
    end
  end

  defp put_scrubbed_rendered_body(params) do
    raw = Map.get(params, "raw_body") || Map.get(params, :raw_body)

    if is_binary(raw) do
      rendered = Ysc.Html.Trix.scrub(raw)

      params
      |> Map.put("rendered_body", rendered)
      |> maybe_put_atom_rendered_body(params, rendered)
    else
      params
    end
  end

  defp maybe_put_atom_rendered_body(params, original, rendered) do
    if Map.has_key?(original, :raw_body) do
      Map.put(params, :rendered_body, rendered)
    else
      params
    end
  end

  def get_comment!(comment_id, preloads \\ []) do
    comment = Repo.one(from(c in Comment, where: c.id == ^comment_id))
    preload_comment_assocs(comment, preloads)
  end

  def get_comments_for_post(post_id, preloads \\ []) do
    post_id
    |> comments_for_post_query()
    |> Repo.all()
    |> preload_comment_assocs(preloads)
  end

  @doc """
  Gets the latest comments across published posts for the admin dashboard.

  Author is first/last name only (no `hashed_password`). The post select is
  the permalink fields the dashboard renders — not `raw_body` or the unused
  post author.
  """
  def get_latest_comments(limit \\ 5) do
    limit
    |> latest_comments_query()
    |> Repo.all()
  end

  def sort_comments_for_render(comments) do
    replies =
      Enum.reduce(comments, %{}, fn entry, acc ->
        case entry.comment_id do
          nil ->
            acc

          value ->
            current = Map.get(acc, value, [])
            Map.put(acc, value, [entry | current])
        end
      end)

    Enum.reduce(comments, [], fn entry, acc ->
      case entry.comment_id do
        nil ->
          acc ++ [entry | Map.get(replies, entry.id, [])]

        _ ->
          acc
      end
    end)
  end

  def get_insert_index_for_comment(%Comment{comment_id: nil}), do: 0

  def get_insert_index_for_comment(%Comment{} = new_comment) do
    reply_to_id = new_comment.comment_id
    reply_counts = reply_counts(new_comment.post_id)

    root_comments_before =
      top_level_comments_before(reply_to_id, new_comment.post_id)

    Enum.reduce(reply_counts, 0, fn [c_id, reply_count], acc ->
      if c_id > reply_to_id do
        acc + reply_count
      else
        acc
      end
    end) + root_comments_before + 1
  end

  defp reply_counts(post_id) do
    Repo.all(
      from c in Comment,
        select: [c.comment_id, count(c.comment_id)],
        where: c.post_id == ^post_id,
        where: not is_nil(c.comment_id),
        group_by: c.comment_id,
        order_by: [{:desc, c.comment_id}]
    )
  end

  defp top_level_comments_before(comment_id, post_id) do
    Repo.one(
      from c in Comment,
        select: count(c.id),
        where: c.post_id == ^post_id,
        where: c.id > ^comment_id,
        where: is_nil(c.comment_id)
    )
  end

  def add_comment_to_post(params, %User{} = author) do
    corrected_params =
      params
      |> Map.put("user_id", author.id)

    # Finding 63: only published posts accept public comments. Draft/deleted
    # targets must not gain comment rows via a forged post_id.
    with post_id when is_binary(post_id) <- corrected_params["post_id"],
         %Post{state: :published} <- get_post(post_id) do
      Repo.transaction(add_comment_to_post_multi(corrected_params))
      |> case do
        {:ok, %{new_comment: comment, updated_post: post}} ->
          Ysc.Posts.CommentNotifications.notify(post, comment, author)
          {:ok, comment} |> broadcast_change("new_comment")

        {:error, _, changeset, _} ->
          {:error, changeset}
      end
    else
      _ -> {:error, :post_not_commentable}
    end
  end

  @dialyzer {:nowarn_function, add_comment_to_post_multi: 1}
  defp add_comment_to_post_multi(params) do
    changeset = Comment.new_comment_changeset(%Comment{}, params)

    Ecto.Multi.new()
    |> Ecto.Multi.run(:post, fn _repo, _ ->
      get_post_with_lock(params["post_id"])
    end)
    |> Ecto.Multi.insert(:new_comment, fn _ ->
      changeset
    end)
    |> Ecto.Multi.update(:updated_post, fn %{post: post} ->
      post
      |> Post.update_comment_count_changeset(%{
        "comment_count" => post.comment_count + 1
      })
    end)
  end

  defp get_post_with_lock(post_id) do
    {:ok,
     from(p in Post,
       lock: fragment("FOR UPDATE OF ?", p),
       where: p.id == ^post_id
     )
     |> Repo.one()}
  end

  def count_posts_with_url_name(url_name) do
    search_term = "#{url_name}-%"

    Repo.one(
      from p in Post,
        select: count(p.id),
        where: p.url_name == ^url_name,
        or_where: ilike(p.url_name, ^search_term)
    )
  end

  def get_all_authors() do
    from(
      post in Post,
      left_join: user in assoc(post, :author),
      distinct: post.user_id,
      select: %{
        "user_id" => post.user_id,
        "author_first" => user.first_name,
        "author_last" => user.last_name
      },
      order_by: [{:desc, user.first_name}]
    )
    |> Repo.all()
    |> format_authors()
  end

  def post_topic(post_id) do
    "post-updates:#{post_id}"
  end

  defp broadcast_change({:ok, result}, event) do
    YscWeb.Endpoint.broadcast(post_topic(result.post_id), event, result)

    {:ok, result}
  end

  defp format_authors(result) do
    result
    |> Enum.reduce([], fn entry, acc ->
      [{name_format(entry), entry["user_id"]} | acc]
    end)
  end

  defp name_format(%{"author_first" => first, "author_last" => last}) do
    "#{String.capitalize(first)} #{String.downcase(last)}"
  end

  @doc """
  Invalidates cached public post pages and list slices on every node when a
  post uses `image_id`, e.g. after the image is edited or finishes processing.
  """
  def invalidate_caches_for_image(image_id) when is_binary(image_id) do
    if Repo.exists?(post_using_image_query(image_id)) do
      Ysc.PublicContentCache.invalidate_posts()
    end

    :ok
  end

  def invalidate_caches_for_image(_), do: :ok

  # Callers (the admin editor autosave) pass `%Post{id: id}` stubs, so the
  # struct's `state` can't tell whether the post was live before the update.
  defp published_in_db?(%Post{id: id}) do
    is_binary(id) and Repo.exists?(published_post_by_id_query(id))
  end

  defp post_using_image_query(image_id) do
    from(p in Post, where: p.image_id == ^image_id)
  end

  defp published_post_by_id_query(id) do
    from(p in Post, where: p.id == ^id and p.state == :published)
  end

  defp maybe_invalidate_public_post_cache(result, was_public? \\ false)

  defp maybe_invalidate_public_post_cache({:ok, %Post{} = post}, was_public?) do
    # Page caches hold drafts for staff previews, so any write invalidates
    # them; list slices only ever contain published posts.
    if was_public? or post.state == :published do
      Ysc.PublicContentCache.invalidate_posts()
    else
      Ysc.PublicContentCache.invalidate_post_pages()
    end

    {:ok, post}
  end

  defp maybe_invalidate_public_post_cache(other, _), do: other

  @doc false
  def ci_query_explain_query do
    limit = 50

    from(p in Post,
      where: p.state == :published,
      order_by: [
        desc: fragment("COALESCE(?, ?)", p.published_on, p.inserted_at)
      ],
      limit: ^limit
    )
  end

  @doc false
  def ci_query_explain_list_posts_query do
    from(p in Post,
      where: p.state == :published,
      where: p.featured_post == false,
      order_by: [desc: p.published_on],
      limit: 10
    )
    |> public_post_card_query()
  end

  @doc false
  def ci_query_explain_featured_post_for_listing_query do
    from(p in Post,
      where: p.state == :published,
      where: p.featured_post == true
    )
    |> public_post_card_query()
  end

  @doc false
  def ci_query_explain_list_recent_published_posts_for_feed_query do
    from(p in Post,
      where: p.state == :published,
      order_by: [
        desc: fragment("COALESCE(?, ?)", p.published_on, p.inserted_at)
      ],
      limit: 50,
      select: struct(p, ^@public_feed_post_fields),
      preload: [author: ^public_post_author_name_query()]
    )
  end

  @doc false
  def ci_query_explain_post_using_image_query do
    post_using_image_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_published_post_by_id_query do
    published_post_by_id_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_public_post_query do
    public_post_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_public_post_by_url_name_query do
    public_post_by_url_name_query("ci-post")
  end

  @doc false
  def ci_query_explain_staff_preview_post_query do
    staff_preview_post_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_post_for_editor_query do
    from(p in Post,
      where: p.id == ^Ysc.Ci.QueryExplain.Fixtures.ulid(),
      preload: [
        :featured_image,
        author: ^editor_author_preload_query(),
        updated_by: ^Ysc.Avatars.name_user_preload_query()
      ]
    )
  end

  @doc false
  def ci_query_explain_post_stats_query, do: post_stats_query()

  @doc false
  def ci_query_explain_comments_for_post_query do
    comments_for_post_query(Ysc.Ci.QueryExplain.Fixtures.ulid())
  end

  @doc false
  def ci_query_explain_latest_comments_query do
    latest_comments_query(5)
  end
end
