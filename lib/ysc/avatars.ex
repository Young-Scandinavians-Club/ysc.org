defmodule Ysc.Avatars do
  @moduledoc """
  Context for managing user avatars.

  Handles avatar creation, library retrieval, selection, S3 uploads,
  and OAuth profile image synchronization.
  """
  require Ysc.Logging

  import Ecto.Query

  alias Ysc.Repo
  alias Ysc.Avatars.Avatar
  alias Ysc.Accounts.User
  alias Ysc.S3Config

  @doc """
  Creates a new avatar record for the given user.
  The `user_id` is set explicitly (not via cast) for security.
  """
  def create_avatar(%User{} = user, attrs) do
    %Avatar{}
    |> Avatar.create_changeset(attrs)
    |> Ecto.Changeset.put_change(:user_id, user.id)
    |> Repo.insert()
  end

  @doc """
  Creates an avatar and enqueues processing in a single database transaction.
  """
  def create_avatar_and_enqueue_job(%User{} = user, attrs) do
    Repo.transaction(fn ->
      case create_avatar(user, attrs) do
        {:ok, avatar} ->
          case Oban.insert(YscWeb.Workers.AvatarProcessor.new(%{id: avatar.id})) do
            {:ok, _job} ->
              avatar

            {:error, reason} ->
              Repo.rollback(reason)
          end

        {:error, %Ecto.Changeset{} = changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  Returns the server-controlled MIME type for an avatar file extension.
  """
  def content_type_for_extension(ext) when is_binary(ext), do: mime_for_ext(ext)

  @doc """
  Returns all avatars for a user that have completed processing, most recent first.
  """
  def list_user_avatars(%User{} = user) do
    from(a in Avatar,
      where: a.user_id == ^user.id and a.processing_state == :completed,
      order_by: [desc: a.inserted_at, desc: a.id]
    )
    |> Repo.all()
  end

  @doc """
  Reloads the user's `:current_avatar` association from the database.

  `set_current_avatar/2` updates `current_avatar_id` but keeps whatever
  association was already loaded, so callers that render the new avatar
  must force a reload.
  """
  def preload_current_avatar(%User{} = user) do
    Repo.preload(user, :current_avatar, force: true)
  end

  @doc """
  Gets a single avatar by ID. Returns nil if not found.
  """
  def get_avatar(id), do: Repo.get(Avatar, id)

  @doc """
  Gets a single avatar by ID, raises if not found.
  """
  def get_avatar!(id), do: Repo.get!(Avatar, id)

  @doc """
  Sets the user's current avatar. Verifies the avatar belongs to the user and
  has completed processing.
  """
  def set_current_avatar(%User{} = user, avatar_id) do
    case from(a in Avatar,
           where:
             a.id == ^avatar_id and a.user_id == ^user.id and
               a.processing_state == :completed
         )
         |> Repo.one() do
      nil ->
        {:error, :not_found}

      avatar ->
        user
        |> Ecto.Changeset.change(current_avatar_id: avatar.id)
        |> Repo.update()
    end
  end

  @doc """
  Clears the user's current avatar (resets to default).
  """
  def clear_current_avatar(%User{} = user) do
    user
    |> Ecto.Changeset.change(current_avatar_id: nil)
    |> Repo.update()
  end

  @doc """
  Deletes an avatar owned by the given user, along with its S3 objects.

  Verifies the avatar belongs to the user before deleting. If it's the
  user's current avatar, `current_avatar_id` is cleared automatically by the
  `on_delete: :nilify_all` foreign key.

  S3 cleanup is performed by an Oban job enqueued in the same transaction as
  the database delete, so a transient S3 failure retries via Oban's backoff
  instead of silently leaving the object accessible.
  """
  def delete_avatar(%User{} = user, avatar_id) do
    case from(a in Avatar, where: a.id == ^avatar_id and a.user_id == ^user.id)
         |> Repo.one() do
      nil ->
        {:error, :not_found}

      avatar ->
        keys =
          [
            avatar.original_path,
            avatar.thumb_path,
            avatar.profile_path,
            avatar.large_path
          ]
          |> Enum.map(&avatar_s3_key(&1, avatar.user_id))
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()

        Repo.transaction(fn ->
          with {:ok, deleted} <- Repo.delete(avatar),
               :ok <- enqueue_avatar_cleanup(deleted.id, keys) do
            deleted
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
    end
  end

  defp enqueue_avatar_cleanup(_avatar_id, []), do: :ok

  defp enqueue_avatar_cleanup(avatar_id, keys) do
    bucket = S3Config.avatars_bucket_name()

    Enum.reduce_while(keys, :ok, fn key, :ok ->
      %{"bucket" => bucket, "key" => key, "avatar_id" => avatar_id}
      |> YscWeb.Workers.AvatarCleanupWorker.new()
      |> Oban.insert()
      |> case do
        {:ok, _job} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  # Extracts and validates the S3 key from a stored avatar URL, scoped to the
  # owning user's prefix. Mirrors `YscWeb.Workers.AvatarProcessor.resolve_original_s3_key/1`.
  defp avatar_s3_key(nil, _user_id), do: nil

  defp avatar_s3_key(url, user_id) when is_binary(url) do
    bucket_prefix = S3Config.avatars_bucket_name() <> "/"
    prefix = "#{user_id}/"

    key =
      url
      |> then(&(URI.parse(&1).path || ""))
      |> String.trim_leading("/")
      |> URI.decode()

    key =
      if String.starts_with?(key, bucket_prefix) do
        String.replace_prefix(key, bucket_prefix, "")
      else
        key
      end

    cond do
      key == "" -> nil
      not String.starts_with?(key, prefix) -> nil
      String.contains?(key, "..") or String.contains?(key, <<0>>) -> nil
      true -> key
    end
  end

  @doc """
  Updates the processing state and paths on an avatar after processing.
  """
  def update_processed_avatar(%Avatar{} = avatar, attrs) do
    avatar
    |> Avatar.processing_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Sets the processing state on an avatar.
  """
  def set_processing_state(%Avatar{} = avatar, state) do
    avatar
    |> Ecto.Changeset.change(processing_state: state)
    |> Repo.update()
  end

  @doc """
  Uploads a file to the avatars S3 bucket at the given key.
  Returns `{:ok, location}` with the full object URL.
  """
  def upload_to_s3(file_path, key, opts \\ []) do
    case Application.get_env(:ysc, :avatars_s3_uploader) do
      mod when is_atom(mod) and not is_nil(mod) ->
        mod.upload(file_path, key, opts)

      _ ->
        ex_aws_upload_to_s3(file_path, key, opts)
    end
  end

  defp ex_aws_upload_to_s3(file_path, key, opts) do
    bucket = S3Config.avatars_bucket_name()
    key = String.trim_leading(key, "/")

    upload_opts =
      [cache_control: "public, max-age=86400"]
      |> maybe_add_content_type(opts)

    file_path
    |> ExAws.S3.Upload.stream_file()
    |> ExAws.S3.upload(bucket, key, upload_opts)
    |> ExAws.request!()

    # Always derive the public URL from `S3Config` (custom domain when set). ExAws
    # / Tigris may return a `location` on the default `*.fly.storage` host, which
    # must not be stored or exposed when `S3_AVATARS_PUBLIC_BASE_URL` is configured.
    location = S3Config.object_url(key, bucket)

    {:ok, location}
  end

  defp maybe_add_content_type(opts, extra_opts) do
    case Keyword.get(extra_opts, :content_type) do
      nil -> opts
      ct -> Keyword.put(opts, :content_type, ct)
    end
  end

  @doc """
  Synchronizes an OAuth provider's profile image for a user.

  Downloads the image, uploads it to S3, creates an avatar record, and
  enqueues processing. Skips if the `source_url` matches the user's latest
  avatar from the same provider.
  """
  def sync_oauth_avatar(%User{} = _user, nil, _source), do: {:ok, :no_image}
  def sync_oauth_avatar(%User{} = _user, "", _source), do: {:ok, :no_image}

  def sync_oauth_avatar(%User{} = user, image_url, source)
      when source in [:google, :facebook] do
    latest =
      from(a in Avatar,
        where: a.user_id == ^user.id and a.source == ^source,
        order_by: [desc: a.inserted_at],
        limit: 1
      )
      |> Repo.one()

    if latest && latest.source_url == image_url &&
         latest.processing_state == :completed do
      {:ok, :unchanged}
    else
      download_and_create_avatar(user, image_url, source)
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp download_and_create_avatar(user, image_url, source) do
    req_opts =
      [receive_timeout: 15_000]
      |> Keyword.merge(Application.get_env(:ysc, :avatar_oauth_req_opts, []))
      |> Keyword.put(:max_redirects, 0)

    with :ok <- Ysc.Http.UrlFetchGuard.validate_url_for_server_fetch(image_url),
         {:ok, %Req.Response{status: 200, body: body}} <-
           Req.get(image_url, req_opts) do
      do_store_oauth_avatar(user, image_url, source, body)
    else
      {:error, reason}
      when reason in [:blocked_host, :blocked_ip, :blocked_resolved_ip] ->
        Ysc.Logging.warning(
          "OAuth avatar URL rejected by UrlFetchGuard",
          extra: %{user_id: user.id, source: source, reason: reason}
        )

        {:error, :download_failed}

      {:ok, %Req.Response{status: status}} ->
        Ysc.Logging.warning(
          "OAuth avatar download returned status #{status}",
          extra: %{user_id: user.id, source: source, url: image_url}
        )

        {:error, :download_failed}

      {:error, reason} ->
        Ysc.Logging.warning(
          "OAuth avatar download failed: #{inspect(reason)}",
          extra: %{user_id: user.id, source: source}
        )

        {:error, :download_failed}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp do_store_oauth_avatar(user, image_url, source, body)
       when is_binary(body) and byte_size(body) > 0 do
    extension = detect_extension_from_url(image_url)
    avatar_id = Ecto.ULID.generate()
    key = "#{user.id}/#{avatar_id}/original#{extension}"

    tmp_path =
      Path.join(System.tmp_dir!(), "avatar_oauth_#{avatar_id}#{extension}")

    try do
      File.write!(tmp_path, body)

      {:ok, location} =
        upload_to_s3(tmp_path, key, content_type: mime_for_ext(extension))

      case create_avatar_and_enqueue_job(user, %{
             source: source,
             original_path: location,
             source_url: image_url
           }) do
        {:ok, avatar} ->
          {:ok, avatar}

        {:error, reason} ->
          Ysc.Logging.warning("Failed to enqueue avatar processing job",
            extra: %{reason: inspect(reason)}
          )

          {:error, reason}
      end
    after
      File.rm(tmp_path)
    end
  end

  defp detect_extension_from_url(url) do
    path = URI.parse(url).path || ""
    ext = Path.extname(path) |> String.downcase()

    if ext in [".jpg", ".jpeg", ".png", ".webp", ".gif"] do
      ext
    else
      ".jpg"
    end
  end

  defp mime_for_ext(".jpg"), do: "image/jpeg"
  defp mime_for_ext(".jpeg"), do: "image/jpeg"
  defp mime_for_ext(".png"), do: "image/png"
  defp mime_for_ext(".webp"), do: "image/webp"
  defp mime_for_ext(".gif"), do: "image/gif"
  defp mime_for_ext(_), do: "image/jpeg"

  @doc """
  The URL of the user's current avatar at `size`, or `nil` when there is none.

  Re-reads the avatar association even when it is already loaded on `user`, so
  a copy of the user that still holds an avatar from before an upload or delete
  gives the current one. `user.current_avatar_id` must be up to date.
  """
  def current_avatar_url(%User{} = user, size \\ :profile) do
    case Repo.preload(user, :current_avatar, force: true).current_avatar do
      nil -> nil
      avatar -> avatar_url(avatar, size)
    end
  end

  @doc """
  Returns the avatar URL to use for display.
  Prefers `profile_path` by default, falls back through sizes.
  """
  def avatar_url(avatar, size \\ :profile)

  def avatar_url(%Avatar{processing_state: :completed} = avatar, size) do
    case size do
      :thumb -> avatar.thumb_path || avatar.profile_path || avatar.large_path
      :profile -> avatar.profile_path || avatar.large_path || avatar.thumb_path
      :large -> avatar.large_path || avatar.profile_path || avatar.thumb_path
    end
  end

  def avatar_url(_, _), do: nil

  @doc """
  Resolves the avatar URL from a user struct that may have `current_avatar` preloaded.

  Safely checks whether the association is loaded and the avatar has completed
  processing before returning the URL.  Returns `nil` when no avatar is available.
  """
  def subscribe_avatar_updates(user_id) do
    Phoenix.PubSub.subscribe(Ysc.PubSub, avatar_topic(user_id))
  end

  def broadcast_avatar_processed(user_id) do
    Phoenix.PubSub.broadcast(
      Ysc.PubSub,
      avatar_topic(user_id),
      {:avatar_processed, user_id}
    )
  end

  defp avatar_topic(user_id), do: "avatars:user:#{user_id}"

  @chip_user_fields [
    :id,
    :first_name,
    :last_name,
    :email,
    :most_connected_country,
    :current_avatar_id
  ]

  # `<.last_edited_by>` prints first/last name only.
  @name_user_fields [:id, :first_name, :last_name]

  @chip_avatar_fields [
    :id,
    :user_id,
    :processing_state,
    :thumb_path,
    :profile_path,
    :large_path
  ]

  @doc """
  Slim `Avatar` preload query: only the columns needed to pick an image URL.
  """
  def chip_avatar_preload_query do
    from(a in Avatar, select: struct(a, ^@chip_avatar_fields))
  end

  @doc """
  Slim `User` preload query for `<.admin_user_chip>`: name, email, country and
  the user's current avatar, without hashed passwords, bios or Stripe ids.

  Use it wherever an admin list shows a **User** or **Created by** column:

      preload: [user: ^Ysc.Avatars.chip_user_preload_query()]
  """
  def chip_user_preload_query do
    from(u in User,
      select: struct(u, ^@chip_user_fields),
      preload: [current_avatar: ^chip_avatar_preload_query()]
    )
  end

  @doc """
  Slim `User` preload query for `<.last_edited_by>`: id and name, without
  hashed passwords, bios, avatars, or Stripe ids.

  Use it on admin editor loads that show who last edited the record:

      preload: [updated_by: ^Ysc.Avatars.name_user_preload_query()]
  """
  def name_user_preload_query do
    from(u in User, select: struct(u, ^@name_user_fields))
  end

  def resolve_user_avatar_url(user, size \\ :profile)

  def resolve_user_avatar_url(%User{} = user, size) do
    if Ecto.assoc_loaded?(user.current_avatar) do
      avatar_url(user.current_avatar, size)
    else
      nil
    end
  end

  def resolve_user_avatar_url(_user, _size), do: nil

  @doc """
  Returns the image URL to display for a user (uploaded avatar or default country image).
  """
  def display_avatar_url(%User{} = user, size \\ :profile) do
    case resolve_user_avatar_url(user, size) do
      url when is_binary(url) and url != "" -> url
      _ -> default_avatar_path_for_user(user)
    end
  end

  defp default_avatar_path_for_user(%User{} = user) do
    country = Map.get(user, :most_connected_country) || "SE"

    image_id =
      user.id
      |> to_string()
      |> String.replace(~r/[^\d]/, "")
      |> then(fn s -> if s == "", do: "0", else: s end)
      |> String.to_integer()
      |> rem(2)

    default_avatar_path(country, image_id)
  end

  defp default_avatar_path("DK", 0),
    do: "/images/default_avatars/denmark_flag.webp"

  defp default_avatar_path("DK", 1),
    do: "/images/default_avatars/denmark_houses.webp"

  defp default_avatar_path("FI", 0),
    do: "/images/default_avatars/finland_flag.webp"

  defp default_avatar_path("FI", 1),
    do: "/images/default_avatars/finland_house.webp"

  defp default_avatar_path("IS", 0),
    do: "/images/default_avatars/iceland_flag.webp"

  defp default_avatar_path("IS", 1),
    do: "/images/default_avatars/iceland_landscape.webp"

  defp default_avatar_path("NO", 0),
    do: "/images/default_avatars/norway_flag.webp"

  defp default_avatar_path("NO", 1),
    do: "/images/default_avatars/norway_fjord.webp"

  defp default_avatar_path("SE", 0),
    do: "/images/default_avatars/sweden_flag.webp"

  defp default_avatar_path("SE", 1),
    do: "/images/default_avatars/sweden_houses.webp"

  defp default_avatar_path(_, image_id), do: default_avatar_path("SE", image_id)

  @doc false
  def ci_query_explain_query do
    alias Ysc.Ci.QueryExplain.Fixtures

    user_id = Fixtures.user().id

    from(a in Avatar,
      where: a.user_id == ^user_id and a.processing_state == :completed,
      order_by: [desc: a.inserted_at, desc: a.id]
    )
  end
end
