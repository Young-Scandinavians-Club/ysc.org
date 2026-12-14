defmodule Ysc.Bookings.Rooms do
  @moduledoc false
  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.Bookings.Room
  alias Ysc.Bookings.RoomCategory

  ## Rooms

  @doc """
  Lists all rooms, optionally filtered by property.
  """
  def list_rooms(property \\ nil) do
    if property do
      Ysc.Bookings.RoomsListCache.list(property)
    else
      list_rooms_from_db(property)
    end
  end

  def list_rooms_from_db(property \\ nil) do
    query =
      from r in Room,
        order_by: [asc: r.property, asc: r.name],
        preload: [:room_category, :image]

    query =
      if property do
        from r in query, where: r.property == ^property
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Gets a single room.
  """
  def get_room!(id) do
    Repo.get!(Room, id)
    |> Repo.preload([:room_category, :image])
  end

  @doc """
  Fetches rooms by ID in a single query.

  Used for pricing helpers when selected room IDs are not yet in
  `available_rooms` — avoids one `get_room!/1` call per room.
  """
  def list_rooms_by_ids(ids) when is_list(ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if ids == [] do
      []
    else
      from(r in Room, where: r.id in ^ids)
      |> Repo.all()
    end
  end

  @doc """
  Creates a room.
  """
  def create_room(attrs \\ %{}) do
    result =
      %Room{}
      |> Room.changeset(attrs)
      |> Repo.insert()

    case result do
      {:ok, _} -> Ysc.Bookings.RoomsListCache.invalidate()
      _ -> :ok
    end

    result
  end

  @doc """
  Updates a room.
  """
  def update_room(%Room{} = room, attrs) do
    result =
      room
      |> Room.changeset(attrs)
      |> Repo.update()

    case result do
      {:ok, _} -> Ysc.Bookings.RoomsListCache.invalidate()
      _ -> :ok
    end

    result
  end

  @doc """
  Deletes a room.
  """
  def delete_room(%Room{} = room) do
    result = Repo.delete(room)

    case result do
      {:ok, _} -> Ysc.Bookings.RoomsListCache.invalidate()
      _ -> :ok
    end

    result
  end

  ## Room Categories

  @doc """
  Lists all room categories.
  """
  def list_room_categories do
    Repo.all(from rc in RoomCategory, order_by: [asc: rc.name])
  end

  @doc false
  def ci_query_explain_query do
    from(r in Room, where: r.property == :tahoe, limit: 50)
  end
end
