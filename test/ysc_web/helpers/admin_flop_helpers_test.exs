defmodule YscWeb.AdminFlopHelpersTest do
  use ExUnit.Case, async: true

  alias YscWeb.AdminFlopHelpers

  describe "non_flop_params/1" do
    test "drops Flop pagination and filter keys from string-keyed params" do
      params = %{
        "tab" => "upcoming",
        "order_by" => "inserted_at",
        "order_directions" => ["desc"],
        "page" => "2",
        "page_size" => "25",
        "limit" => "50",
        "offset" => "0",
        "filters" => %{"state" => "published"}
      }

      assert AdminFlopHelpers.non_flop_params(params) == %{"tab" => "upcoming"}
    end

    test "preserves atom-keyed Flop params (URL params use string keys)" do
      params = %{
        tab: :drafts,
        page: 3,
        filters: %{state: :draft}
      }

      assert AdminFlopHelpers.non_flop_params(params) == params
    end

    test "returns empty map for non-map input" do
      assert AdminFlopHelpers.non_flop_params(nil) == %{}
      assert AdminFlopHelpers.non_flop_params("page=1") == %{}
    end
  end

  describe "title_search_query/1" do
    test "returns title filter value from meta" do
      meta = %{
        flop: %{
          filters: [
            %Flop.Filter{field: :state, op: :==, value: "published"},
            %Flop.Filter{field: :title, op: :ilike, value: "Viking"}
          ]
        }
      }

      assert AdminFlopHelpers.title_search_query(meta) == "Viking"
    end

    test "returns empty string when no title filter" do
      meta = %{
        flop: %{filters: [%Flop.Filter{field: :state, op: :==, value: "draft"}]}
      }

      assert AdminFlopHelpers.title_search_query(meta) == ""
      assert AdminFlopHelpers.title_search_query(nil) == ""
    end
  end

  describe "build_title_search_filter_params/2" do
    test "builds indexed title filter params and preserves other filters" do
      meta = %{
        flop: %{
          filters: [
            %Flop.Filter{field: :state, op: :==, value: "published"},
            %Flop.Filter{field: :title, op: :ilike, value: "old"}
          ]
        }
      }

      assert AdminFlopHelpers.build_title_search_filter_params(meta, "new") ==
               %{
                 "0" => %{
                   "field" => "title",
                   "op" => "ilike",
                   "value" => "new"
                 },
                 "1" => %{
                   "field" => "state",
                   "op" => "==",
                   "value" => "published"
                 }
               }
    end

    test "removes title filter when query is empty" do
      meta = %{
        flop: %{
          filters: [
            %Flop.Filter{field: :title, op: :ilike, value: "old"},
            %Flop.Filter{field: :state, op: :==, value: "published"}
          ]
        }
      }

      assert AdminFlopHelpers.build_title_search_filter_params(meta, "") == %{
               "0" => %{
                 "field" => "state",
                 "op" => "==",
                 "value" => "published"
               }
             }
    end

    test "handles nil meta" do
      assert AdminFlopHelpers.build_title_search_filter_params(nil, "query") ==
               %{
                 "0" => %{
                   "field" => "title",
                   "op" => "ilike",
                   "value" => "query"
                 }
               }
    end
  end

  describe "list_filter_params/3" do
    test "compacts filters, preserves title search, and merges date range" do
      meta = %{
        flop: %{
          filters: [%Flop.Filter{field: :title, op: :ilike, value: "Viking"}]
        }
      }

      params = %{
        "_target" => ["date_from"],
        "date_from" => "2026-01-01",
        "date_to" => "2026-03-31",
        "filters" => %{
          "0" => %{"field" => "status", "op" => "in", "value" => "draft"},
          "1" => %{"field" => "creator_id", "op" => "in", "value" => [""]}
        }
      }

      assert AdminFlopHelpers.list_filter_params(params, meta) == %{
               "filters" => %{
                 "0" => %{
                   "field" => "status",
                   "op" => "in",
                   "value" => "draft"
                 },
                 "1" => %{
                   "field" => "title",
                   "op" => "ilike",
                   "value" => "Viking"
                 }
               },
               "date_from" => "2026-01-01",
               "date_to" => "2026-03-31"
             }
    end

    test "merges extra keys such as tab" do
      params = %{
        "date_from" => "2026-08-01",
        "date_to" => "",
        "filters" => %{}
      }

      assert AdminFlopHelpers.list_filter_params(params, nil, %{
               "tab" => "upcoming"
             }) == %{
               "filters" => %{},
               "tab" => "upcoming",
               "date_from" => "2026-08-01"
             }
    end

    test "drops LiveView internals and empty date keys" do
      params = %{
        "_target" => ["filters", "0", "value"],
        "date_from" => "",
        "date_to" => "",
        "filters" => %{
          "0" => %{"field" => "state", "op" => "in", "value" => ""}
        }
      }

      assert AdminFlopHelpers.list_filter_params(params, nil) == %{
               "filters" => %{}
             }
    end
  end

  describe "merge_date_range_into_params/3" do
    test "adds non-empty date range keys" do
      assert AdminFlopHelpers.merge_date_range_into_params(
               %{"tab" => "all"},
               "2026-01-01",
               ""
             ) ==
               %{"tab" => "all", "date_from" => "2026-01-01"}

      assert AdminFlopHelpers.merge_date_range_into_params(
               %{},
               "",
               "2026-12-31"
             ) == %{
               "date_to" => "2026-12-31"
             }
    end

    test "skips empty date range keys" do
      assert AdminFlopHelpers.merge_date_range_into_params(
               %{"tab" => "all"},
               "",
               ""
             ) == %{
               "tab" => "all"
             }
    end
  end

  describe "compact_filter_params/1" do
    test "drops empty values and normalizes multi-select blanks" do
      assert AdminFlopHelpers.compact_filter_params(%{
               "0" => %{
                 "field" => "state",
                 "op" => "==",
                 "value" => "published"
               },
               "1" => %{"field" => "author", "op" => "==", "value" => ""},
               "2" => %{"field" => "tag", "op" => "==", "value" => [""]}
             }) == %{
               "0" => %{
                 "field" => "state",
                 "op" => "==",
                 "value" => "published"
               }
             }
    end

    test "returns empty map for nil" do
      assert AdminFlopHelpers.compact_filter_params(nil) == %{}
    end
  end

  describe "merge_title_filter_into_params/2" do
    test "re-applies active title filter from meta" do
      meta = %{
        flop: %{
          filters: [%Flop.Filter{field: :title, op: :ilike, value: "keep"}]
        }
      }

      assert AdminFlopHelpers.merge_title_filter_into_params(
               %{"0" => %{"field" => "state"}},
               meta
             ) ==
               %{
                 "0" => %{"field" => "state"},
                 "1" => %{
                   "field" => "title",
                   "op" => "ilike",
                   "value" => "keep"
                 }
               }
    end

    test "leaves params unchanged when title filter is absent or empty" do
      updated = %{"0" => %{"field" => "state"}}

      assert AdminFlopHelpers.merge_title_filter_into_params(updated, nil) ==
               updated

      meta = %{
        flop: %{filters: [%Flop.Filter{field: :title, op: :ilike, value: ""}]}
      }

      assert AdminFlopHelpers.merge_title_filter_into_params(updated, meta) ==
               updated
    end
  end

  describe "filter chips" do
    @fields [
      state: [
        label: "Status",
        options: [{"Published", :published}, {"Draft", :draft}]
      ],
      organizer_id: [label: "Created by", options: [{"Astrid", "abc"}]]
    ]

    defp chips_meta(filters), do: %{flop: %{filters: filters}}

    defp filter(field, value, op \\ :in),
      do: %Flop.Filter{field: field, op: op, value: value}

    test "active_filter_chips/2 returns one chip per selected value with labels" do
      meta =
        chips_meta([
          filter(:state, ["published", "draft"]),
          filter(:organizer_id, ["abc"]),
          filter(:title, "gala", :ilike)
        ])

      assert [
               %{field: :state, value: "published", label: "Status"} = first,
               %{field: :state, value: "draft", value_label: "Draft"},
               %{
                 field: :organizer_id,
                 label: "Created by",
                 value_label: "Astrid"
               }
             ] = AdminFlopHelpers.active_filter_chips(meta, @fields)

      assert first.value_label == "Published"
    end

    test "active_filter_chips/2 ignores the title search and unknown metas" do
      assert AdminFlopHelpers.active_filter_chips(
               chips_meta([filter(:title, "gala", :ilike)]),
               @fields
             ) == []

      assert AdminFlopHelpers.active_filter_chips(nil, @fields) == []
    end

    test "params_without_filter_value/4 drops one value and keeps the rest" do
      meta =
        chips_meta([
          filter(:state, ["published", "draft"]),
          filter(:title, "gala", :ilike)
        ])

      params = %{"tab" => "all", "page" => "3", "date_from" => "2026-01-01"}

      result =
        AdminFlopHelpers.params_without_filter_value(
          params,
          meta,
          :state,
          "published"
        )

      assert result["tab"] == "all"
      assert result["date_from"] == "2026-01-01"
      refute Map.has_key?(result, "page")

      assert result["filters"] == %{
               "0" => %{"field" => "state", "op" => "in", "value" => ["draft"]},
               "1" => %{"field" => "title", "op" => "ilike", "value" => "gala"}
             }
    end

    test "params_without_filter_value/4 removes a filter whose last value goes" do
      meta = chips_meta([filter(:state, ["draft"])])

      assert %{"filters" => filters} =
               AdminFlopHelpers.params_without_filter_value(
                 %{},
                 meta,
                 :state,
                 "draft"
               )

      assert filters == %{}
    end

    test "params_without_filters/3 clears dropdown filters and dates, keeps search and tab" do
      meta =
        chips_meta([
          filter(:state, ["draft"]),
          filter(:title, "gala", :ilike)
        ])

      result =
        AdminFlopHelpers.params_without_filters(
          %{"tab" => "past", "date_from" => "2026-01-01", "page" => "2"},
          meta,
          @fields
        )

      assert result["tab"] == "past"
      refute Map.has_key?(result, "date_from")
      refute Map.has_key?(result, "page")

      assert result["filters"] == %{
               "0" => %{"field" => "title", "op" => "ilike", "value" => "gala"}
             }
    end

    test "removing filters keeps sort order and page size but resets the page" do
      meta = chips_meta([filter(:state, ["draft", "published"])])

      params = %{
        "order_by" => ["title"],
        "order_directions" => ["asc"],
        "page_size" => "50",
        "page" => "4",
        "offset" => "150"
      }

      for result <- [
            AdminFlopHelpers.params_without_filter_value(
              params,
              meta,
              :state,
              "draft"
            ),
            AdminFlopHelpers.params_without_filters(params, meta, @fields)
          ] do
        assert result["order_by"] == ["title"]
        assert result["order_directions"] == ["asc"]
        assert result["page_size"] == "50"
        refute Map.has_key?(result, "page")
        refute Map.has_key?(result, "offset")
      end
    end

    test "decrement_total_count/1 lowers the count and never goes negative" do
      assert AdminFlopHelpers.decrement_total_count(%{total_count: 3}) ==
               %{total_count: 2}

      assert AdminFlopHelpers.decrement_total_count(%{total_count: 0}) ==
               %{total_count: 0}

      assert AdminFlopHelpers.decrement_total_count(nil) == nil
    end

    test "params_without_date/2 drops one date key and resets paging" do
      assert AdminFlopHelpers.params_without_date(
               %{"date_from" => "a", "date_to" => "b", "page" => "2"},
               "date_from"
             ) == %{"date_to" => "b"}
    end

    test "path_with_params/2 encodes nested list values and skips empties" do
      assert AdminFlopHelpers.path_with_params("/admin/events", %{
               "filters" => %{}
             }) == "/admin/events"

      path =
        AdminFlopHelpers.path_with_params("/admin/events", %{
          "tab" => "all",
          "filters" => %{
            "0" => %{"field" => "state", "op" => "in", "value" => ["draft"]}
          }
        })

      assert path =~ "/admin/events?"
      assert URI.decode(path) =~ "filters[0][value][]=draft"
      assert path =~ "tab=all"
    end

    test "filters_to_params/1 keeps list values intact" do
      assert AdminFlopHelpers.filters_to_params([
               %Flop.Filter{field: :state, op: :in, value: ["a", "b"]}
             ]) == %{
               "0" => %{"field" => "state", "op" => "in", "value" => ["a", "b"]}
             }
    end
  end
end
