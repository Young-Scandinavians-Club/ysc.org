defmodule YscWeb.AdminPostEditorLive do
  use YscWeb, :admin_live_view

  import YscWeb.CoreComponents
  alias Phoenix.LiveView.JS

  alias Ysc.Media.Image
  alias Ysc.Posts
  alias Ysc.Posts.Post
  alias Ysc.Posts.Slug
  alias Ysc.Social
  alias YscWeb.Admin.EditingPresence
  alias YscWeb.AdminBadgeHelpers

  @save_debounce_timeout 2000
  @new_post_debounce_key "new_post"

  def render(assigns) do
    ~H"""
    <.side_menu
      active_page={@active_page}
      user={@current_user}
      role={@admin_role}
    >
      <div
        :if={@loading_post?}
        id="admin-post-loading"
        class="flex flex-col pt-4 space-y-6"
        role="status"
        aria-live="polite"
      >
        <span class="sr-only">Loading post…</span>
        <.skeleton_block class="h-9 w-64 rounded-sm" />
        <.skeleton_block class="h-5 w-40 rounded-sm" />
        <.admin_form_card padding={:comfortable} class="space-y-4">
          <.skeleton_block :for={_ <- 1..8} class="h-4 w-full rounded-sm" />
        </.admin_form_card>
      </div>

      <.form
        :let={_f}
        :if={!@loading_post?}
        for={@form}
        id="edit_post_form"
        phx-submit="save"
        phx-change="post-update"
      >
        <div class="mt-4 flex w-full items-start justify-between gap-3">
          <div class="min-w-0 flex-1">
            <div class="inline-flex max-w-full min-w-0 flex-wrap items-center gap-x-3 gap-y-2">
              <div class="flex min-w-0 w-max max-w-full items-center">
                <.input
                  type="text-growing"
                  field={@form[:title]}
                  phx-debounce="500"
                  growing_field_size="large"
                  class="input-element block border-none text-2xl text-zinc-900 type-title outline-hidden focus:border focus:border focus:border-zinc-200 focus:border-zinc-400 focus:outline-solid focus:outline-zinc-200 focus:ring-0 sm:text-3xl rounded-sm"
                />
              </div>

              <.badge
                type={AdminBadgeHelpers.post_state_badge_type(@post.state)}
                class="shrink-0 self-center"
              >
                {String.capitalize("#{@post.state}")}
              </.badge>

              <.presence_avatars editors={@editors} size={:md} class="self-center" />

              <.admin_help_link
                topic="posts/publish"
                label="Publishing help"
                role={@admin_role}
                class="self-center"
              />

              <.autosave_status
                id="post-editor-autosave-status"
                saving?={@saving?}
                size={:sm}
                class="self-center"
              />
            </div>
          </div>

          <div class="flex shrink-0 flex-row items-center gap-2 pt-0.5">
            <.button
              :if={@post.state == :draft}
              class="hidden lg:mr-1 lg:inline-flex lg:w-28"
              type="button"
              phx-click="publish-post"
            >
              <.icon name="hero-document-arrow-up" class="h-5 w-5 shrink-0" />
              <span>Publish</span>
            </.button>

            <.button
              :if={@post.state == :deleted}
              color="green"
              class="hidden lg:mr-1 lg:inline-flex lg:w-28"
              type="button"
              phx-click="restore-post"
            >
              <.icon name="hero-cloud-arrow-up" class="h-5 w-5 shrink-0" />
              <span>Restore</span>
            </.button>

            <.button
              :if={@post_id}
              id="post-editor-preview-patch"
              patch={~p"/admin/posts/#{@post_id}/preview"}
              variant="outline"
              color="zinc"
              class="hidden flex-none lg:mr-1 lg:inline-flex px-3 py-2 text-zinc-800 transition duration-200 ease-in-out hover:bg-zinc-100"
            >
              <.icon name="hero-computer-desktop" class="h-5 w-5 shrink-0" />
              <span class="sr-only">Preview post</span>
            </.button>

            <.dropdown
              id="edit-post-more"
              right={true}
              class="text-zinc-800 hover:bg-zinc-100 hover:text-black"
            >
              <:button_block>
                <.icon name="hero-ellipsis-vertical" class="w-6 h-6" />
              </:button_block>

              <div class="w-full divide-y divide-zinc-100 text-sm text-zinc-700">
                <ul class="py-2 lg:hidden">
                  <li :if={@post.state == :draft}>
                    <button
                      id={"publish-post-#{@post_id || "new"}"}
                      type="button"
                      class="flex w-full items-center gap-2 px-4 py-2 text-left transition duration-300 ease-in-out hover:bg-zinc-100"
                      phx-click="publish-post"
                    >
                      <.icon
                        name="hero-document-arrow-up"
                        class="h-5 w-5 shrink-0 text-zinc-500"
                      />
                      <span>Publish</span>
                    </button>
                  </li>
                  <li :if={@post.state == :deleted}>
                    <button
                      id={"restore-post-#{@post_id || "new"}"}
                      type="button"
                      class="flex w-full items-center gap-2 px-4 py-2 text-left text-green-700 transition duration-300 ease-in-out hover:bg-zinc-100"
                      phx-click="restore-post"
                      disabled={@unsaved?}
                    >
                      <.icon
                        name="hero-cloud-arrow-up"
                        class="h-5 w-5 shrink-0"
                      />
                      <span>Restore</span>
                    </button>
                  </li>
                  <li :if={@post_id}>
                    <.link
                      id={"preview-post-#{@post_id}"}
                      navigate={~p"/admin/posts/#{@post_id}/preview"}
                      class="flex w-full items-center gap-2 px-4 py-2 text-left transition duration-300 ease-in-out hover:bg-zinc-100"
                    >
                      <.icon
                        name="hero-computer-desktop"
                        class="h-5 w-5 shrink-0 text-zinc-500"
                      />
                      <span>Preview</span>
                    </.link>
                  </li>
                </ul>

                <ul class="py-2 text-sm font-medium text-zinc-800">
                  <li>
                    <button
                      :if={@unsaved?}
                      id="settings-post-new"
                      type="button"
                      class="block w-full px-4 py-2 text-left transition duration-300 ease-in-out hover:bg-zinc-100"
                      phx-click="open-settings"
                    >
                      <.icon
                        name="hero-adjustments-horizontal"
                        class="mr-2 h-5 w-5 -mt-1"
                      />
                      <span>Post Settings</span>
                    </button>
                    <.link
                      :if={@post_id && !@unsaved?}
                      id={"settings-post-#{@post_id}"}
                      navigate={~p"/admin/posts/#{@post_id}/settings"}
                      class="block px-4 py-2 transition duration-300 ease-in-out hover:bg-zinc-100"
                    >
                      <.icon
                        name="hero-adjustments-horizontal"
                        class="mr-2 h-5 w-5 -mt-1"
                      />
                      <span>Post Settings</span>
                    </.link>
                  </li>

                  <li :if={@sharing_enabled? && @post.state == :published}>
                    <button
                      id="share-post"
                      type="button"
                      class="block w-full px-4 py-2 text-left transition duration-300 ease-in-out hover:bg-zinc-100"
                      phx-click="open-share"
                    >
                      <.icon name="hero-share" class="mr-2 h-5 w-5 -mt-1" />
                      <span>Share to social media</span>
                    </button>
                  </li>

                  <li
                    :if={@post_id && @post.state == :draft}
                    class="px-3 py-2 text-red-600 transition duration-200 ease-in-out hover:bg-zinc-100"
                  >
                    <button
                      id={"delete-post-#{@post_id}"}
                      type="button"
                      class="w-full px-1 text-left"
                      phx-click="delete-post"
                      data-confirm="Delete this draft post? This cannot be undone."
                    >
                      <.icon name="hero-trash" class="inline h-5 w-5 -mt-1" />
                      <span>Delete Post</span>
                    </button>
                  </li>
                </ul>
              </div>
            </.dropdown>
          </div>
        </div>

        <.last_edited_by
          user={@post.updated_by || @post.author}
          at={@post.updated_at}
        />

        <div class="flex flex-col gap-1 py-1 text-sm leading-6 text-zinc-500 sm:flex-row sm:items-end sm:gap-2">
          <span :if={@post_id && @post.url_name}>
            <.link
              navigate={~p"/posts/#{@post.url_name}"}
              target="_blank"
              rel="noopener noreferrer"
            >
              <.icon
                name="hero-arrow-top-right-on-square"
                class=" text-zinc-800 w-4 h-4 -mt-1 mr-2"
              />
            </.link>
          </span>
          <span
            :if={!@post_id || !@post.url_name}
            class="text-zinc-400"
            title="Save the post to preview the public URL"
          >
            <.icon
              name="hero-arrow-top-right-on-square"
              class="w-4 h-4 -mt-1 mr-2 text-zinc-300"
            />
          </span>
          <span class="pt-2 mr-1 hidden lg:block">
            {"#{YscWeb.Endpoint.url()}/posts/"}
          </span>
          <span>
            <.input
              type="text-growing"
              field={@form[:url_name]}
              class="input-element mt-2 block w-full text-sm outline-hidden border-none focus:border focus:border focus:border-zinc-200 rounded-sm text-blue-600 focus:border focus:border-zinc-400 focus:outline-solid focus:outline-zinc-200 focus:ring-0 leading-6 focus:border-zinc-400"
            />
          </span>
        </div>
      </.form>

      <%!-- Mount Trix only after load; phx-update="ignore" would keep an empty editor. --%>
      <.form :let={_f} :if={!@loading_post?} for={@form} id="trix-editor-form">
        <.trix_editor
          id="post[raw_body]"
          field={@form[:raw_body]}
          wrapper_id="richtext"
          image_picker_id={:post_body_image_picker}
          data-post-id={@post_id}
          class="prose prose-zinc prose-lg prose-headings:text-zinc-900 prose-a:text-blue-600 prose-strong:text-zinc-900 prose-strong:font-semibold max-w-none mx-auto py-8"
          editor_class="trix-content block mt-8 max-w-3xl mx-auto px-8 md:px-12 py-10 md:py-12 bg-white border-0 focus:ring-0 text-wrap text-zinc-700 leading-relaxed"
        />
      </.form>

      <%!-- Modals render after the editor so inserting one never moves the Trix forms (a move disconnects <trix-editor> and drops its toolbar). --%>
      <.modal
        :if={@live_action == :preview}
        show={true}
        fullscreen={true}
        id="admin-post-preview-modal"
        on_cancel={JS.patch(~p"/admin/posts/#{@post_id}")}
      >
        <div class="flex flex-col h-[86vh]">
          <ul class="flex flex-wrap items-center justify-center pb-4">
            <li>
              <button
                type="button"
                class={[
                  "flex-none rounded-sm hover:bg-zinc-100 px-3 py-2 transition ease-in-out duration-200 rounded-sm text-zinc-800 mr-3",
                  @preview_device == :phone && "bg-zinc-100"
                ]}
                phx-click="phone-preview"
              >
                <.icon name="hero-device-phone-mobile" class="w-8 h-8" />
                <span class="sr-only">Phone preview</span>
              </button>
            </li>
            <li>
              <button
                type="button"
                class={[
                  "flex-none rounded-sm hover:bg-zinc-100 px-3 py-2 transition ease-in-out duration-200 rounded-sm text-zinc-800 mr-3",
                  @preview_device == :tablet && "bg-zinc-100"
                ]}
                phx-click="tablet-preview"
              >
                <.icon name="hero-device-tablet" class="w-8 h-8 " />
                <span class="sr-only">Tablet preview</span>
              </button>
            </li>
            <li>
              <button
                type="button"
                class={[
                  "flex-none rounded-sm hover:bg-zinc-100 px-3 py-2 transition ease-in-out duration-200 rounded-sm text-zinc-800 mr-3",
                  @preview_device == :computer && "bg-zinc-100"
                ]}
                phx-click="computer-preview"
              >
                <.icon name="hero-computer-desktop" class="w-8 h-8 " />
                <span class="sr-only">Desktop preview</span>
              </button>
            </li>
          </ul>

          <div class={[
            "w-full bg-blue-100 h-full rounded-sm border border border-zinc-300",
            (@preview_device == :phone || @preview_device == :tablet) && "py-20"
          ]}>
            <.phone_mockup :if={@preview_device == :phone} class="m-auto">
              <iframe
                src={"/posts/#{@post_id}"}
                class={[
                  "h-full w-full"
                ]}
              ></iframe>
            </.phone_mockup>

            <.tablet_mockup :if={@preview_device == :tablet} class="m-auto">
              <iframe
                src={"/posts/#{@post_id}"}
                class={[
                  "h-full w-full"
                ]}
              ></iframe>
            </.tablet_mockup>

            <iframe
              :if={@preview_device == :computer}
              src={"/posts/#{@post_id}"}
              class={[
                "h-full w-full"
              ]}
            ></iframe>
          </div>
        </div>
      </.modal>

      <.modal
        :if={@live_action == :settings}
        show={true}
        fullscreen={false}
        id="admin-post-settings-modal"
        on_cancel={JS.patch(~p"/admin/posts/#{@post_id}")}
      >
        <div class="flex flex-col">
          <.admin_page_title level={2} class="mb-4">
            Post Settings
          </.admin_page_title>

          <div class="rounded-sm border border border-zinc-100 px-3 py-4">
            <p class="text-lg font-semibold mb-3">Featured Image</p>

            <.live_component
              module={YscWeb.MediaPickerComponent}
              id={:post_featured_image}
              user_id={@current_user.id}
              image_id={@post.image_id}
            />
          </div>
        </div>
      </.modal>

      <.share_modal
        :if={@share_form}
        form={@share_form}
        post={@post}
        shares={@shares}
      />
    </.side_menu>
    """
  end

  attr :form, Phoenix.HTML.Form, required: true
  attr :post, Post, required: true
  attr :shares, :map, required: true

  defp share_modal(assigns) do
    assigns =
      assigns
      |> assign(:draft?, assigns.post.state == :draft)
      |> assign(
        :sendable?,
        Enum.any?(Social.platforms(), &Social.sendable?(assigns.shares[&1]))
      )

    ~H"""
    <.modal
      id="share-post-modal"
      show
      max_width="max-w-2xl"
      on_cancel={JS.push("close-share")}
    >
      <.modal_title id="share-post-modal-title" class="mb-2">
        {if(@draft?, do: "Publish post", else: "Share to social media")}
      </.modal_title>
      <p class="mb-6 text-sm text-zinc-600">
        Choose where to share this post. You can edit each caption first. Posts can only be changed or removed on Facebook or Instagram afterwards.
      </p>

      <.form
        for={@form}
        id="share-post-form"
        phx-change="share-changed"
        phx-submit="confirm-share"
        class="space-y-4"
      >
        <div
          :for={platform <- Social.platforms()}
          id={"share-#{platform}"}
          class="rounded-sm border border-zinc-200 p-4"
        >
          <.share_status share={@shares[platform]} platform={platform} />

          <div :if={Social.sendable?(@shares[platform])} class="space-y-3">
            <.input
              type="checkbox"
              field={@form[Social.platform_field(platform)]}
              label={"Share to #{Social.platform_name(platform)}"}
            />

            <div
              :if={
                Phoenix.HTML.Form.normalize_value(
                  "checkbox",
                  @form[Social.platform_field(platform)].value
                )
              }
              class="space-y-3"
            >
              <.input
                type="textarea"
                field={@form[Social.caption_field(platform)]}
                label="Caption"
                rows="6"
                phx-debounce="500"
              />
              <p :if={platform == "facebook"} class="text-xs text-zinc-500">
                Facebook adds a preview card with the featured image that links to the post.
              </p>
              <div
                :if={platform == "instagram"}
                class="flex items-center gap-3 text-xs text-zinc-500"
              >
                <img
                  src={Image.display_path_with_fallback(@post.featured_image)}
                  alt=""
                  class="h-16 w-16 rounded-sm object-cover"
                />
                <p>
                  Shows the post's featured image. Links in Instagram captions can't be clicked.
                </p>
              </div>
            </div>
          </div>
        </div>

        <div class="flex justify-end gap-2 pt-2">
          <.button
            type="button"
            variant="outline"
            color="zinc"
            phx-click="close-share"
          >
            Cancel
          </.button>
          <.button
            :if={@draft? || @sendable?}
            id="confirm-share"
            type="submit"
            phx-disable-with="Working..."
          >
            {if(@draft?, do: "Publish", else: "Share")}
          </.button>
        </div>
      </.form>
    </.modal>
    """
  end

  attr :share, :any, required: true
  attr :platform, :string, required: true

  defp share_status(%{share: nil} = assigns), do: ~H""

  defp share_status(assigns) do
    status =
      if Social.stalled?(assigns.share),
        do: "unknown",
        else: assigns.share.status

    assigns =
      assigns
      |> assign(:name, Social.platform_name(assigns.platform))
      |> assign(:status, status)

    ~H"""
    <div
      id={"share-#{@platform}-status"}
      data-status={@status}
      class="text-sm text-zinc-700"
    >
      <%= case @status do %>
        <% "posted" -> %>
          <p>
            Shared to {@name}.
            <.link
              :if={@share.permalink}
              href={@share.permalink}
              target="_blank"
              rel="noopener noreferrer"
              class="text-blue-600 hover:underline"
            >
              View post
            </.link>
          </p>
        <% "failed" -> %>
          <p class="mb-2 text-red-700">
            Sharing to {@name} failed: {@share.error_message}
          </p>
        <% "unknown" -> %>
          <p class="mb-2 text-amber-800">
            {@name} didn't confirm this post, so it may already be live. Check the account before you share it again.
          </p>
        <% _ -> %>
          <p>Sharing to {@name}. This usually takes less than a minute.</p>
      <% end %>
    </div>
    """
  end

  def mount(_params, _session, %{assigns: %{live_action: :new}} = socket) do
    create_topic = "post_editor:#{socket.id}"
    YscWeb.Endpoint.subscribe(create_topic)
    EditingPresence.subscribe(:post)

    default_title = Slug.default_title()

    changeset =
      Post.editor_changeset(%Post{state: :draft}, %{
        "title" => default_title,
        "url_name" => Slug.from_title(default_title)
      })

    {:ok,
     socket
     |> assign(:create_topic, create_topic)
     |> assign(:loading_post?, false)
     |> assign(:page_title, default_title)
     |> assign(:active_page, :news)
     |> assign(:saving?, false)
     |> assign(:unsaved?, true)
     |> assign(:auto_url_name?, true)
     |> assign(:pending_publish?, false)
     |> assign(:pending_form_values, %{
       "title" => default_title,
       "url_name" => Slug.from_title(default_title)
     })
     |> assign(:post_id, nil)
     |> assign(:post, %Post{
       state: :draft,
       title: default_title,
       url_name: Slug.from_title(default_title)
     })
     |> assign(:preview_device, :computer)
     |> assign(:editors, [])
     |> assign_share_defaults()
     |> assign(form: to_form(changeset, as: "post"))}
  end

  def mount(%{"id" => id}, _session, socket) do
    YscWeb.Endpoint.subscribe("post_saved:#{id}")
    EditingPresence.subscribe(:post)

    connected_remount? =
      connected?(socket) &&
        socket.assigns[:loading_post?] == false &&
        socket.assigns[:post_id] == id

    socket =
      if connected_remount? do
        socket
      else
        assign_post_loading_shell(socket, id)
      end

    {:ok, socket}
  end

  def handle_params(%{"id" => id} = _params, _uri, socket) do
    socket =
      socket
      |> then(fn socket ->
        if connected?(socket) && socket.assigns[:loading_post?] do
          load_post(socket, id)
        else
          socket
        end
      end)
      |> then(fn socket ->
        if socket.assigns.live_action != :settings do
          assign(socket, :pending_publish?, false)
        else
          socket
        end
      end)

    {:noreply, socket}
  end

  def handle_params(_params, _uri, socket) do
    socket =
      if socket.assigns.live_action != :settings do
        assign(socket, :pending_publish?, false)
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("post-update", %{"post" => values}, socket) do
    post = socket.assigns.post

    updated_values =
      values
      |> Map.put_new("title", post.title || Slug.default_title())
      |> Map.put_new("url_name", post.url_name || "")

    {updated_values, title_restored?} = ensure_title_present(updated_values)

    socket =
      if title_restored? do
        assign(socket, :auto_url_name?, true)
      else
        socket
      end

    {updated_values, auto_url_name?} =
      maybe_sync_url_name(socket, updated_values)

    changeset =
      Post.editor_changeset(%Post{}, updated_values)
      |> Map.put(:action, :validate)

    form_socket =
      socket
      |> assign(:auto_url_name?, auto_url_name?)
      |> assign(:pending_form_values, updated_values)
      |> assign_form(changeset)

    unsaved? = socket.assigns.unsaved?
    post_id = socket.assigns.post_id
    current_user = socket.assigns.current_user
    previous_url_name = post.url_name
    create_topic = socket.assigns[:create_topic]

    debounce_key = post_id || @new_post_debounce_key

    Debouncer.delay(
      debounce_key,
      fn ->
        if unsaved? do
          params =
            updated_values
            |> scrub_raw_body()
            |> Map.put("state", "draft")
            |> ensure_url_name_for_persist()

          case Posts.create_post(params, current_user) do
            {:ok, new_post} ->
              YscWeb.Endpoint.broadcast(create_topic, "created", new_post.id)

            {:error, reason} ->
              YscWeb.Endpoint.broadcast(
                create_topic,
                "create_failed",
                %{reason: reason}
              )
          end
        else
          case save_edits(
                 post_id,
                 previous_url_name,
                 updated_values,
                 current_user
               ) do
            {:ok, _} ->
              YscWeb.Endpoint.broadcast(
                "post_saved:#{post_id}",
                "saved",
                post_id
              )

            {:error, reason} ->
              YscWeb.Endpoint.broadcast(
                "post_saved:#{post_id}",
                "save_failed",
                %{post_id: post_id, reason: reason}
              )
          end
        end
      end,
      @save_debounce_timeout
    )

    {:noreply, form_socket |> assign(:saving?, true)}
  end

  def handle_event("save", %{"post" => _values} = req, socket) do
    handle_event("post-update", req, socket)
  end

  def handle_event(
        "editor-update",
        %{"field" => _field, "value" => value},
        socket
      ) do
    handle_event("post-update", %{"post" => %{"raw_body" => value}}, socket)
  end

  def handle_event("open-settings", _params, socket) do
    case ensure_persisted(socket) do
      {:ok, socket} ->
        {:noreply,
         push_patch(socket,
           to: ~p"/admin/posts/#{socket.assigns.post_id}/settings"
         )}

      {:error, socket} ->
        {:noreply, persist_error_toast(socket)}
    end
  end

  def handle_event("publish-post", _params, socket) do
    case ensure_persisted(socket) do
      {:error, socket} ->
        {:noreply, persist_error_toast(socket)}

      {:ok, socket} ->
        post = socket.assigns.post

        if is_nil(post.image_id) do
          {:noreply,
           socket
           |> assign(:pending_publish?, true)
           |> push_patch(to: ~p"/admin/posts/#{post.id}/settings")}
        else
          if socket.assigns.sharing_enabled? do
            {:noreply, open_share_modal(socket)}
          else
            {:noreply, publish_and_redirect(socket)}
          end
        end
    end
  end

  def handle_event("open-share", _params, socket) do
    if socket.assigns.sharing_enabled? and
         socket.assigns.post.state == :published do
      {:noreply, open_share_modal(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("close-share", _params, socket) do
    {:noreply, assign(socket, :share_form, nil)}
  end

  def handle_event("share-changed", %{"share" => params}, socket) do
    params = merge_share_params(socket, params)
    {:noreply, assign(socket, :share_form, share_form(params))}
  end

  def handle_event("confirm-share", %{"share" => params}, socket) do
    params = merge_share_params(socket, params)
    captions = chosen_captions(params)

    case {Social.caption_errors(captions), socket.assigns.post.state} do
      {errors, _state} when errors != [] ->
        {:noreply, assign(socket, :share_form, share_form(params, errors))}

      {[], :draft} ->
        {:noreply, publish_and_redirect(socket, captions)}

      {[], :published} when captions == %{} ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "Tick at least one network to share to.",
           title: "Nothing to share"
         )}

      {[], :published} ->
        {:noreply, socket |> share_post(captions) |> load_shares()}

      {[], _state} ->
        {:noreply, assign(socket, :share_form, nil)}
    end
  end

  def handle_event("restore-post", _params, socket) do
    post = socket.assigns.post

    case Posts.restore_post(post, socket.assigns.current_user) do
      {:ok, new_post} ->
        {:noreply,
         socket
         |> assign(:post, new_post)
         |> YscWeb.Flash.put_toast(:info, "Post restored.",
           title: "Post restored"
         )
         |> redirect(to: ~p"/admin/posts/#{post.id}")}

      {:error, :invalid_state} ->
        {:noreply,
         socket
         |> YscWeb.Flash.put_toast(
           :error,
           "Only deleted posts can be restored.",
           title: "Restore failed"
         )}

      {:error, _changeset} ->
        {:noreply,
         socket
         |> YscWeb.Flash.put_toast(
           :error,
           "Something went wrong. Please try again.",
           title: "Restore failed"
         )
         |> redirect(to: ~p"/admin/posts")}
    end
  end

  def handle_event("delete-post", _params, socket) do
    post = socket.assigns.post

    case Posts.soft_delete_post(post, socket.assigns.current_user) do
      {:ok, new_post} ->
        {:noreply,
         socket
         |> assign(:post, new_post)
         |> YscWeb.Flash.put_toast(:info, "Post deleted.",
           title: "Post deleted"
         )
         |> redirect(to: ~p"/admin/posts")}

      {:error, :invalid_state} ->
        {:noreply,
         socket
         |> YscWeb.Flash.put_toast(
           :error,
           "Only draft posts can be deleted. Unpublish or restore to draft first.",
           title: "Delete failed"
         )}

      {:error, _changeset} ->
        {:noreply,
         socket
         |> YscWeb.Flash.put_toast(
           :error,
           "Something went wrong. Please try again.",
           title: "Delete failed"
         )
         |> redirect(to: ~p"/admin/posts")}
    end
  end

  def handle_event("phone-preview", _params, socket) do
    {:noreply, assign(socket, :preview_device, :phone)}
  end

  def handle_event("tablet-preview", _params, socket) do
    {:noreply, assign(socket, :preview_device, :tablet)}
  end

  def handle_event("computer-preview", _params, socket) do
    {:noreply, assign(socket, :preview_device, :computer)}
  end

  def handle_info({YscWeb.MediaPickerComponent, _id, :cleared}, socket) do
    post_id = socket.assigns.post_id
    current_user = socket.assigns.current_user

    case Posts.update_post_editor(
           %Post{id: post_id},
           %{"image_id" => nil},
           current_user
         ) do
      {:ok, _} ->
        {:noreply,
         assign(
           socket,
           :post,
           Posts.get_post_for_editor!(post_id)
         )}

      {:error, _} ->
        {:noreply,
         YscWeb.Flash.put_toast(
           socket,
           :error,
           "Could not remove featured image.",
           title: "Featured image"
         )}
    end
  end

  def handle_info({YscWeb.MediaPickerComponent, _id, image_id}, socket)
      when is_binary(image_id) do
    post_id = socket.assigns.post_id
    current_user = socket.assigns.current_user

    case Posts.update_post_editor(
           %Post{id: post_id},
           %{"image_id" => image_id},
           current_user
         ) do
      {:ok, _} ->
        post = Posts.get_post_for_editor!(post_id)

        socket =
          socket
          |> assign(:post, post)
          |> maybe_complete_pending_publish()

        {:noreply, socket}

      {:error, _} ->
        {:noreply,
         YscWeb.Flash.put_toast(socket, :error, "Could not set featured image.",
           title: "Featured image"
         )}
    end
  end

  def handle_info({YscWeb.TrixImagePickerComponent, _id, image}, socket) do
    url = Image.display_path(image)

    {:noreply,
     push_event(socket, "insert-trix-image", %{
       url: url,
       href: "#{url}?content-disposition=attachment",
       alt: image.alt_text || image.title || "",
       target_input_id: "post[raw_body]"
     })}
  end

  def handle_info(
        %Phoenix.Socket.Broadcast{event: "created", payload: post_id},
        socket
      ) do
    post = Posts.get_post_for_editor!(post_id)
    YscWeb.Endpoint.subscribe("post_saved:#{post_id}")
    EditingPresence.track(socket, :post, post_id, socket.assigns.current_user)

    {:noreply,
     socket
     |> assign(:saving?, false)
     |> assign(:unsaved?, false)
     |> assign(:post_id, post_id)
     |> assign(:post, post)
     |> assign(:page_title, post.title)
     |> EditingPresence.assign_editors(:post, post_id)
     |> push_patch(to: ~p"/admin/posts/#{post_id}", replace: true)}
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "saved"}, socket) do
    {:noreply,
     assign(socket, :saving?, false)
     |> assign(
       :post,
       Posts.get_post_for_editor!(socket.assigns.post_id)
     )}
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "share_updated"}, socket) do
    {:noreply, load_shares(socket)}
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket) do
    {:noreply,
     EditingPresence.assign_editors(socket, :post, socket.assigns.post_id)}
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "create_failed"}, socket) do
    {:noreply,
     socket
     |> assign(:saving?, false)
     |> persist_error_toast()}
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "save_failed"}, socket) do
    {:noreply,
     socket
     |> assign(:saving?, false)
     |> persist_error_toast()}
  end

  defp ensure_title_present(values) do
    title = Map.get(values, "title")

    if Slug.blank_title?(title) do
      {Map.put(values, "title", Slug.default_title()), true}
    else
      {values, false}
    end
  end

  defp maybe_sync_url_name(socket, values) do
    title = values |> Map.get("title") |> Slug.title_or_default()
    auto_slug = Slug.from_title(title)

    values =
      if socket.assigns.auto_url_name? do
        Map.put(values, "url_name", auto_slug)
      else
        values
      end

    auto_url_name? = Map.get(values, "url_name", "") == auto_slug

    {values, auto_url_name?}
  end

  defp ensure_persisted(socket) do
    if socket.assigns.unsaved? do
      {values, _} = ensure_title_present(socket.assigns.pending_form_values)

      case create_post_from_values(values, socket.assigns.current_user) do
        {:ok, post} ->
          YscWeb.Endpoint.subscribe("post_saved:#{post.id}")

          EditingPresence.track(
            socket,
            :post,
            post.id,
            socket.assigns.current_user
          )

          {:ok,
           socket
           |> assign(:unsaved?, false)
           |> assign(:post_id, post.id)
           |> assign(:post, post)
           |> assign(:page_title, post.title)
           |> EditingPresence.assign_editors(:post, post.id)}

        {:error, _} ->
          {:error, socket}
      end
    else
      {:ok, socket}
    end
  end

  defp create_post_from_values(values, current_user) do
    values
    |> scrub_raw_body()
    |> Map.put("state", "draft")
    |> ensure_url_name_for_persist()
    |> then(&Posts.create_post(&1, current_user))
    |> case do
      {:ok, post} ->
        {:ok, Posts.get_post_for_editor!(post.id)}

      error ->
        error
    end
  end

  defp save_edits(post_id, previous_url_name, values, current_user) do
    opts =
      if previous_url_name != Map.get(values, "url_name", "") do
        [validate_url_name: true]
      else
        []
      end

    persist_values =
      values
      |> scrub_raw_body()
      |> maybe_unique_url_name(previous_url_name, values)

    Posts.update_post_editor(
      %Post{id: post_id},
      persist_values,
      current_user,
      opts
    )
  end

  # Saves what the autosave is still waiting to save, so that the post in the
  # socket has the latest title and address.
  defp flush_pending_edits(%{assigns: %{saving?: true}} = socket) do
    post_id = socket.assigns.post_id
    Debouncer.cancel(post_id)
    # An autosave that had already started may have changed the address.
    Debouncer.await(post_id)
    saved = Posts.get_post_for_editor!(post_id)

    case save_edits(
           post_id,
           saved.url_name,
           socket.assigns.pending_form_values,
           socket.assigns.current_user
         ) do
      {:ok, _} ->
        {:ok,
         socket
         |> assign(:saving?, false)
         |> assign(:post, Posts.get_post_for_editor!(post_id))}

      {:error, _} ->
        {:error, assign(socket, :saving?, false)}
    end
  end

  defp flush_pending_edits(socket), do: {:ok, socket}

  defp ensure_url_name_for_persist(params) do
    params =
      Map.update(
        params,
        "title",
        Slug.default_title(),
        &Slug.title_or_default/1
      )

    url_name =
      params
      |> Map.get("url_name")
      |> case do
        nil -> Slug.from_title(params["title"])
        "" -> Slug.from_title(params["title"])
        name -> name
      end
      |> Slug.unique()

    Map.put(params, "url_name", url_name)
  end

  defp maybe_unique_url_name(params, previous_url_name, updated_values) do
    new_url_name = Map.get(updated_values, "url_name", "")

    if previous_url_name != new_url_name do
      Map.put(params, "url_name", Slug.unique(new_url_name))
    else
      params
    end
  end

  defp scrub_raw_body(values) do
    if Map.has_key?(values, "raw_body") do
      Map.put(
        values,
        "rendered_body",
        Ysc.Html.Trix.scrub(Map.get(values, "raw_body"))
      )
    else
      values
    end
  end

  defp publish_post(socket) do
    post = socket.assigns.post

    case Posts.update_post(
           post,
           %{state: :published, published_on: Timex.now()},
           socket.assigns.current_user
         ) do
      {:ok, new_post} ->
        {:ok, assign(socket, :post, new_post)}

      {:error, _changeset} ->
        {:error, socket}
    end
  end

  defp publish_and_redirect(socket, captions \\ %{}) do
    case publish_post(socket) do
      {:ok, socket} ->
        socket
        |> YscWeb.Flash.put_toast(:info, "Post published!", title: "Published")
        |> share_post(captions)
        |> redirect(to: ~p"/admin/posts/#{socket.assigns.post_id}")

      {:error, socket} ->
        socket
        |> YscWeb.Flash.put_toast(
          :error,
          "Something went wrong. Please try again.",
          title: "Publish failed"
        )
        |> redirect(to: ~p"/admin/posts")
    end
  end

  defp share_post(socket, captions) when captions == %{}, do: socket

  defp share_post(socket, captions) do
    case Social.share_post(
           socket.assigns.post,
           captions,
           socket.assigns.current_user
         ) do
      {:ok, _shares} ->
        socket

      {:error, _reason} ->
        YscWeb.Flash.put_toast(
          socket,
          :error,
          "The post could not be shared. Open the post's menu and choose Share to social media to try again.",
          title: "Sharing failed"
        )
    end
  end

  defp open_share_modal(socket) do
    case flush_pending_edits(socket) do
      {:ok, socket} ->
        socket = load_shares(socket)
        params = share_params(socket.assigns.post, socket.assigns.shares)
        assign(socket, :share_form, share_form(params))

      {:error, socket} ->
        persist_error_toast(socket)
    end
  end

  defp caption(nil, default), do: default
  defp caption(share, _default), do: share.caption

  # A share that failed keeps the caption the person wrote for it.
  defp share_params(post, shares) do
    for {platform, default} <- Social.default_captions(post),
        {key, value} <- [
          {platform, "false"},
          {"#{platform}_caption", caption(shares[platform], default)}
        ],
        into: %{} do
      {key, value}
    end
  end

  defp load_shares(socket) do
    assign(socket, :shares, Social.shares_by_platform(socket.assigns.post_id))
  end

  defp share_form(params, errors \\ []) do
    to_form(params, as: "share", errors: errors)
  end

  # Captions of unticked networks aren't in the form, so keep what was typed.
  defp merge_share_params(socket, params) do
    socket.assigns.share_form.params
    |> Map.reject(fn {key, _} -> String.starts_with?(key, "_unused_") end)
    |> Map.merge(params)
  end

  defp chosen_captions(params) do
    for platform <- Social.platforms(),
        params[platform] == "true",
        into: %{} do
      {platform, params["#{platform}_caption"] || ""}
    end
  end

  defp maybe_complete_pending_publish(socket) do
    cond do
      not socket.assigns.pending_publish? ->
        socket

      socket.assigns.sharing_enabled? ->
        socket
        |> assign(:pending_publish?, false)
        |> open_share_modal()
        |> push_patch(to: ~p"/admin/posts/#{socket.assigns.post_id}")

      true ->
        complete_pending_publish(socket)
    end
  end

  defp complete_pending_publish(socket) do
    case publish_post(socket) do
      {:ok, socket} ->
        socket
        |> assign(:pending_publish?, false)
        |> YscWeb.Flash.put_toast(:info, "Post published!", title: "Published")
        |> push_patch(to: ~p"/admin/posts/#{socket.assigns.post_id}")

      {:error, socket} ->
        socket
        |> assign(:pending_publish?, false)
        |> YscWeb.Flash.put_toast(
          :error,
          "Something went wrong. Please try again.",
          title: "Publish failed"
        )
    end
  end

  defp persist_error_toast(socket) do
    YscWeb.Flash.put_toast(
      socket,
      :error,
      "Could not save the post. Please try again.",
      title: "Save failed"
    )
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    form = to_form(changeset, as: "post")

    if changeset.valid? do
      assign(socket, form: form, check_errors: false)
    else
      assign(socket, form: form)
    end
  end

  defp assign_share_defaults(socket) do
    assign(socket,
      sharing_enabled?: Social.available_to?(socket.assigns.current_user),
      share_form: nil,
      shares: %{}
    )
  end

  defp assign_post_loading_shell(socket, id) do
    socket
    |> assign_share_defaults()
    |> assign(
      loading_post?: true,
      post_id: id,
      post: %Post{id: id, state: :draft, title: ""},
      page_title: "Post",
      active_page: :news,
      saving?: false,
      unsaved?: false,
      auto_url_name?: false,
      pending_publish?: false,
      pending_form_values: %{},
      create_topic: nil,
      preview_device: :computer,
      editors: [],
      form:
        to_form(Post.editor_changeset(%Post{state: :draft}, %{}), as: "post")
    )
  end

  defp load_post(socket, id) do
    post = Posts.get_post_for_editor!(id)

    EditingPresence.track(socket, :post, id, socket.assigns.current_user)

    form_attrs =
      if Slug.blank_title?(post.title) do
        default_title = Slug.default_title()

        %{
          "title" => default_title,
          "url_name" => post.url_name || Slug.from_title(default_title)
        }
      else
        %{}
      end

    update_post_changeset = Post.editor_changeset(post, form_attrs)

    socket
    |> assign(:loading_post?, false)
    |> assign(:page_title, post.title)
    |> assign(:active_page, :news)
    |> assign(:saving?, false)
    |> assign(:unsaved?, false)
    |> assign(:auto_url_name?, false)
    |> assign(:pending_publish?, false)
    |> assign(:pending_form_values, %{})
    |> assign(:create_topic, nil)
    |> assign(:post_id, post.id)
    |> assign(:post, post)
    |> assign(:preview_device, :computer)
    |> EditingPresence.assign_editors(:post, id)
    |> assign(form: to_form(update_post_changeset, as: "post"))
  end
end
