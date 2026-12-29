defmodule YscWeb.AdminSocialShareComponents do
  @moduledoc """
  The dialog for sharing to Facebook and Instagram, used by the post and event
  editors.
  """
  use Phoenix.Component

  import YscWeb.CoreComponents

  alias Phoenix.LiveView.JS
  alias Ysc.Media.Image
  alias Ysc.Social

  @doc """
  Asks where to share a post or event, with an editable caption per network.

  Sends `share-changed`, `confirm-share` and `close-share` to the LiveView. See
  `YscWeb.Admin.SocialShareForm` for the form.
  """
  attr :kind, :atom, values: [:post, :event], required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :shares, :map, required: true

  attr :publishing?, :boolean,
    required: true,
    doc: "confirming also publishes the post or event"

  attr :image, :any, required: true, doc: "picture for Instagram"
  attr :image?, :boolean, required: true, doc: "false when none is chosen"

  def share_modal(assigns) do
    assigns =
      assign(
        assigns,
        :sendable?,
        Enum.any?(Social.platforms(), fn platform ->
          Social.sendable?(assigns.shares[platform]) and
            can_send?(platform, assigns.image?)
        end)
      )

    ~H"""
    <.modal
      id={"share-#{@kind}-modal"}
      show
      max_width="max-w-2xl"
      on_cancel={JS.push("close-share")}
    >
      <.modal_title id={"share-#{@kind}-modal-title"} class="mb-2">
        {if(@publishing?, do: "Publish #{@kind}", else: "Share to social media")}
      </.modal_title>
      <p class="mb-6 text-sm text-zinc-600">
        Choose where to share this {@kind}. You can edit each caption first. What you share can only be changed or removed on Facebook or Instagram afterwards.
      </p>

      <.form
        for={@form}
        id={"share-#{@kind}-form"}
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

          <p
            :if={
              Social.sendable?(@shares[platform]) && !can_send?(platform, @image?)
            }
            class="text-sm text-zinc-600"
          >
            {Social.platform_name(platform)} posts need an image. Add a {image_name(
              @kind
            )} to share there.
          </p>

          <div
            :if={
              Social.sendable?(@shares[platform]) && can_send?(platform, @image?)
            }
            class="space-y-3"
          >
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
                rows="9"
                phx-debounce="500"
              />
              <p :if={platform == "facebook"} class="text-xs text-zinc-500">
                Facebook adds a preview card with the {image_name(@kind)} that links to the {@kind}.
              </p>
              <div
                :if={platform == "instagram"}
                class="flex items-center gap-3 text-xs text-zinc-500"
              >
                <img
                  src={Image.display_path_with_fallback(@image)}
                  alt=""
                  class="h-16 w-16 rounded-sm object-cover"
                />
                <p>
                  Shows the {image_name(@kind)}. Links in Instagram captions can't be clicked.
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
            :if={@publishing? || @sendable?}
            id="confirm-share"
            type="submit"
            phx-disable-with="Working..."
          >
            {if(@publishing?, do: "Publish", else: "Share")}
          </.button>
        </div>
      </.form>
    </.modal>
    """
  end

  defp can_send?("instagram", image?), do: image?
  defp can_send?(_platform, _image?), do: true

  defp image_name(:post), do: "featured image"
  defp image_name(:event), do: "cover image"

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
end
