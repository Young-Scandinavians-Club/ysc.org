defmodule YscWeb.Workers.SocialShareWorker do
  @moduledoc """
  Sends one `Ysc.Social.Share` to Facebook or Instagram.

  Meta has no way to say "only once", so a repeated publish request posts
  twice. Everything before that request is retried freely. The share is marked
  `"publishing"` right before it, and if no clear answer comes back it becomes
  `"unknown"` and waits for a person to look.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 5,
    unique: [
      fields: [:args, :worker],
      keys: [:share_id],
      states: :incomplete,
      period: :infinity
    ]

  require Ysc.Logging

  alias Ysc.Events.Event
  alias Ysc.Posts.Post
  alias Ysc.Social
  alias Ysc.Social.Error
  alias Ysc.Social.InstagramImage
  alias Ysc.Social.MetaClient
  alias Ysc.Social.Share

  # Instagram needs a moment to download the image.
  @container_wait_seconds 15

  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(3)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"share_id" => share_id}} = job) do
    case Social.get_share(share_id) do
      %Share{status: "pending"} = share ->
        send_share(share, job)

      # The previous attempt stopped between asking Meta to publish and
      # recording the answer.
      %Share{status: "publishing"} = share ->
        mark_unknown(share, "The website stopped before Meta answered.")

      _ ->
        :ok
    end
  end

  defp send_share(share, job) do
    subject = Social.subject(share)

    if subject.state == :published do
      case MetaClient.fetch_account() do
        {:ok, account} -> deliver(share, account, job)
        {:error, error} -> retry_or_fail(share, error, job)
      end
    else
      mark_failed(share, "The #{Social.kind(subject)} is no longer published.")
    end
  end

  defp deliver(%Share{platform: "facebook"} = share, account, _job) do
    publish(share, fn ->
      MetaClient.publish_page_link(
        account,
        share.caption,
        share |> Social.subject() |> Social.page_url()
      )
    end)
    |> finish(fn id -> "https://www.facebook.com/#{id}" end)
  end

  defp deliver(
         %Share{platform: "instagram"} = share,
         %{instagram_id: nil},
         _job
       ) do
    mark_failed(share, "No Instagram account is linked to the Facebook page.")
  end

  defp deliver(
         %Share{platform: "instagram", container_id: nil} = share,
         account,
         job
       ) do
    image = share |> Social.subject() |> image()

    with {:image, %{} = image} <- {:image, image},
         {:ok, url} <- InstagramImage.publish_copy(image, share.id),
         {:ok, container_id} <-
           MetaClient.create_instagram_container(
             account,
             url,
             share.caption,
             image.alt_text
           ) do
      share
      |> Social.update_share(%{container_id: container_id})
      |> publish_container(account, job)
    else
      {:image, nil} -> mark_failed(share, "Instagram posts need an image.")
      {:error, error} -> retry_or_fail(share, error, job)
    end
  end

  defp deliver(%Share{platform: "instagram"} = share, account, job),
    do: publish_container(share, account, job)

  defp image(%Post{featured_image: image}), do: image
  defp image(%Event{cover_image: image}), do: image

  defp publish_container(share, account, job) do
    case MetaClient.instagram_container_status(account, share.container_id) do
      {:ok, "FINISHED"} ->
        publish(share, fn ->
          MetaClient.publish_instagram_container(account, share.container_id)
        end)
        |> finish(&instagram_permalink(account, &1))

      {:ok, "IN_PROGRESS"} ->
        {:snooze, @container_wait_seconds}

      {:ok, "PUBLISHED"} ->
        mark_unknown(share, "Instagram says this was already published.")

      {:ok, status} ->
        mark_failed(share, "Instagram could not use the image (#{status}).")

      {:error, error} ->
        retry_or_fail(share, error, job)
    end
  end

  # The only place that makes something public.
  defp publish(share, request) do
    share = Social.update_share(share, %{status: "publishing"})
    {share, request.()}
  end

  defp finish({share, {:ok, remote_id}}, permalink) do
    share =
      Social.update_share(share, %{
        status: "posted",
        remote_id: remote_id,
        posted_at: DateTime.utc_now()
      })

    # After recording success: a failed lookup must not look like a failed post.
    if url = permalink.(remote_id),
      do: Social.update_share(share, %{permalink: url})

    :ok
  end

  defp finish({share, {:error, %Error{} = error}}, _permalink) do
    if Error.ambiguous?(error),
      do: mark_unknown(share, error.message),
      else: mark_failed(share, message(error))
  end

  defp instagram_permalink(account, media_id) do
    case MetaClient.instagram_permalink(account, media_id) do
      {:ok, url} -> url
      {:error, _} -> nil
    end
  end

  # Only for steps before the publish request, which are safe to repeat.
  defp retry_or_fail(share, error, job) do
    if retryable?(error) and job.attempt < job.max_attempts do
      {:error, error}
    else
      mark_failed(share, message(error))
    end
  end

  defp retryable?(%Error{} = error), do: Error.transient?(error)
  defp retryable?({:http_status, status}), do: status >= 500
  defp retryable?(%Req.TransportError{}), do: true
  defp retryable?(:upload_failed), do: true
  defp retryable?(_), do: false

  defp message(%Error{type: :auth, message: message}),
    do:
      "The website's access to the account needs to be renewed. Meta said: #{message}"

  defp message(%Error{message: message}), do: message
  defp message(_), do: "The image could not be prepared."

  defp mark_failed(share, message) do
    log(share, "failed", message)
    Social.update_share(share, %{status: "failed", error_message: message})
    :ok
  end

  defp mark_unknown(share, message) do
    log(share, "unknown", message)
    Social.update_share(share, %{status: "unknown", error_message: message})
    :ok
  end

  defp log(share, status, message) do
    Ysc.Logging.error("Sharing to social media did not succeed",
      extra: %{
        share_id: share.id,
        post_id: share.post_id,
        event_id: share.event_id,
        platform: share.platform,
        status: status,
        message: message
      },
      tags: %{worker: "YscWeb.Workers.SocialShareWorker"}
    )
  end
end
