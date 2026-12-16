defmodule YscWeb.AdminFlopHelpers do
  @moduledoc """
  Shared helpers for admin Flop list LiveViews (pagination URLs, title search, etc.).
  """

  @flop_keys ~w(order_by order_directions page page_size limit offset filters)

  @doc """
  Drops Flop pagination and filter keys from route params so they can be
  re-appended by `<.admin_flop_pagination>`.
  """
  @spec non_flop_params(map() | any()) :: map()
  def non_flop_params(params) when is_map(params),
    do: Map.drop(params, @flop_keys)

  def non_flop_params(_), do: %{}

  @doc """
  Returns the current title `ilike` search query from Flop meta, or `""`.
  """
  @spec title_search_query(term()) :: String.t()
  def title_search_query(nil), do: ""

  def title_search_query(%{flop: %{filters: filters}}) when is_list(filters) do
    case Enum.find(filters, &(&1.field == :title)) do
      %{value: value} when is_binary(value) -> value
      _ -> ""
    end
  end

  def title_search_query(_), do: ""

  @doc """
  Builds indexed Flop filter params for a title search, preserving other filters.

  Accepts `nil` meta (e.g. before the first list load completes).
  """
  @spec build_title_search_filter_params(term(), String.t()) :: map()
  def build_title_search_filter_params(meta, query) do
    filters =
      case meta do
        %{flop: %{filters: filters}} when is_list(filters) -> filters
        _ -> []
      end

    filters
    |> build_title_search_filters(query)
    |> filters_to_params()
  end

  @doc """
  Replaces any existing title filter with `query`, or removes it when empty.
  """
  @spec build_title_search_filters([Flop.Filter.t()], String.t()) :: [
          Flop.Filter.t()
        ]
  def build_title_search_filters(filters, query) when is_list(filters) do
    filters
    |> Enum.reject(&(&1.field == :title))
    |> then(fn remaining ->
      if query != "" do
        [%Flop.Filter{field: :title, op: :ilike, value: query} | remaining]
      else
        remaining
      end
    end)
  end

  @doc """
  Converts Flop filters into the indexed params map used in admin list URLs.
  """
  @spec filters_to_params([Flop.Filter.t()]) :: map()
  def filters_to_params(filters) when is_list(filters) do
    filters
    |> Enum.with_index()
    |> Enum.into(%{}, fn {filter, idx} ->
      {"#{idx}",
       %{
         "field" => "#{filter.field}",
         "op" => "#{filter.op}",
         "value" => filter_value_param(filter.value)
       }}
    end)
  end

  defp filter_value_param(values) when is_list(values),
    do: Enum.map(values, &to_string/1)

  defp filter_value_param(value), do: "#{value}"

  @doc """
  Active filter chips for an admin list, one per selected value.

  `fields` is the same keyword list passed to `<.filter_form>`; only filters on
  those fields become chips (so title search, which has its own search bar, is
  skipped). Each chip is `%{field, value, label, value_label}` where the labels
  come from the field's `:label` and `:options`.

  ## Examples

      iex> meta = %{flop: %{filters: [%Flop.Filter{field: :state, op: :in, value: ["draft"]}]}}
      iex> fields = [state: [label: "Status", options: [{"Draft", :draft}]]]
      iex> YscWeb.AdminFlopHelpers.active_filter_chips(meta, fields)
      [%{field: :state, value: "draft", label: "Status", value_label: "Draft"}]
  """
  @spec active_filter_chips(term(), keyword()) :: [map()]
  def active_filter_chips(%{flop: %{filters: filters}}, fields)
      when is_list(filters) and is_list(fields) do
    Enum.flat_map(filters, fn %Flop.Filter{field: field, value: value} ->
      case Keyword.get(fields, field) do
        nil ->
          []

        config ->
          value
          |> List.wrap()
          |> Enum.reject(&(to_string(&1) == ""))
          |> Enum.map(fn v ->
            %{
              field: field,
              value: to_string(v),
              label: Keyword.get(config, :label, humanize_field(field)),
              value_label: option_label(Keyword.get(config, :options), v)
            }
          end)
      end
    end)
  end

  def active_filter_chips(_meta, _fields), do: []

  @doc """
  Route params for the list with one filter value removed.

  Pagination is reset, other route params (tab, date range, ...) are kept, and
  a filter whose last value is removed disappears entirely.
  """
  @spec params_without_filter_value(map(), term(), atom(), String.t()) :: map()
  def params_without_filter_value(params, meta, field, value)
      when is_map(params) do
    filters =
      case meta do
        %{flop: %{filters: filters}} when is_list(filters) -> filters
        _ -> []
      end

    remaining =
      Enum.flat_map(filters, fn %Flop.Filter{} = filter ->
        if filter.field == field do
          case filter.value
               |> List.wrap()
               |> Enum.reject(&(to_string(&1) == value)) do
            [] -> []
            rest when is_list(filter.value) -> [%{filter | value: rest}]
            [single] -> [%{filter | value: single}]
          end
        else
          [filter]
        end
      end)

    params
    |> reset_filter_params()
    |> Map.put("filters", filters_to_params(remaining))
  end

  @doc """
  Route params with the dropdown filters (the keys of `fields`) and the date
  range removed. Other filters such as the title search, and other params such
  as the active tab, are kept.
  """
  @spec params_without_filters(map(), term(), keyword()) :: map()
  def params_without_filters(params, meta, fields)
      when is_map(params) and is_list(fields) do
    filters =
      case meta do
        %{flop: %{filters: filters}} when is_list(filters) -> filters
        _ -> []
      end

    kept = Enum.reject(filters, &Keyword.has_key?(fields, &1.field))

    params
    |> reset_filter_params()
    |> Map.drop(["date_from", "date_to"])
    |> Map.put("filters", filters_to_params(kept))
  end

  # Removing a filter keeps the admin's sort order and page size; only the
  # page position and the filters themselves are replaced.
  defp reset_filter_params(params),
    do: Map.drop(params, ~w(page offset filters))

  @doc """
  Lowers the list's total count by one after a row was deleted in place, so
  the result summary stays accurate without re-querying. Non-meta values pass
  through unchanged.
  """
  @spec decrement_total_count(term()) :: term()
  def decrement_total_count(%{total_count: count} = meta)
      when is_integer(count) and count > 0,
      do: %{meta | total_count: count - 1}

  def decrement_total_count(meta), do: meta

  @doc """
  Route params with the `date_from` / `date_to` key removed and pagination reset.
  """
  @spec params_without_date(map(), String.t()) :: map()
  def params_without_date(params, key) when is_map(params),
    do: Map.drop(params, [key, "page"])

  @doc """
  Appends `params` as a query string to `path`; returns `path` when empty.
  """
  @spec path_with_params(String.t(), map()) :: String.t()
  def path_with_params(path, params) when is_binary(path) and is_map(params) do
    params = Map.reject(params, fn {_k, v} -> v in [%{}, [], "", nil] end)

    if params == %{},
      do: path,
      else: path <> "?" <> Plug.Conn.Query.encode(params)
  end

  defp option_label(options, value) when is_list(options) do
    Enum.find_value(options, to_string(value), fn
      {label, v} -> if to_string(v) == to_string(value), do: label
      {label, v, _opts} -> if to_string(v) == to_string(value), do: label
      _ -> nil
    end)
  end

  defp option_label(_options, value), do: to_string(value)

  defp humanize_field(field) do
    field |> to_string() |> String.replace("_", " ") |> String.capitalize()
  end

  @doc """
  Builds route params from an admin Flop list filter-form change.

  Date range inputs are not Flop filters; they are stripped from the form
  params, then merged back as `date_from` / `date_to` query params. Empty
  filter values are dropped and the current title search (if any) is preserved.

  `extra` is merged onto the params (e.g. `%{"tab" => "upcoming"}`) before
  the date range is applied.

  ## Examples

      list_filter_params(params, socket.assigns.meta)

      list_filter_params(params, socket.assigns.meta, %{
        "tab" => socket.assigns.active_tab
      })
  """
  @spec list_filter_params(map(), term(), map()) :: map()
  def list_filter_params(params, meta, extra \\ %{}) when is_map(params) do
    date_from = Map.get(params, "date_from", "")
    date_to = Map.get(params, "date_to", "")

    params
    |> Map.drop(["_target", "date_from", "date_to"])
    |> Map.merge(extra)
    |> Map.put(
      "filters",
      params["filters"]
      |> compact_filter_params()
      |> merge_title_filter_into_params(meta)
    )
    |> merge_date_range_into_params(date_from, date_to)
  end

  @doc """
  Adds non-empty `date_from` / `date_to` keys to route params.
  """
  @spec merge_date_range_into_params(map(), String.t(), String.t()) :: map()
  def merge_date_range_into_params(params, date_from, date_to) do
    params
    |> then(fn p ->
      if date_from != "", do: Map.put(p, "date_from", date_from), else: p
    end)
    |> then(fn p ->
      if date_to != "", do: Map.put(p, "date_to", date_to), else: p
    end)
  end

  @doc """
  Normalizes a single filter param map, e.g. `[""]` multi-select values to `""`.
  """
  @spec normalize_filter_value(map()) :: map()
  def normalize_filter_value(%{"value" => [""]} = filter),
    do: Map.replace(filter, "value", "")

  def normalize_filter_value(filter) when is_map(filter), do: filter

  @doc """
  Drops filter params whose value is empty after normalization.
  """
  @spec compact_filter_params(map() | nil) :: map()
  def compact_filter_params(nil), do: %{}

  def compact_filter_params(filter_params) when is_map(filter_params) do
    Enum.reduce(filter_params, %{}, fn {k, v}, acc ->
      updated = normalize_filter_value(v)

      if updated["value"] in ["", nil] do
        acc
      else
        Map.put(acc, k, updated)
      end
    end)
  end

  @doc """
  Re-applies the current title search filter from `meta` onto `updated_filters`.
  """
  @spec merge_title_filter_into_params(map(), term()) :: map()
  def merge_title_filter_into_params(updated_filters, meta)
      when is_map(updated_filters) do
    case title_filter(meta) do
      %{value: value} when is_binary(value) and value != "" ->
        next_idx = map_size(updated_filters)

        Map.put(updated_filters, "#{next_idx}", %{
          "field" => "title",
          "op" => "ilike",
          "value" => value
        })

      _ ->
        updated_filters
    end
  end

  defp title_filter(nil), do: nil

  defp title_filter(%{flop: %{filters: filters}}) when is_list(filters) do
    Enum.find(filters, &(&1.field == :title))
  end

  defp title_filter(_), do: nil
end
