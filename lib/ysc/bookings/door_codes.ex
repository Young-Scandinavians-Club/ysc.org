defmodule Ysc.Bookings.DoorCodes do
  @moduledoc false
  import Ecto.Query, warn: false

  alias Ysc.Repo
  alias Ysc.Bookings.DoorCode

  ## Door Codes

  @doc """
  Gets the currently active door code for a property.
  Returns nil if no active code exists.
  """
  def get_active_door_code(property) do
    from(dc in DoorCode,
      where: dc.property == ^property,
      where: is_nil(dc.active_to),
      order_by: [desc: dc.active_from],
      limit: 1
    )
    |> Repo.one()
  end

  @doc """
  Lists all door codes for a property, ordered by most recent first.
  """
  def list_door_codes(property) do
    from(dc in DoorCode,
      where: dc.property == ^property,
      order_by: [desc: dc.active_from, desc: dc.inserted_at],
      limit: 10
    )
    |> Repo.all()
  end

  @doc """
  Gets the last 3 door codes (excluding the current one if it matches) for a property.
  Used to check for code reuse warnings.
  """
  def get_recent_door_codes(property, exclude_code \\ nil) do
    query =
      from(dc in DoorCode,
        where: dc.property == ^property,
        order_by: [desc: dc.active_from, desc: dc.inserted_at],
        limit: 3
      )

    query =
      if exclude_code do
        from(dc in query, where: dc.code != ^exclude_code)
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Creates a new door code and invalidates all previous codes for the property.

  Sets active_from to the current datetime and active_to to nil (making it active).
  Sets active_to to the current datetime for all other door codes for this property.
  """
  def create_door_code(attrs \\ %{}) do
    property = attrs[:property] || attrs["property"]
    code = attrs[:code] || attrs["code"]

    if is_nil(property) or is_nil(code) do
      {:error, :invalid_attributes}
    else
      case Repo.transaction(fn ->
             now = DateTime.utc_now()

             # Invalidate all previous door codes for this property
             from(dc in DoorCode,
               where: dc.property == ^property,
               where: is_nil(dc.active_to)
             )
             |> Repo.update_all(set: [active_to: now])

             # Create the new door code - normalize all keys to strings
             door_code_attrs =
               attrs
               |> Enum.map(fn
                 {k, v} when is_atom(k) -> {Atom.to_string(k), v}
                 {k, v} -> {k, v}
               end)
               |> Enum.into(%{})
               |> Map.put("active_from", now)
               |> Map.put("active_to", nil)
               |> Map.put("property", property)
               |> Map.put("code", code)

             case %DoorCode{}
                  |> DoorCode.changeset(door_code_attrs)
                  |> Repo.insert() do
               {:ok, door_code} ->
                 door_code

               {:error, changeset} ->
                 Repo.rollback(changeset)
             end
           end) do
        {:ok, door_code} ->
          {:ok, door_code}

        {:error, changeset} ->
          {:error, changeset}

        error ->
          error
      end
    end
  end

  @doc """
  Gets a single door code.
  """
  def get_door_code!(id) do
    Repo.get!(DoorCode, id)
  end

  @doc false
  def ci_query_explain_query do
    from(dc in DoorCode,
      where: dc.property == :tahoe,
      where: is_nil(dc.active_to),
      order_by: [desc: dc.active_from],
      limit: 1
    )
  end
end
