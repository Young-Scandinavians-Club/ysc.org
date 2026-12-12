defmodule Ysc.Events.Audit do
  @moduledoc """
  Audit log for edits to events and their ticket tiers.

  Every create, update and delete goes through `audited_insert/2`,
  `audited_update/2` or `audited_delete/2`. Each wraps the repo call and the
  `Ysc.Events.AuditLog` insert in one transaction, so an edit and its history
  are saved together or not at all. Updates that change nothing write no row.

  ## Options

    * `:actor_id` - id of the user making the change. `:actor` may be given
      instead as a `%User{}`. Leave both out (or pass `:system`) for changes
      made by the system, which are stored with no actor.
    * `:stale_error_field` - passed through to `Repo.update/2`.

  Bookkeeping columns (`updated_by_id`, `lock_version`, timestamps) are not
  logged. Long strings are truncated so one edit of a long description does not
  bloat the table.
  """
  import Ecto.Query, only: [from: 2]

  alias Ecto.Multi
  alias Ysc.Events.AuditLog
  alias Ysc.Events.Event
  alias Ysc.Events.TicketTier
  alias Ysc.Repo

  @ignored_fields [
    :id,
    :inserted_at,
    :updated_at,
    :updated_by_id,
    :lock_version
  ]
  @max_string_length 500

  # Ecto.Multi opacity vs MapSet triggers Dialyzer call_without_opaque (same
  # pattern as `Ysc.Events.event_insert_multi/2`).
  @dialyzer {:nowarn_function,
             audited_insert: 2, audited_update: 2, audited_delete: 2}
  @default_limit 100

  ## Writing

  @doc """
  Inserts the changeset's record and logs a `:created` entry.
  """
  def audited_insert(%Ecto.Changeset{} = changeset, opts \\ []) do
    Multi.new()
    |> Multi.insert(:record, changeset)
    |> Multi.run(:audit, fn repo, %{record: record} ->
      record(repo, :created, record, opts)
    end)
    |> run()
  end

  @doc """
  Updates the changeset's record and logs an `:updated` entry holding the
  `[old, new]` value of every field that changed.
  """
  def audited_update(%Ecto.Changeset{} = changeset, opts \\ []) do
    {repo_opts, opts} = Keyword.split(opts, [:stale_error_field])

    Multi.new()
    |> Multi.update(:record, changeset, repo_opts)
    |> Multi.run(:audit, fn repo, %{record: record} ->
      record(
        repo,
        :updated,
        record,
        Keyword.put(opts, :changes, changes_between(changeset.data, record))
      )
    end)
    |> run()
  end

  @doc """
  Deletes the record and logs a `:deleted` entry holding the values it had in the
  database. Returns `{:error, :not_found}` if it is already gone.
  """
  def audited_delete(%schema{id: id}, opts \\ []) do
    Multi.new()
    # Reload under a lock so the entry holds what the database had, not the
    # caller's possibly stale copy, and a concurrent edit can't slip in between.
    |> Multi.run(:current, fn repo, _changes ->
      case repo.one(from(r in schema, where: r.id == ^id, lock: "FOR UPDATE")) do
        nil -> {:error, :not_found}
        current -> {:ok, current}
      end
    end)
    |> Multi.delete(:record, fn %{current: current} -> current end)
    |> Multi.run(:audit, fn repo, %{record: deleted} ->
      record(repo, :deleted, deleted, opts)
    end)
    |> run()
  end

  @doc """
  Inserts one audit row for `record` using `repo` (the transaction's repo when
  called from `Ecto.Multi.run/3`).

  `action` is `:created`, `:updated` or `:deleted`. For `:updated` pass the
  precomputed `:changes` option; an empty map writes nothing and returns
  `{:ok, nil}`.
  """
  def record(repo, action, record, opts \\ []) do
    changes =
      case action do
        :updated -> Keyword.fetch!(opts, :changes)
        :created -> snapshot(record, :created)
        :deleted -> snapshot(record, :deleted)
      end

    if changes == %{} do
      {:ok, nil}
    else
      {subject_type, event_id, label} = subject(record)

      repo.insert(%AuditLog{
        event_id: event_id,
        actor_id: actor_id(opts),
        action: action,
        subject_type: subject_type,
        subject_id: record.id,
        subject_label: label,
        changes: changes
      })
    end
  end

  @doc """
  Resolves the acting user's id from `:actor_id` or `:actor` in `opts`.
  Returns `nil` for the system.
  """
  def actor_id(opts) when is_list(opts) do
    case Keyword.get(opts, :actor_id) || Keyword.get(opts, :actor) do
      %{id: id} -> id
      id when is_binary(id) -> id
      _ -> nil
    end
  end

  defp run(multi) do
    case Repo.transaction(multi) do
      {:ok, %{record: record}} -> {:ok, record}
      {:error, :record, changeset, _changes} -> {:error, changeset}
      {:error, :current, reason, _changes} -> {:error, reason}
      {:error, :audit, reason, _changes} -> {:error, reason}
    end
  end

  defp subject(%Event{} = event), do: {:event, event.id, event.title}

  defp subject(%TicketTier{} = tier),
    do: {:ticket_tier, tier.event_id, tier.name}

  ## Diffing

  @doc """
  Returns `%{"field" => [old, new]}` for every loggable field whose serialised
  value differs between two structs of the same schema.
  """
  def changes_between(old, new) do
    new.__struct__
    |> loggable_fields()
    |> Enum.sort()
    |> Enum.reduce(%{}, fn field, acc ->
      before = Map.get(old, field)
      after_value = Map.get(new, field)

      # Compare the full values: two long strings can share their first
      # @max_string_length characters and still differ.
      if serialize(before, :infinity) == serialize(after_value, :infinity) do
        acc
      else
        Map.put(acc, Atom.to_string(field), [
          serialize(before),
          serialize(after_value)
        ])
      end
    end)
  end

  defp snapshot(record, action) do
    record.__struct__
    |> loggable_fields()
    |> Enum.sort()
    |> Enum.reduce(%{}, fn field, acc ->
      case Map.get(record, field) do
        value when value in [nil, []] ->
          acc

        value ->
          serialized = serialize(value)

          pair =
            if action == :created,
              do: [nil, serialized],
              else: [serialized, nil]

          Map.put(acc, Atom.to_string(field), pair)
      end
    end)
  end

  defp loggable_fields(schema),
    do: schema.__schema__(:fields) -- @ignored_fields

  ## Serialising values to JSON-safe terms

  # `limit` caps string length; `:infinity` keeps whole values for comparing.
  defp serialize(value), do: serialize(value, @max_string_length)

  defp serialize(nil, _limit), do: nil
  defp serialize(value, _limit) when is_boolean(value), do: value
  defp serialize(value, _limit) when is_atom(value), do: Atom.to_string(value)

  defp serialize(value, limit) when is_binary(value) do
    if limit != :infinity and String.length(value) > limit do
      String.slice(value, 0, limit) <>
        "… (#{String.length(value)} characters)"
    else
      value
    end
  end

  defp serialize(%Money{amount: amount, currency: currency}, _limit),
    do:
      "#{currency} #{amount |> Decimal.round(2) |> Decimal.to_string(:normal)}"

  defp serialize(%Decimal{} = value, _limit),
    do: Decimal.to_string(value, :normal)

  defp serialize(%DateTime{} = value, _limit), do: DateTime.to_iso8601(value)

  defp serialize(%NaiveDateTime{} = value, _limit),
    do: NaiveDateTime.to_iso8601(value)

  defp serialize(%Date{} = value, _limit), do: Date.to_iso8601(value)
  defp serialize(%Time{} = value, _limit), do: Time.to_iso8601(value)

  defp serialize(%{__struct__: schema} = struct, limit) do
    if function_exported?(schema, :__schema__, 1) do
      struct
      |> Map.take(schema.__schema__(:fields))
      |> serialize(limit)
    else
      inspect(struct)
    end
  end

  defp serialize(value, limit) when is_map(value) do
    Map.new(value, fn {key, val} -> {to_string(key), serialize(val, limit)} end)
  end

  defp serialize(value, limit) when is_list(value),
    do: Enum.map(value, &serialize(&1, limit))

  defp serialize(value, _limit) when is_number(value), do: value
  defp serialize(value, _limit), do: inspect(value)

  ## Reading

  @doc """
  Returns the audit entries for an event (its own edits and its ticket tiers'),
  newest first, with the actor loaded.

  Options: `:limit` (default #{@default_limit}).
  """
  def list_for_event(event_id, opts \\ []) do
    event_id
    |> list_for_event_query(Keyword.get(opts, :limit, @default_limit))
    |> Repo.all()
  end

  defp list_for_event_query(event_id, limit) do
    from(l in AuditLog,
      where: l.event_id == ^event_id,
      order_by: [desc: l.inserted_at, desc: l.id],
      limit: ^limit,
      preload: [
        actor:
          ^from(u in Ysc.Accounts.User,
            select: struct(u, [:id, :first_name, :last_name])
          )
      ]
    )
  end

  @doc false
  def ci_query_explain_query do
    list_for_event_query(Ysc.Ci.QueryExplain.Fixtures.ulid(), @default_limit)
  end
end
