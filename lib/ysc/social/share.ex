defmodule Ysc.Social.Share do
  @moduledoc """
  A news post or an event shared to one of the club's social media accounts.

  `status` is one of:

    * `"pending"` - waiting to be sent
    * `"publishing"` - the request that makes it public has been started
    * `"posted"` - live on the network
    * `"failed"` - not sent; `error_message` says why and it can be tried again
    * `"unknown"` - the network never answered the final request, so it may or
      may not be live. A person has to look before it is tried again.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @platforms ~w(facebook instagram)
  @statuses ~w(pending publishing posted failed unknown)

  # Instagram's limits. Facebook allows far more, but nobody reads that much.
  @caption_limits %{"facebook" => 5000, "instagram" => 2200}

  # All retries together take a few minutes.
  @stalled_after_minutes 60

  @primary_key {:id, Ecto.ULID, autogenerate: true}
  @foreign_key_type Ecto.ULID
  @timestamps_opts [type: :utc_datetime]

  @type t :: %__MODULE__{}

  schema "social_shares" do
    # Exactly one of these is set.
    belongs_to :post, Ysc.Posts.Post
    belongs_to :event, Ysc.Events.Event
    belongs_to :requested_by, Ysc.Accounts.User

    field :platform, :string
    field :status, :string, default: "pending"
    field :caption, :string
    field :container_id, :string
    field :remote_id, :string
    field :permalink, :string
    field :error_message, :string
    field :posted_at, :utc_datetime

    timestamps()
  end

  def platforms, do: @platforms

  def caption_limit(platform), do: Map.fetch!(@caption_limits, platform)

  @doc "Changeset for sending (or re-sending) a share with the given caption."
  def request_changeset(%__MODULE__{platform: platform} = share, caption)
      when platform in @platforms do
    share
    |> cast(%{caption: caption}, [:caption])
    |> validate_required([:caption])
    |> validate_length(:caption, max: caption_limit(platform))
    |> change(
      status: "pending",
      container_id: nil,
      remote_id: nil,
      permalink: nil,
      error_message: nil,
      posted_at: nil
    )
    |> unique_constraint(:platform,
      name: :social_shares_post_id_platform_index,
      message: "has already been shared"
    )
    |> unique_constraint(:platform,
      name: :social_shares_event_id_platform_index,
      message: "has already been shared"
    )
    |> foreign_key_constraint(:post_id)
    |> foreign_key_constraint(:event_id)
  end

  @doc "Changeset for what the worker records about a share."
  def progress_changeset(share, attrs) do
    share
    |> cast(attrs, [
      :status,
      :container_id,
      :remote_id,
      :permalink,
      :error_message,
      :posted_at
    ])
    |> validate_inclusion(:status, @statuses)
  end

  @doc "True when a person may send this share (again)."
  def sendable?(nil), do: true

  def sendable?(%__MODULE__{status: status} = share),
    do: status in ["failed", "unknown"] or stalled?(share)

  @doc """
  True when a share should have finished long ago, e.g. because the server was
  shut down during the last attempt. Like `"unknown"`, a person has to look.
  """
  def stalled?(%__MODULE__{
        status: status,
        updated_at: %DateTime{} = updated_at
      })
      when status in ["pending", "publishing"] do
    DateTime.diff(DateTime.utc_now(), updated_at, :minute) >=
      @stalled_after_minutes
  end

  def stalled?(_share), do: false
end
