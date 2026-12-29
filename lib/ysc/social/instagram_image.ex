defmodule Ysc.Social.InstagramImage do
  @moduledoc """
  Makes a copy of a library image that Instagram accepts.

  Instagram takes only JPEG, and only shapes between 4:5 (portrait) and 1.91:1
  (landscape); the site stores WebP in any shape. Images outside that range,
  such as event posters, get white bars rather than losing their edges.
  """

  require Ysc.Logging

  alias Ysc.Http.UrlFetchGuard
  alias Ysc.Media
  alias Ysc.Media.ImageOps

  @max_side 1440
  @min_ratio 0.8
  @max_ratio 1.91

  @doc "Uploads the JPEG copy and returns `{:ok, public_url}`."
  def publish_copy(%Media.Image{} = image, share_id) do
    path =
      Path.join(System.tmp_dir!(), "social_share_#{Ecto.ULID.generate()}.jpg")

    try do
      with {:ok, body} <- download(Media.Image.display_path(image)),
           {:ok, source} <- Image.from_binary(body),
           {:ok, prepared} <- prepare(source),
           {:ok, _} <- Image.write(prepared, path, quality: 88) do
        upload(path, share_id)
      end
    after
      File.rm(path)
    end
  end

  # The uploader raises when storage is unavailable.
  defp upload(path, share_id) do
    # A new name for every attempt: the CDN keeps the old file for a day.
    key = "social/#{share_id}-#{Ecto.ULID.generate()}.jpg"
    result = Media.upload_file_to_s3(path, key, content_type: "image/jpeg")

    {:ok, result[:body][:location]}
  rescue
    error ->
      Ysc.Logging.warning("Uploading an image for Instagram failed",
        share_id: share_id,
        error: Exception.message(error)
      )

      {:error, :upload_failed}
  end

  @doc "Rotates, flattens, shrinks and pads `image` to fit Instagram's rules."
  def prepare(image) do
    with {:ok, image} <- ImageOps.autorotate(image),
         {:ok, image} <- ImageOps.flatten_alpha(image),
         {:ok, image} <- Image.to_colorspace(image, :srgb),
         {:ok, image} <- Image.thumbnail(image, @max_side, resize: :down) do
      {width, height} = canvas(Image.width(image), Image.height(image))
      Image.embed(image, width, height, background: :white)
    end
  end

  @doc "Smallest canvas around `width` x `height` with a shape Instagram accepts."
  def canvas(width, height) do
    ratio = width / height

    cond do
      ratio < @min_ratio -> {ceil(height * @min_ratio), height}
      ratio > @max_ratio -> {width, ceil(width / @max_ratio)}
      true -> {width, height}
    end
  end

  defp download(url) when is_binary(url) do
    opts =
      [
        receive_timeout: 30_000,
        max_redirects: 0,
        decode_body: false,
        retry: false
      ]
      |> Keyword.merge(Application.get_env(:ysc, :social_image_req_options, []))

    with :ok <- UrlFetchGuard.validate_url_for_server_fetch(url),
         {:ok, %Req.Response{status: 200, body: body}} <- Req.get(url, opts) do
      {:ok, body}
    else
      {:ok, %Req.Response{status: status}} -> {:error, {:http_status, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp download(_), do: {:error, :no_image}
end
