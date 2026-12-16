defmodule YscWeb.AdminPostsLive do
  alias Ysc.Accounts.UserDisplay
  alias Ysc.Posts.Post
  alias Ysc.Analytics
  alias YscWeb.Admin.EditingPresence
  alias YscWeb.Admin.SiteTraffic
  alias YscWeb.AdminBadgeHelpers

  use YscWeb, :admin_live_view

  import YscWeb.CoreComponents
  alias Phoenix.LiveView.JS

  alias Ysc.Posts
  alias YscWeb.AdminFlopHelpers

  # Refreshed rows must carry the same slim author + avatar as a fresh list load.
  @row_preloads [author: Ysc.Avatars.chip_user_preload_query()]

  def render(assigns) do
    ~H"""
    <.side_menu
      active_page={@active_page}
      user={@current_user}
      role={@admin_role}
    >
      <.admin_page_header
        help_topic="posts/publish"
        help_label="How to publish a post"
        help_role={@admin_role}
      >
        Posts
        <:actions>
          <.button id="admin-posts-new-post" navigate={~p"/admin/posts/new"}>
            <.icon name="hero-document-plus" class="w-5 h-5" /> New Post
          </.button>
        </:actions>
      </.admin_page_header>

      <div class="w-full pt-4">
        <div>
          <.admin_search_bar
            id="posts-search-form"
            input_id="posts-search-input"
            name="q"
            value={@search_query}
            placeholder="Search by post title..."
            on_change="search"
            phx-submit="search"
          />
        </div>

        <div class="py-6 w-full">
          <div
            id="admin-post-filters"
            class="pb-4 flex flex-wrap items-center gap-3"
          >
            <.admin_filter_dropdown
              id="filter-posts-dropdown"
              clear_patch={~p"/admin/posts"}
              clear_id="admin-posts-clear-filters"
            >
              <.filter_form
                :if={@meta}
                fields={post_filter_fields(@author_filter)}
                meta={@meta}
                id="posts-filter-form"
              >
                <.admin_filter_date_range
                  id="filter-posts"
                  label="Date Posted"
                  date_from={@date_from}
                  date_to={@date_to}
                />
              </.filter_form>
            </.admin_filter_dropdown>

            <.admin_list_summary
              id="admin-posts-summary"
              meta={@meta}
              params={@params}
              path={~p"/admin/posts"}
              fields={post_filter_fields(@author_filter)}
              noun="post"
              date_label="Date posted"
              date_from={@date_from}
              date_to={@date_to}
            />
          </div>

          <.admin_table_skeleton
            :if={is_nil(@meta)}
            id="admin-posts-loading"
            rows={8}
            columns={4}
          />

          <div :if={@meta}>
            <%!-- Mobile Card View --%>
            <%!-- Cards use post_list, not @streams.posts. Flop.Phoenix.table
                 consumes that stream, so stream diffs never update card DOM. --%>
            <.admin_mobile_list id="admin-posts-mobile">
              <.admin_mobile_list_card
                :for={post <- @post_list}
                id={"admin-post-card-#{post.id}"}
                clickable
                phx-click={JS.navigate(~p"/admin/posts/#{post.id}")}
              >
                <div class="flex items-start justify-between mb-3">
                  <div class="flex-1 min-w-0">
                    <div class="mb-1 flex items-center gap-1.5 min-w-0">
                      <h3 class="text-base text-zinc-900 flex items-center gap-1.5 min-w-0 type-subhead">
                        <.icon
                          :if={post.featured_post}
                          name="hero-star-solid"
                          class="h-4 w-4 shrink-0 text-yellow-500"
                        />
                        <span class="truncate">{post.title}</span>
                      </h3>
                      <.presence_avatars editors={@editors_by_post[post.id] || []} />
                    </div>
                    <div class="flex items-center gap-2 flex-wrap">
                      <span class="text-sm text-zinc-600">
                        {UserDisplay.full_name(post.author)}
                      </span>
                      <span class="text-zinc-400">•</span>
                      <span class="text-sm text-zinc-600">
                        {Timex.format!(post.inserted_at, "{Mshort} {D}, {YYYY}")}
                      </span>
                    </div>
                  </div>
                  <.post_actions_dropdown
                    post={post}
                    menu_id={"post-actions-mob-#{post.id}"}
                  />
                </div>

                <div class="flex items-start gap-2 mb-3">
                  <span class="text-sm text-zinc-600">Views (30 days):</span>
                  <SiteTraffic.view_count counts={@view_counts[post.id]} />
                </div>

                <div class="flex items-center justify-between">
                  <div class="flex items-center gap-3">
                    <.tooltip
                      :if={post.published_on != nil}
                      tooltip_text={
                        Timex.format!(post.published_on, "%b %e, %Y", :strftime)
                      }
                    >
                      <.badge type={
                        AdminBadgeHelpers.post_state_badge_type(post.state)
                      }>
                        {String.capitalize("#{post.state}")}
                      </.badge>
                    </.tooltip>

                    <.badge
                      :if={post.published_on == nil}
                      type={AdminBadgeHelpers.post_state_badge_type(post.state)}
                    >
                      {String.capitalize("#{post.state}")}
                    </.badge>

                    <span
                      :if={post.comment_count > 0}
                      class="flex items-center gap-1 text-zinc-600 text-sm"
                    >
                      <.icon name="hero-chat-bubble-oval-left" class="w-4 h-4" />
                      {post.comment_count}
                    </span>
                  </div>
                </div>
              </.admin_mobile_list_card>
              <%!-- Mobile Pagination --%>
              <div class="pt-4">
                <.admin_flop_pagination
                  meta={@meta}
                  path={~p"/admin/posts?#{non_flop_params(@params)}"}
                  density={:compact}
                />
              </div>
            </.admin_mobile_list>
            <%!-- Desktop Table View --%>
            <div class="hidden md:block">
              <Flop.Phoenix.table
                id="admin_posts_list"
                items={@streams.posts}
                meta={@meta}
                path={~p"/admin/posts?#{non_flop_params(@params)}"}
                row_click={
                  fn {_, post} -> JS.navigate(~p"/admin/posts/#{post.id}") end
                }
                opts={[tbody_tr_attrs: [class: "cursor-pointer"]]}
              >
                <:col :let={{_, post}} label="Title" field={:title}>
                  <div class="text-sm font-semibold flex items-center gap-1.5">
                    <.icon
                      :if={post.featured_post}
                      name="hero-star-solid"
                      class="h-4 w-4 shrink-0 text-yellow-500"
                    />
                    <span>
                      {post.title}
                      <span
                        :if={post.comment_count > 0}
                        class="relative text-zinc-600 ml-2 rounded-sm px-2 py-1 text-sm"
                      >
                        <.icon
                          name="hero-chat-bubble-oval-left"
                          class="w-4 h-4 -mt-0.5"
                        />
                        {post.comment_count}
                      </span>
                    </span>
                    <.presence_avatars editors={@editors_by_post[post.id] || []} />
                  </div>
                </:col>

                <:col :let={{_, post}} label="Views (30 days)">
                  <SiteTraffic.view_count counts={@view_counts[post.id]} />
                </:col>

                <:col :let={{_, post}} label="Status" field={:state}>
                  <.tooltip
                    :if={post.published_on != nil}
                    tooltip_text={
                      Timex.format!(post.published_on, "%b %e, %Y", :strftime)
                    }
                  >
                    <.badge type={
                      AdminBadgeHelpers.post_state_badge_type(post.state)
                    }>
                      {String.capitalize("#{post.state}")}
                    </.badge>
                  </.tooltip>

                  <.badge
                    :if={post.published_on == nil}
                    type={AdminBadgeHelpers.post_state_badge_type(post.state)}
                  >
                    {String.capitalize("#{post.state}")}
                  </.badge>
                </:col>

                <:col :let={{_, post}} label="Created by" field={:author_name}>
                  <.admin_user_chip user={post.author} />
                </:col>

                <:col :let={{_, post}} label="Created" field={:inserted_at}>
                  <.admin_relative_time datetime={post.inserted_at} />
                </:col>

                <:action :let={{_, post}}>
                  <.post_actions_dropdown
                    post={post}
                    menu_id={"post-actions-dt-#{post.id}"}
                  />
                </:action>
              </Flop.Phoenix.table>

              <%!-- Desktop Pagination --%>
              <.admin_flop_pagination
                meta={@meta}
                path={~p"/admin/posts?#{non_flop_params(@params)}"}
                density={:comfortable}
              />
            </div>
          </div>
        </div>
      </div>
    </.side_menu>
    """
  end

  attr :post, :map, required: true
  attr :menu_id, :string, required: true

  def post_actions_dropdown(assigns) do
    ~H"""
    <.row_actions_dropdown id={@menu_id} label="Post actions">
      <.dropdown_menu_item
        :if={@post.state == :published}
        id={"#{@menu_id}-view-live"}
        icon="hero-arrow-top-right-on-square"
        href={~p"/posts/#{@post.id}"}
        target="_blank"
        rel="noopener noreferrer"
      >
        View live
      </.dropdown_menu_item>
      <.dropdown_menu_item
        id={"#{@menu_id}-edit"}
        icon="hero-pencil-square"
        navigate={~p"/admin/posts/#{@post.id}"}
      >
        Edit
      </.dropdown_menu_item>
      <.dropdown_menu_item
        id={"#{@menu_id}-toggle-featured"}
        icon={if @post.featured_post, do: "hero-star-solid", else: "hero-star"}
        icon_class={[
          "h-5 w-5 shrink-0",
          if(@post.featured_post, do: "text-yellow-500", else: "text-zinc-500")
        ]}
        phx-click="toggle-featured"
        phx-value-id={@post.id}
      >
        {if @post.featured_post, do: "Unpin post", else: "Pin post"}
      </.dropdown_menu_item>
      <.dropdown_menu_item
        :if={@post.state == :draft}
        id={"#{@menu_id}-delete"}
        icon="hero-trash"
        tone={:danger}
        phx-click="delete-post"
        phx-value-id={@post.id}
        data-confirm="Delete this draft? It will be marked as deleted."
      >
        Delete
      </.dropdown_menu_item>
    </.row_actions_dropdown>
    """
  end

  @dialyzer {:nowarn_function, mount: 3}
  def mount(_params, _session, socket) do
    editors_by_post =
      if connected?(socket) do
        EditingPresence.subscribe(:post)

        EditingPresence.editors_by_resource(
          :post,
          socket.assigns.current_user.id
        )
      else
        %{}
      end

    {:ok,
     socket
     |> assign(:page_title, "Posts")
     |> assign(:active_page, :news)
     |> assign(:params, %{})
     |> assign(:search_query, "")
     |> assign(:date_from, "")
     |> assign(:date_to, "")
     |> assign(:meta, nil)
     |> assign(:author_filter, [])
     |> assign(:editors_by_post, editors_by_post)
     |> assign(:posts_by_id, %{})
     |> assign(:post_list, [])
     |> assign(:view_counts, %{})
     |> stream(:posts, [], reset: true)}
  end

  def handle_info(
        %Phoenix.Socket.Broadcast{event: "presence_diff", payload: payload},
        socket
      ) do
    {:noreply,
     EditingPresence.refresh_list_stream(socket, payload,
       resource: :post,
       stream: :posts,
       by_id: :posts_by_id,
       editors: :editors_by_post
     )}
  end

  def handle_params(params, _uri, socket) do
    date_from = Map.get(params, "date_from", "")
    date_to = Map.get(params, "date_to", "")

    if connected?(socket) do
      case Posts.list_posts_paginated(params,
             date_from: date_from,
             date_to: date_to
           ) do
        {:ok, {posts, meta}} ->
          search_query = title_search_query(meta)

          {:noreply,
           socket
           |> ensure_author_filter()
           |> assign(:meta, meta)
           |> assign(:params, params)
           |> assign(:search_query, search_query)
           |> assign(:date_from, date_from)
           |> assign(:date_to, date_to)
           |> assign(:posts_by_id, Map.new(posts, &{&1.id, &1}))
           |> assign(:post_list, posts)
           |> assign(
             :view_counts,
             Analytics.view_counts("post", Enum.map(posts, & &1.id))
           )
           |> stream(:posts, posts, reset: true)}

        {:error, _meta} ->
          {:noreply, push_patch(socket, to: ~p"/admin/posts")}
      end
    else
      {:noreply,
       socket
       |> assign(:params, params)
       |> assign(:date_from, date_from)
       |> assign(:date_to, date_to)}
    end
  end

  def handle_event("search", %{"q" => q}, socket) do
    new_params =
      %{"filters" => build_title_search_filter_params(socket.assigns.meta, q)}
      |> merge_date_range_into_params(
        socket.assigns.date_from,
        socket.assigns.date_to
      )

    {:noreply, push_patch(socket, to: ~p"/admin/posts?#{new_params}")}
  end

  def handle_event("clear-search", %{"input-id" => _input_id}, socket) do
    handle_event("search", %{"q" => ""}, socket)
  end

  def handle_event("update-filter", params, socket) do
    new_params = list_filter_params(params, socket.assigns.meta)

    {:noreply, push_patch(socket, to: ~p"/admin/posts?#{new_params}")}
  end

  def handle_event("delete-post", %{"id" => id}, socket) do
    current_user = socket.assigns.current_user

    with {:ok, target_id} <- Ecto.ULID.cast(id),
         %Post{} = target <- Posts.get_post(target_id, [:author]),
         {:ok, _} <- Posts.soft_delete_post(target, current_user) do
      {:noreply,
       socket
       |> assign(
         :posts_by_id,
         Map.delete(socket.assigns.posts_by_id, target.id)
       )
       |> assign(
         :post_list,
         Enum.reject(socket.assigns.post_list, &(&1.id == target.id))
       )
       |> stream_delete(:posts, target)
       |> assign(
         :meta,
         AdminFlopHelpers.decrement_total_count(socket.assigns.meta)
       )
       |> YscWeb.Flash.put_toast(:info, "Post deleted.", title: "Post deleted")}
    else
      :error ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "Something went wrong. Please try again.",
           title: "Delete failed"
         )}

      {:error, :invalid_state} ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "Only draft posts can be deleted from here.",
           title: "Delete failed"
         )}

      _ ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "Something went wrong. Please try again.",
           title: "Delete failed"
         )}
    end
  end

  def handle_event("toggle-featured", %{"id" => id}, socket) do
    current_user = socket.assigns[:current_user]

    current_featured = Posts.get_featured_post()
    {:ok, target_id} = Ecto.ULID.cast(id)
    target = Posts.get_post(target_id)

    result =
      cond do
        is_nil(target) ->
          {:error, :not_found}

        current_featured && current_featured.id == target_id ->
          Posts.update_post(
            current_featured,
            %{"featured_post" => false},
            current_user
          )

        true ->
          _ =
            if current_featured,
              do:
                Posts.update_post(
                  current_featured,
                  %{"featured_post" => false},
                  current_user
                )

          Posts.update_post(target, %{"featured_post" => true}, current_user)
      end

    case result do
      {:ok, _} ->
        # Refresh the two possibly affected rows
        updated = Posts.get_post(target_id, @row_preloads)
        socket = maybe_stream_update_post(socket, updated)

        socket =
          case current_featured do
            nil ->
              socket

            cf when cf.id == target_id ->
              socket

            cf ->
              maybe_stream_update_post(
                socket,
                Posts.get_post(cf.id, @row_preloads)
              )
          end

        {:noreply, socket}

      _ ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "Could not update featured post"
         )}
    end
  end

  defp maybe_stream_update_post(socket, nil), do: socket

  defp maybe_stream_update_post(socket, %Post{} = post) do
    socket
    |> assign(:posts_by_id, Map.put(socket.assigns.posts_by_id, post.id, post))
    |> assign(:post_list, upsert_list_item(socket.assigns.post_list, post))
    |> stream_insert(:posts, post)
  end

  defp upsert_list_item(items, item) do
    case Enum.find_index(items, &(&1.id == item.id)) do
      nil -> [item | items]
      index -> List.replace_at(items, index, item)
    end
  end

  # Mount seeds `author_filter` with [] for the static render, so an empty list
  # means "not loaded yet" and must not be treated as a completed load.
  defp ensure_author_filter(%{assigns: %{author_filter: []}} = socket),
    do: assign(socket, :author_filter, Posts.get_all_authors())

  defp ensure_author_filter(socket), do: socket

  defp post_filter_fields(author_filter) do
    [
      state: [
        label: "Status",
        type: "checkgroup",
        multiple: true,
        op: :in,
        options: [
          {"Published", :published},
          {"Draft", :draft}
        ]
      ],
      user_id: [
        label: "Created by",
        type: "checkgroup",
        multiple: true,
        op: :in,
        options: author_filter
      ]
    ]
  end
end
