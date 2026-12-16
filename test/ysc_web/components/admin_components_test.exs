defmodule YscWeb.AdminComponentsTest do
  use YscWeb.ConnCase, async: true
  use Phoenix.Component

  require Phoenix.LiveViewTest

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import YscWeb.AdminComponents

  defp sample_meta do
    %Flop.Meta{
      errors: [],
      has_next_page?: true,
      has_previous_page?: true,
      current_page: 2,
      total_pages: 5,
      previous_page: 1,
      next_page: 3,
      flop: %Flop{page: 2, page_size: 10}
    }
  end

  defp picker_item(id, title), do: %{id: id, title: title}

  defp render_ordered_thumbnail_picker(opts) do
    assigns =
      %{
        items: [
          picker_item("p1", "Winter Update"),
          picker_item("p2", "Cabin")
        ],
        selected_ids: [],
        visible_count: 10,
        loaded?: true,
        readonly?: false
      }
      |> Map.merge(Map.new(opts))

    rendered_to_string(~H"""
    <.admin_ordered_thumbnail_picker
      id="newsletter-posts-picker"
      title="Latest news (posts)"
      hint="Click to select or deselect posts to feature. Selected order is preserved."
      items={@items}
      selected_ids={@selected_ids}
      visible_count={@visible_count}
      loaded?={@loaded?}
      readonly?={@readonly?}
      toggle_event="toggle-post"
      show_more_event="show-more-posts"
      loading_label="Loading posts…"
    >
      <:image :let={item}>
        <img src={"/img/#{item.id}"} alt="" />
      </:image>
    </.admin_ordered_thumbnail_picker>
    """)
  end

  defp render_pagination(opts) do
    assigns =
      %{meta: sample_meta(), path: "/admin/items", density: :comfortable}
      |> Map.merge(Map.new(opts))

    Phoenix.LiveViewTest.render_component(
      &admin_flop_pagination/1,
      assigns
    )
  end

  describe "admin_flop_pagination/1" do
    test "renders nothing when meta is nil" do
      html =
        Phoenix.LiveViewTest.render_component(
          &admin_flop_pagination/1,
          %{
            meta: nil,
            path: "/admin/items",
            density: :comfortable
          }
        )

      refute html =~ "hero-chevron-left"
    end

    test "compact density uses tighter vertical padding class" do
      html = render_pagination(%{density: :compact})
      assert html =~ "py-4"
      refute html =~ "py-10"
    end

    test "comfortable density uses roomier vertical padding class" do
      html = render_pagination(%{density: :comfortable})
      assert html =~ "py-10"
      refute html =~ "py-4"
    end

    test "includes navigation icons" do
      html = render_pagination(%{})
      assert html =~ "hero-chevron-left"
      assert html =~ "hero-chevron-right"
    end
  end

  describe "newsletter_edition_status_badge_type/1" do
    test "maps known edition statuses to badge types" do
      assert newsletter_edition_status_badge_type(:draft) == "yellow"
      assert newsletter_edition_status_badge_type(:scheduled) == "sky"
      assert newsletter_edition_status_badge_type(:sent) == "green"
      assert newsletter_edition_status_badge_type(:archived) == "dark"
    end
  end

  describe "newsletter_edition_status_label/1" do
    test "maps known edition statuses to labels" do
      assert newsletter_edition_status_label(:draft) == "Draft"
      assert newsletter_edition_status_label(:scheduled) == "Scheduled"
      assert newsletter_edition_status_label(:sent) == "Sent"
    end

    test "capitalizes unknown statuses" do
      assert newsletter_edition_status_label(:archived) == "Archived"
    end
  end

  describe "newsletter_subscriber_status_badge_type/1" do
    test "maps subscribed flag to badge types" do
      assert newsletter_subscriber_status_badge_type(true) == "green"
      assert newsletter_subscriber_status_badge_type(false) == "zinc"
    end
  end

  describe "newsletter_subscriber_status_label/1" do
    test "maps subscribed flag to labels" do
      assert newsletter_subscriber_status_label(true) == "Active"
      assert newsletter_subscriber_status_label(false) == "Inactive"
    end
  end

  describe "quickbooks_sync_status_badge_type/1" do
    test "maps known sync statuses to badge types" do
      assert quickbooks_sync_status_badge_type("pending") == "yellow"
      assert quickbooks_sync_status_badge_type("synced") == "green"
      assert quickbooks_sync_status_badge_type("failed") == "red"
      assert quickbooks_sync_status_badge_type("processing") == "default"
      assert quickbooks_sync_status_badge_type(nil) == "dark"
    end
  end

  describe "format_quickbooks_sync_error/1" do
    test "returns empty string for nil" do
      assert format_quickbooks_sync_error(nil) == ""
    end

    test "pretty-prints map errors as JSON" do
      assert format_quickbooks_sync_error(%{
               "Fault" => %{"Error" => [%{"Message" => "x"}]}
             }) =~
               "Fault"
    end
  end

  describe "admin_quickbooks_sync_status/1" do
    test "inline layout renders badge only" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_quickbooks_sync_status status="synced" layout={:inline} />
        """)

      assert html =~ "Synced"
      refute html =~ "cursor-help"
    end

    test "stack layout renders error label hint when error_hint is label" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_quickbooks_sync_status
          status="failed"
          error={%{"message" => "timeout"}}
          error_hint={:label}
        />
        """)

      assert html =~ "Failed"
      assert html =~ "Error"
      assert html =~ "timeout"
      assert html =~ "items-start"
    end

    test "stack layout truncates error text when error_hint is truncate" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_quickbooks_sync_status
          status="pending"
          error="Connection refused"
          default_label="unknown"
        />
        """)

      assert html =~ "Pending"
      assert html =~ "Connection refused"
      assert html =~ "truncate"
    end
  end

  describe "admin_magic_search_section/1 and admin_magic_search_link/1" do
    test "renders section title and link row when show? is true" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_magic_search_section title="Events" show?={true}>
          <.admin_magic_search_link navigate="/admin/events/1/edit">
            <div class="font-medium">Summer Gala</div>
          </.admin_magic_search_link>
        </.admin_magic_search_section>
        """)

      assert html =~ "Events"
      assert html =~ "Summer Gala"
      assert html =~ ~s(data-phx-link="redirect")
      assert html =~ "/admin/events/1/edit"
      assert html =~ "data-result-item"
    end

    test "renders nothing when show? is false" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_magic_search_section title="Events" show?={false}>
          <.admin_magic_search_link navigate="/admin/events/1/edit">
            <div class="font-medium">Summer Gala</div>
          </.admin_magic_search_link>
        </.admin_magic_search_section>
        """)

      refute html =~ "Summer Gala"
      refute html =~ "Events"
    end
  end

  describe "admin_list_empty_state/1" do
    test "renders viking empty state with title and suggestion" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_list_empty_state
          title="No results found"
          suggestion="Try adjusting your search term and filters."
        />
        """)

      assert html =~ "No results found"
      assert html =~ "Try adjusting your search term and filters."
      assert html =~ "viking_4.png"
      refute html =~ "Clear filters"
    end

    test "renders patch-based clear filters button" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_list_empty_state
          title="No results found"
          clear_id="clear-empty"
          clear_patch="/admin/users"
        />
        """)

      assert html =~ ~s(id="clear-empty")
      assert html =~ "Clear filters"
      assert html =~ ~s(data-phx-link="patch")
      assert html =~ "/admin/users"
    end

    test "renders event-based clear filters button" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_list_empty_state
          title="No reservations found"
          clear_event="clear-reservation-filters"
        />
        """)

      assert html =~ ~s(phx-click="clear-reservation-filters")
      assert html =~ "Clear filters"
      refute html =~ ~s(data-phx-link="patch")
    end
  end

  describe "admin_prev_next_pagination/1" do
    test "renders page summary and navigation buttons" do
      html =
        Phoenix.LiveViewTest.render_component(
          &admin_prev_next_pagination/1,
          %{
            page: 2,
            entry_count: 15,
            prev_event: "items_prev-page",
            next_event: "items_next-page",
            prev_disabled?: false,
            next_disabled?: false
          }
        )

      assert html =~ "Page 2"
      assert html =~ "Showing 15 entries"
      assert html =~ ~s(phx-click="items_prev-page")
      assert html =~ ~s(phx-click="items_next-page")
      assert html =~ "Previous"
      assert html =~ "Next"
    end

    test "disables previous button on first page" do
      html =
        Phoenix.LiveViewTest.render_component(
          &admin_prev_next_pagination/1,
          %{
            page: 1,
            entry_count: 0,
            prev_event: "items_prev-page",
            next_event: "items_next-page",
            prev_disabled?: true,
            next_disabled?: true
          }
        )

      assert html =~ "disabled"
      assert html =~ "bg-zinc-300"
      refute html =~ "bg-blue-600 hover:bg-blue-700"
    end

    test "uses active button styles when navigation is enabled" do
      html =
        Phoenix.LiveViewTest.render_component(
          &admin_prev_next_pagination/1,
          %{
            page: 3,
            entry_count: 25,
            prev_event: "items_prev-page",
            next_event: "items_next-page",
            prev_disabled?: false,
            next_disabled?: false
          }
        )

      assert html =~ "bg-blue-600 hover:bg-blue-700"
      refute html =~ "bg-zinc-300 text-zinc-500 cursor-not-allowed opacity-50"
    end
  end

  describe "admin_dashed_more_button/1" do
    test "renders a dashed full-width button with label and phx-click" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_dashed_more_button phx-click="show-more">
          Load more
        </.admin_dashed_more_button>
        """)

      assert html =~ ~s(phx-click="show-more")
      assert html =~ "Load more"
      assert html =~ "border-dashed"
      assert html =~ "type=\"button\""
    end

    test "merges optional class onto the button" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_dashed_more_button class="mb-2">x</.admin_dashed_more_button>
        """)

      assert html =~ "mb-2"
    end
  end

  describe "ordered_thumbnail_selected_position/2" do
    test "returns 1-based index when the id is selected" do
      assert ordered_thumbnail_selected_position(["a", "b", "c"], "b") == 2
      assert ordered_thumbnail_selected_position(["a", "b", "c"], :a) == 1
    end

    test "returns nil when the id is not selected" do
      assert ordered_thumbnail_selected_position(["a"], "z") == nil
      assert ordered_thumbnail_selected_position([], "a") == nil
    end
  end

  describe "ordered_thumbnail_selected_items/2" do
    test "returns items in selection order with 1-based positions" do
      items = [
        %{id: "p1", title: "First"},
        %{id: "p2", title: "Second"},
        %{id: "p3", title: "Third"}
      ]

      assert ordered_thumbnail_selected_items(items, ["p3", "p1"]) == [
               {1, %{id: "p3", title: "Third"}},
               {2, %{id: "p1", title: "First"}}
             ]
    end

    test "skips selected ids that are not in the loaded item list" do
      items = [%{id: "p1", title: "First"}]

      assert ordered_thumbnail_selected_items(items, ["missing", "p1"]) == [
               {2, %{id: "p1", title: "First"}}
             ]
    end
  end

  describe "admin_ordered_thumbnail_picker/1" do
    test "renders loading skeleton before picker data is ready" do
      html = render_ordered_thumbnail_picker(loaded?: false)

      assert html =~ ~s(id="newsletter-posts-picker")
      assert html =~ ~s(id="newsletter-posts-picker-loading")
      assert html =~ "rounded-lg border border-zinc-200 bg-white"
      assert html =~ "p-4"
      assert html =~ "Loading posts…"
      assert html =~ "Latest news (posts)"
      refute html =~ ~s(id="newsletter-posts-picker-item-p1")
      refute html =~ "Selected ("
    end

    test "renders tiles, toggle events, and image slot when loaded" do
      html = render_ordered_thumbnail_picker([])

      assert html =~ ~s(id="newsletter-posts-picker-item-p1")
      assert html =~ ~s(phx-click="toggle-post")
      assert html =~ ~s(phx-value-id="p1")
      assert html =~ "Winter Update"
      assert html =~ ~s(src="/img/p1")
      refute html =~ "newsletter-posts-picker-loading"
      refute html =~ "Show more"
    end

    test "shows numbered badges, selected list, and remaining count" do
      items =
        Enum.map(1..3, fn i ->
          picker_item("p#{i}", "Post #{i}")
        end)

      html =
        render_ordered_thumbnail_picker(
          items: items,
          selected_ids: ["p3", "p1"],
          visible_count: 2
        )

      assert html =~ "Show more (1 remaining)"
      assert html =~ ~s(phx-click="show-more-posts")
      assert html =~ "Selected (2)"
      assert html =~ "Post 3"
      assert html =~ "ring-2 ring-blue-500 ring-offset-2"
      assert html =~ "bg-blue-600/20"
    end

    test "hides the grid in readonly mode but still lists selected items" do
      html =
        render_ordered_thumbnail_picker(
          loaded?: true,
          readonly?: true,
          selected_ids: ["p1"]
        )

      refute html =~ "Click to select or deselect"
      refute html =~ ~s(id="newsletter-posts-picker-item-p1")
      refute html =~ "newsletter-posts-picker-loading"
      assert html =~ "Selected (1)"
      assert html =~ "Winter Update"
    end
  end

  describe "admin_grant_entitlement_fields/1" do
    test "renders benefit type radios and default percent_off fields" do
      form =
        Phoenix.Component.to_form(
          %{
            "benefit_kind" => "percent_off",
            "property" => "",
            "expires_on" => "",
            "percent_off" => "",
            "buyout_max_discount" => "",
            "internal_note" => ""
          },
          as: :entitlement
        )

      html =
        Phoenix.LiveViewTest.render_component(
          &admin_grant_entitlement_fields/1,
          %{form: form}
        )

      assert html =~ "Benefit type"
      assert html =~ "Percent off stay"
      assert html =~ "Percent off (e.g. 50)"
      assert html =~ "Buyout max discount (USD)"
      assert html =~ "Internal note (optional)"
      refute html =~ "Free nights count"
    end

    test "renders free nights fields when benefit kind is free_nights" do
      form =
        Phoenix.Component.to_form(
          %{
            "benefit_kind" => "free_nights",
            "property" => "",
            "expires_on" => "",
            "free_nights" => "",
            "max_guests" => "",
            "internal_note" => ""
          },
          as: :entitlement
        )

      html =
        Phoenix.LiveViewTest.render_component(
          &admin_grant_entitlement_fields/1,
          %{form: form}
        )

      assert html =~ "Free nights count"
      assert html =~ "Max guests (optional)"
      refute html =~ "Buyout max discount (USD)"
    end
  end

  describe "admin_table_message/1" do
    test "renders centered table status text with optional id" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_table_message id="entitlements-loading">
          Loading entitlements…
        </.admin_table_message>
        """)

      assert html =~ ~s(id="entitlements-loading")
      assert html =~ "Loading entitlements…"
      assert html =~ "px-4 py-8 text-center text-zinc-500 text-sm"
    end
  end

  describe "admin_th/1" do
    test "renders a left-aligned comfortable header by default" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <table>
          <thead>
            <tr>
              <.admin_th>Reference</.admin_th>
            </tr>
          </thead>
        </table>
        """)

      assert html =~ "Reference"
      assert html =~ "type-eyebrow"
      assert html =~ "px-6 py-3"
      assert html =~ "text-left"
      refute html =~ "text-right"
    end

    test "supports right alignment and compact density" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <table>
          <thead>
            <tr>
              <.admin_th align={:right} density={:compact}>Amount</.admin_th>
            </tr>
          </thead>
        </table>
        """)

      assert html =~ "Amount"
      assert html =~ "text-right"
      assert html =~ "px-4 py-2"
      refute html =~ "px-6 py-3"
    end

    test "medium and tight densities use the matching padding" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <table>
          <thead>
            <tr>
              <.admin_th density={:medium}>User</.admin_th>
              <.admin_th density={:tight}>#</.admin_th>
            </tr>
          </thead>
        </table>
        """)

      assert html =~ "px-4 py-3"
      assert html =~ "px-2 py-2"
    end

    test "center alignment uses table_th chrome" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <table>
          <thead>
            <tr>
              <.admin_th align={:center}>SMS</.admin_th>
            </tr>
          </thead>
        </table>
        """)

      assert html =~ "SMS"
      assert html =~ "text-center"
      assert html =~ ~s(scope="col")
      assert html =~ "type-eyebrow"
    end
  end

  describe "admin_table_card/1" do
    test "renders title, table body, and optional footer" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_table_card
          id="recent-payments-section"
          title="Recent Payments"
          subtitle="All reports in the selected date range"
        >
          <table id="payments-table"></table>
          <:footer>
            <nav id="payments-pagination">Next</nav>
          </:footer>
        </.admin_table_card>
        """)

      assert html =~ ~s(id="recent-payments-section")
      assert html =~ "Recent Payments"
      assert html =~ "All reports in the selected date range"
      assert html =~ ~s(id="payments-table")
      assert html =~ ~s(id="payments-pagination")
      assert html =~ "type-subhead"
      assert html =~ "overflow-x-auto"
    end

    test "omits subtitle when it is not passed" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_table_card title="Ledger Entries">
          <table></table>
        </.admin_table_card>
        """)

      assert html =~ "Ledger Entries"
      refute html =~ "<p class=\"text-sm text-zinc-500 mt-1\">"
    end
  end

  describe "admin_form_card/1" do
    test "renders compact padded card with h2 title" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_form_card
          id="grant-entitlement-card-org"
          title="Grant new benefit"
          class="max-w-4xl"
        >
          <form id="grant-entitlement-form-org"></form>
        </.admin_form_card>
        """)

      assert html =~ ~s(id="grant-entitlement-card-org")
      assert html =~ ~s(id="grant-entitlement-form-org")
      assert html =~ "Grant new benefit"
      assert html =~ "rounded-lg border border-zinc-200 bg-white"
      assert html =~ "p-4"
      assert html =~ "max-w-4xl"
      assert html =~ ~s(<h2 class="text-sm text-zinc-800 mb-3 type-subhead")
      refute html =~ "<h3"
    end

    test "renders nested h3 title when title_level is 3" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_form_card title="Grant new benefit" title_level={3}>
          <form id="grant-entitlement-form"></form>
        </.admin_form_card>
        """)

      assert html =~ ~s(<h3 class="text-sm text-zinc-800 mb-3 type-subhead")
      assert html =~ "Grant new benefit"
      refute html =~ "<h2"
    end

    test "renders comfortable padding without a title for loading skeletons" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_form_card padding={:comfortable} class="space-y-4">
          <div id="skeleton-row"></div>
        </.admin_form_card>
        """)

      assert html =~ ~s(id="skeleton-row")
      assert html =~ "p-6"
      assert html =~ "space-y-4"
      refute html =~ "p-4"
      refute html =~ "Grant new benefit"
      refute html =~ "<h2"
      refute html =~ "<h3"
    end

    test "renders compact untitled card for editor panels" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_form_card id="newsletter-cover-card" class="space-y-3">
          <h2 id="cover-heading">Cover photo</h2>
        </.admin_form_card>
        """)

      assert html =~ ~s(id="newsletter-cover-card")
      assert html =~ ~s(id="cover-heading")
      assert html =~ "rounded-lg border border-zinc-200 bg-white"
      assert html =~ "p-4"
      assert html =~ "space-y-3"
      refute html =~ "p-6"
      refute html =~ ~s(<h2 class="text-sm text-zinc-800 mb-3 type-subhead")
    end
  end

  describe "admin_form_section/1" do
    test "renders title-only editor section chrome" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_form_section title="Cover Image" class="max-w-3xl">
          <div id="cover-picker"></div>
        </.admin_form_section>
        """)

      assert html =~ ~s(id="cover-picker")
      assert html =~ "Cover Image"
      assert html =~ "max-w-3xl"

      assert html =~
               "border border-zinc-200 rounded-sm py-6 px-4 space-y-4 bg-white"

      assert html =~ ~s(<h2 class="text-xl type-subhead")
      refute html =~ "text-zinc-600 text-sm"
    end

    test "renders subtitle, id, and inner content" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_form_section
          id="event-photo-upload-link-card"
          title="Event photo uploads"
          subtitle="Share this link with attendees so they can contribute photos after the event."
        >
          <input id="event-photo-upload-url" />
        </.admin_form_section>
        """)

      assert html =~ ~s(id="event-photo-upload-link-card")
      assert html =~ ~s(id="event-photo-upload-url")
      assert html =~ "Event photo uploads"

      assert html =~
               "Share this link with attendees so they can contribute photos after the event."

      assert html =~ ~s(<p class="text-zinc-600 text-sm")
    end

    test "collapsible renders a closed details disclosure by default" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_form_section id="ext" title="External Ticketing" collapsible>
          <input id="ext-input" />
        </.admin_form_section>
        """)

      assert html =~ "<details"
      assert html =~ "<summary"
      assert html =~ ~s(id="ext-input")
      assert html =~ "External Ticketing"
      refute html =~ ~r/<details[^>]*\sopen/
    end

    test "collapsible with open renders the details expanded" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_form_section id="ext" title="External Ticketing" collapsible open>
          <input id="ext-input" />
        </.admin_form_section>
        """)

      assert html =~ ~r/<details[^>]*\sopen/
    end
  end

  describe "admin_dashboard_panel/1" do
    test "renders comfortable section chrome with title, id, and action link" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_dashboard_panel
          id="dashboard-events-timeline"
          title="Upcoming events"
          padding={:comfortable}
          navigate="/admin/events"
          action="View all"
        >
          <ul id="dashboard-events-list"></ul>
        </.admin_dashboard_panel>
        """)

      assert html =~ ~s(id="dashboard-events-timeline")
      assert html =~ ~s(id="dashboard-events-list")
      assert html =~ "Upcoming events"
      assert html =~ "View all"
      assert html =~ ~s(href="/admin/events")
      assert html =~ "bg-white rounded-sm border border-zinc-200 shadow-xs"
      assert html =~ "p-5 sm:p-6"
      assert html =~ "mb-6 border-b border-zinc-100 pb-3"
      assert html =~ ~s(<h2 class="text-lg text-zinc-900 type-subhead")
      refute html =~ "<h3"
      refute html =~ ~s(<span class="text-xs font-bold text-blue-600 shrink-0")
    end

    test "renders eyebrow h3 title and static action without a navigate path" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_dashboard_panel
          id="dashboard-recent-discussions"
          title="Recent discussions"
          title_style={:eyebrow}
          title_level={3}
          action="View all posts"
          class="mb-8"
        >
          <p id="discussion-empty">No comments</p>
        </.admin_dashboard_panel>
        """)

      assert html =~ ~s(id="dashboard-recent-discussions")
      assert html =~ ~s(id="discussion-empty")
      assert html =~ "Recent discussions"
      assert html =~ "View all posts"
      assert html =~ "mb-8"
      assert html =~ "p-5"
      refute html =~ "p-5 sm:p-6"
      assert html =~ "mb-4"
      refute html =~ "mb-6 border-b"
      assert html =~ ~s(<h3 class="text-sm text-zinc-900 type-eyebrow")
      refute html =~ "<h2"
      refute html =~ "href="
    end

    test "omits the title row when title is not set" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_dashboard_panel id="dashboard-financials" class="space-y-5">
          <h2 id="financials-heading">Financials</h2>
        </.admin_dashboard_panel>
        """)

      assert html =~ ~s(id="dashboard-financials")
      assert html =~ ~s(id="financials-heading")
      assert html =~ "space-y-5"
      refute html =~ "flex items-center justify-between"
      refute html =~ "View all"
    end
  end

  describe "admin_clipboard_button/1" do
    test "icon variant renders compact clipboard control" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_clipboard_button
          id="copy-payment-ref-123"
          variant={:icon}
          copy="PAY-123"
          title="Copy reference ID"
          aria_label="Copy reference ID"
        />
        """)

      assert html =~ ~s(id="copy-payment-ref-123")
      assert html =~ ~s(phx-hook="ClipboardCopy")
      assert html =~ ~s(data-copy="PAY-123")
      assert html =~ ~s(aria-label="Copy reference ID")
      assert html =~ "hero-clipboard"
      assert html =~ "w-4 h-4"
    end

    test "labeled_feedback variant renders label and feedback element" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_clipboard_button
          id="copy-path-btn"
          variant={:labeled_feedback}
          copy_target="image-path-text-original"
          icon="hero-link"
          label="Copy URL"
          title="Copy URL to clipboard"
        />
        """)

      assert html =~ ~s(id="copy-path-btn")
      assert html =~ "Copy URL"
      assert html =~ "hero-link"
      assert html =~ ~s(data-copy-target="image-path-text-original")
      assert html =~ ~s(data-copy-feedback="copy-path-btn-feedback")
      assert html =~ ~s(id="copy-path-btn-feedback")
      assert html =~ "data-copy-feedback-label"
    end
  end

  describe "admin_readonly_copy_field/1" do
    test "renders readonly input and copy button with shared value" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_readonly_copy_field
          id="share-url-input"
          copy_button_id="copy-share-url-btn"
          value="https://ysc.org/events/abc/photos"
        />
        """)

      assert html =~ ~s(id="share-url-input")
      assert html =~ ~s(readonly)
      assert html =~ ~s(value="https://ysc.org/events/abc/photos")
      assert html =~ ~s(id="copy-share-url-btn")
      assert html =~ ~s(phx-hook="ClipboardCopy")
      assert html =~ ~s(data-copy="https://ysc.org/events/abc/photos")
      assert html =~ "Copy link"
      assert html =~ "hero-clipboard"
    end

    test "supports custom label and input classes" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_readonly_copy_field
          id="custom-input"
          copy_button_id="custom-copy-btn"
          value="https://example.com"
          label="Copy URL"
          input_class="flex-1 font-mono text-xs"
        />
        """)

      assert html =~ "Copy URL"
      assert html =~ "font-mono text-xs"
    end
  end

  describe "admin_volunteer_help_banner/1" do
    test "renders interactive help link by default" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_volunteer_help_banner />
        """)

      assert html =~ ~s(id="volunteer-help-banner")
      assert html =~ "Volunteer guides"
      assert html =~ ~s(href="/admin/help")
      assert html =~ "Open Help"
    end

    test "renders non-interactive stub for ghost previews" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_volunteer_help_banner interactive?={false} />
        """)

      assert html =~ "Volunteer guides"
      assert html =~ "Open Help"
      refute html =~ ~s(href="/admin/help")
    end
  end

  describe "admin_country_with_flag/1" do
    test "renders flag and mapped label for a supported country code" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_country_with_flag id="country-sweden" country="SE" />
        """)

      assert html =~ ~s(id="country-sweden")
      assert html =~ "Sweden"
      assert html =~ "fi-se"
    end

    test "renders raw label without a flag for unsupported values" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_country_with_flag country="Oslo" />
        """)

      assert html =~ "Oslo"
      refute html =~ "fi-"
    end

    test "renders an empty span when country is nil" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_country_with_flag id="country-empty" country={nil} />
        """)

      assert html =~ ~s(id="country-empty")
      refute html =~ "fi-"
    end
  end

  describe "admin_user_chip/1" do
    defp chip_user(attrs \\ %{}) do
      Map.merge(
        %{
          id: "01HZ0000000000000000000001",
          first_name: "jane",
          last_name: "doe",
          email: "jane@example.com",
          most_connected_country: "NO",
          current_avatar: nil
        },
        attrs
      )
    end

    test "renders the avatar and title-cased name" do
      assigns = %{user: chip_user()}

      html =
        rendered_to_string(~H"""
        <.admin_user_chip id="chip" user={@user} />
        """)

      assert html =~ ~s(id="chip")
      assert html =~ ~s(data-admin-user-chip="user")
      assert html =~ "Jane Doe"
      assert html =~ "User avatar"
      refute html =~ "jane@example.com"
    end

    test "shows the email subtitle only when asked" do
      assigns = %{user: chip_user()}

      html =
        rendered_to_string(~H"""
        <.admin_user_chip user={@user} size={:md} subtitle={:email} />
        """)

      assert html =~ "jane@example.com"
      assert html =~ "h-8 w-8"
    end

    test "falls back to the email when the user has no name" do
      assigns = %{user: chip_user(%{first_name: nil, last_name: nil})}

      html =
        rendered_to_string(~H"""
        <.admin_user_chip user={@user} subtitle={:email} />
        """)

      assert html =~ "jane@example.com"
      # The email is the name already, so it is not repeated as a subtitle.
      assert length(String.split(html, "jane@example.com")) == 2
    end

    test "renders a muted dash for nil and unloaded users" do
      assigns = %{unloaded: %Ecto.Association.NotLoaded{}}

      nil_html =
        rendered_to_string(~H"""
        <.admin_user_chip user={nil} />
        """)

      unloaded_html =
        rendered_to_string(~H"""
        <.admin_user_chip user={@unloaded} />
        """)

      for html <- [nil_html, unloaded_html] do
        assert html =~ ~s(data-admin-user-chip="empty")
        refute html =~ "User avatar"
      end
    end

    test "renders the inner block after the name" do
      assigns = %{user: chip_user()}

      html =
        rendered_to_string(~H"""
        <.admin_user_chip user={@user}>
          <span id="chip-extra">(f)</span>
        </.admin_user_chip>
        """)

      assert html =~ ~s(id="chip-extra")
    end
  end

  describe "admin_user_chip/1 names" do
    test "title-cases single-case names and keeps mixed-case names as stored" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_user_chip user={%{first_name: "jane", last_name: "DOE", email: "a@b.c"}} />
        <.admin_user_chip user={
          %{first_name: "Ronald", last_name: "McDonald", email: "r@b.c"}
        } />
        """)

      assert html =~ "Jane Doe"
      assert html =~ "Ronald McDonald"
    end
  end

  describe "admin_list_summary/1" do
    defp summary_meta(filters, total) do
      %Flop.Meta{
        flop: %Flop{filters: filters},
        total_count: total,
        errors: []
      }
    end

    defp summary_fields do
      [state: [label: "Status", options: [{"Draft", :draft}, {"Sent", :sent}]]]
    end

    test "shows only the pluralised count when nothing is filtered" do
      assigns = %{meta: summary_meta([], 1_234), fields: summary_fields()}

      html =
        rendered_to_string(~H"""
        <.admin_list_summary
          id="s"
          meta={@meta}
          path="/admin/events"
          fields={@fields}
          noun="event"
        />
        """)

      assert html =~ "1,234 events"
      refute html =~ "Clear all"
    end

    test "uses the singular noun for one result" do
      assigns = %{meta: summary_meta([], 1)}

      html =
        rendered_to_string(~H"""
        <.admin_list_summary id="s" meta={@meta} path="/admin/events" noun="event" />
        """)

      assert html =~ "1 event"
      refute html =~ "1 events"
    end

    test "renders a removable chip per value plus clear all" do
      assigns = %{
        meta:
          summary_meta(
            [%Flop.Filter{field: :state, op: :in, value: ["draft", "sent"]}],
            3
          ),
        fields: summary_fields()
      }

      html =
        rendered_to_string(~H"""
        <.admin_list_summary
          id="s"
          meta={@meta}
          params={%{"tab" => "all"}}
          path="/admin/events"
          fields={@fields}
          noun="event"
        />
        """)

      assert html =~ ~s(id="s-chip-state-draft")
      assert html =~ ~s(id="s-chip-state-sent")
      assert html =~ "Status:"
      assert html =~ "Draft"
      assert html =~ ~s(id="s-clear")
      # removing "draft" keeps "sent" in the link
      assert html =~ "filters[0][value][]=sent"
    end

    test "renders date range chips when a date label is given" do
      assigns = %{meta: summary_meta([], 0)}

      html =
        rendered_to_string(~H"""
        <.admin_list_summary
          id="s"
          meta={@meta}
          params={%{"date_from" => "2026-03-04", "date_to" => "2026-04-01"}}
          path="/admin/events"
          noun="event"
          date_label="Event date"
          date_from="2026-03-04"
          date_to="2026-04-01"
        />
        """)

      assert html =~ ~s(id="s-chip-date_from")
      assert html =~ "From Mar 4, 2026"
      assert html =~ "To Apr 1, 2026"
    end

    test "renders nothing without meta" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_list_summary id="s" meta={nil} path="/admin/events" />
        """)

      refute html =~ ~s(id="s")
    end
  end

  describe "admin_relative_time/1" do
    @now ~U[2026-06-15 12:00:00Z]

    test "reads relative within the week with the exact time on hover" do
      assigns = %{dt: DateTime.add(@now, -3 * 86_400, :second), now: @now}

      html =
        rendered_to_string(~H"""
        <.admin_relative_time id="t" datetime={@dt} now={@now} />
        """)

      assert html =~ "3 days ago"
      assert html =~ ~s(datetime="2026-06-12T12:00:00Z")
      assert html =~ ~s(title="Jun 12, 2026 at 5:00am PT")
    end

    test "falls back to the short date after a week" do
      assigns = %{dt: ~U[2026-05-01 12:00:00Z], now: @now}

      html =
        rendered_to_string(~H"""
        <.admin_relative_time datetime={@dt} now={@now} />
        """)

      assert html =~ "May 1, 2026"
      refute html =~ "ago"
    end

    test "says just now for the last minute and accepts naive datetimes" do
      assigns = %{dt: ~N[2026-06-15 11:59:45], now: @now}

      html =
        rendered_to_string(~H"""
        <.admin_relative_time datetime={@dt} now={@now} />
        """)

      assert html =~ "just now"
    end

    test "renders a dash for nil" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_relative_time datetime={nil} />
        """)

      assert html =~ "—"
      refute html =~ "<time"
    end
  end

  describe "admin_copyable/1" do
    test "renders the content and a copy button carrying the full value" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_copyable id="copy-1" value="ABC-123" label="reference">
          <span id="shown">ABC…</span>
        </.admin_copyable>
        """)

      assert html =~ ~s(id="shown")
      assert html =~ ~s(id="copy-1")
      assert html =~ ~s(phx-hook="ClipboardCopy")
      assert html =~ ~s(data-copy="ABC-123")
      assert html =~ "data-copy-stop"
      assert html =~ ~s(aria-label="Copy reference")
    end
  end

  describe "admin_table_empty_row/1" do
    test "renders a full-width empty row" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <table>
          <tbody>
            <.admin_table_empty_row id="empty" colspan={5}>
              Nothing here.
            </.admin_table_empty_row>
          </tbody>
        </table>
        """)

      assert html =~ ~s(id="empty")
      assert html =~ ~s(colspan="5")
      assert html =~ "Nothing here."
    end
  end

  describe "admin_event_autocomplete/1" do
    defp picker_event(id, title, days, state \\ :published) do
      %{
        id: id,
        title: title,
        start_date: DateTime.add(DateTime.utc_now(), days, :day),
        state: state
      }
    end

    test "renders the search field with the event placeholder" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_event_autocomplete
          id="order-event"
          name="order[event_id]"
          search_event="search-events"
          select_event="select-event"
          clear_event="clear-event"
        />
        """)

      assert html =~ ~s(id="order-event-input")
      assert html =~ ~s(name="order[event_id]")
      assert html =~ "Search events by name"
      refute html =~ "order-event-suggestions"
    end

    test "splits suggestions into upcoming and recent" do
      assigns = %{
        suggestions: [
          picker_event("e1", "Gala Night", 3),
          picker_event("e2", "Spring Mixer", -9)
        ]
      }

      html =
        rendered_to_string(~H"""
        <.admin_event_autocomplete
          id="order-event"
          name="order[event_id]"
          search_event="search-events"
          select_event="select-event"
          clear_event="clear-event"
          suggestions={@suggestions}
        />
        """)

      assert html =~ ~r/Upcoming.*Gala Night.*Recent.*Spring Mixer/s
      assert html =~ ~s(phx-value-id="e1")
    end

    test "counts an event happening today as upcoming" do
      today = Ysc.Events.Picker.today_start()

      assigns = %{
        suggestions: [%{picker_event("e1", "Tonight", 0) | start_date: today}]
      }

      html =
        rendered_to_string(~H"""
        <.admin_event_autocomplete
          id="order-event"
          name="order[event_id]"
          search_event="search-events"
          select_event="select-event"
          clear_event="clear-event"
          suggestions={@suggestions}
        />
        """)

      assert html =~ "Upcoming"
      refute html =~ "Recent"
    end

    test "shows the selected event with its date" do
      assigns = %{selected: picker_event("e1", "Gala Night", 3)}

      html =
        rendered_to_string(~H"""
        <.admin_event_autocomplete
          id="order-event"
          name="order[event_id]"
          search_event="search-events"
          select_event="select-event"
          clear_event="clear-event"
          selected={@selected}
        />
        """)

      assert html =~ "Gala Night"
      assert html =~ ~s(value="e1")
      refute html =~ "order-event-input"
    end

    test "shows each event's date beside its name, in suggestions and when selected" do
      first = picker_event("e1", "Happy Hour", 3)
      second = picker_event("e2", "Happy Hour", 10)
      assigns = %{suggestions: [first, second], selected: first}

      suggestions =
        rendered_to_string(~H"""
        <.admin_event_autocomplete
          id="order-event"
          name="order[event_id]"
          search_event="search-events"
          select_event="select-event"
          clear_event="clear-event"
          suggestions={@suggestions}
        />
        """)

      selected =
        rendered_to_string(~H"""
        <.admin_event_autocomplete
          id="order-event"
          name="order[event_id]"
          search_event="search-events"
          select_event="select-event"
          clear_event="clear-event"
          selected={@selected}
        />
        """)

      assert suggestions =~ event_date(first)
      assert suggestions =~ event_date(second)
      assert selected =~ event_date(first)
    end

    test "event_state/1 only flags events that are not published" do
      assert event_state(picker_event("e1", "A", 3)) == nil
      assert event_state(picker_event("e2", "B", 3, :draft)) == "Draft"
    end
  end

  describe "admin_user_autocomplete/1" do
    test "renders the search input when no user is selected" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_user_autocomplete
          id="grant-user-autocomplete"
          name="ticket_grant[user_id]"
          search_event="search-users"
          select_event="select-user"
          clear_event="clear-user"
        />
        """)

      assert html =~ ~s(id="grant-user-autocomplete")
      assert html =~ ~s(id="grant-user-autocomplete-input")
      assert html =~ "Member"
      assert html =~ "Search by name or email"
      assert html =~ ~s(name="ticket_grant[user_id]")
      refute html =~ "phx-target"
    end

    test "renders the selected member using UserDisplay.full_name" do
      assigns = %{
        selected: %{
          id: "user-1",
          first_name: "ada",
          last_name: "lovelace",
          email: "ada@example.com"
        }
      }

      html =
        rendered_to_string(~H"""
        <.admin_user_autocomplete
          id="grant-user-autocomplete"
          name="ticket_grant[user_id]"
          search_event="search-users"
          select_event="select-user"
          clear_event="clear-user"
          selected={@selected}
        />
        """)

      assert html =~ "Ada Lovelace"
      assert html =~ "ada@example.com"
      assert html =~ ~s(value="user-1")
      refute html =~ "grant-user-autocomplete-input"
    end

    test "forwards phx-target onto search and select controls" do
      assigns = %{
        results: [
          %{
            id: "user-2",
            first_name: "Grace",
            last_name: "Hopper",
            email: "grace@example.com"
          }
        ]
      }

      html =
        rendered_to_string(~H"""
        <.admin_user_autocomplete
          id="grant-user-autocomplete"
          name="ticket_grant[user_id]"
          search_event="search-users"
          select_event="select-user"
          clear_event="clear-user"
          search_value="Gr"
          results={@results}
          target="grant-form"
        />
        """)

      assert html =~ ~s(phx-target="grant-form")
      assert html =~ ~s(phx-keyup="search-users")
      assert html =~ ~s(phx-click="select-user")
      assert html =~ "Grace Hopper"
    end
  end

  describe "trix_editor/1" do
    test "renders hidden TrixHook input, ignore wrapper, and matching trix-editor" do
      assigns = %{
        form:
          Phoenix.Component.to_form(%{"raw_body" => "<p>Hello</p>"}, as: :post)
      }

      html =
        rendered_to_string(~H"""
        <.trix_editor
          id="post[raw_body]"
          field={@form[:raw_body]}
          wrapper_id="richtext"
          editor_class="trix-content custom-editor"
        />
        """)

      assert html =~ ~s(id="post[raw_body]")
      assert html =~ ~s(type="hidden")
      assert html =~ ~s(phx-hook="TrixHook")
      assert html =~ ~s(value="&lt;p&gt;Hello&lt;/p&gt;")
      assert html =~ ~s(id="richtext")
      assert html =~ ~s(phx-update="ignore")
      assert html =~ ~s(<trix-editor)
      assert html =~ ~s(input="post[raw_body]")
      assert html =~ "trix-content custom-editor"
      assert html =~ "Write something delightful and nice..."

      assert html =~
               "prose prose-zinc prose-base prose-a:text-blue-600 max-w-none"

      refute html =~ "trix-image-picker"
      refute html =~ "cursor-not-allowed"
    end

    test "forwards debounce, data attributes, placeholder, labelledby, and wrapper class" do
      assigns = %{
        form: Phoenix.Component.to_form(%{"raw_body" => ""}, as: :post)
      }

      html =
        rendered_to_string(~H"""
        <.trix_editor
          id="update[raw_body]"
          field={@form[:raw_body]}
          wrapper_id="update-richtext"
          wrapper_class="relative"
          placeholder="Write the update message..."
          labelledby="update-message-label"
          editor_class="trix-content"
          class="prose custom-prose"
          phx-debounce="200"
          data-post-id="evt-1"
        />
        """)

      assert html =~ ~s(id="update[raw_body]")
      assert html =~ ~s(phx-debounce="200")
      assert html =~ ~s(data-post-id="evt-1")
      assert html =~ ~s(id="update-richtext")
      assert html =~ ~s(class="relative")
      assert html =~ ~s(aria-labelledby="update-message-label")
      assert html =~ "Write the update message..."
      assert html =~ "custom-prose"
    end

    test "renders readonly overlay and inner_block slot" do
      assigns = %{
        form:
          Phoenix.Component.to_form(%{"raw_body" => "<p>Hello</p>"}, as: :post)
      }

      html =
        rendered_to_string(~H"""
        <.trix_editor
          id="edition_intro_text"
          field={@form[:raw_body]}
          wrapper_id="newsletter-intro-richtext"
          wrapper_class="relative"
          readonly?={true}
          editor_class="trix-content"
        >
          <button type="button" id="open-notice-picker-btn">Insert saved notice</button>
        </.trix_editor>
        """)

      assert html =~ ~s(id="open-notice-picker-btn")
      assert html =~ "Insert saved notice"
      assert html =~ "cursor-not-allowed"
      assert html =~ ~s(aria-hidden="true")
    end
  end

  describe "admin_quoted_answer/1" do
    test "renders label, body, and optional id" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.admin_quoted_answer id="quoted-answer-link" label="Link to Scandinavia">
          Family in Oslo
        </.admin_quoted_answer>
        """)

      assert html =~ "Link to Scandinavia"
      assert html =~ "Family in Oslo"
      assert html =~ ~s(id="quoted-answer-link")
      assert html =~ "italic"
      assert html =~ "border-zinc-200"
    end
  end

  describe "admin_application_header/1" do
    defp sample_application_header_assigns(overrides) do
      user = %{state: :pending_approval}

      application = %{
        completed: ~U[2020-01-15 18:00:00Z],
        reviewed_at: nil,
        review_outcome: nil
      }

      %{
        user: Map.merge(user, Map.get(overrides, :user, %{})),
        application:
          Map.merge(application, Map.get(overrides, :application, %{}))
      }
    end

    test "renders pending title, submitted subtitle, and pending badge" do
      assigns = sample_application_header_assigns(%{})

      html =
        rendered_to_string(~H"""
        <.admin_application_header
          id="review-application-header"
          user={@user}
          application={@application}
        >
          Review Application
        </.admin_application_header>
        """)

      assert html =~ ~s(id="review-application-header")
      assert html =~ "Review Application"
      assert html =~ "Submitted"
      refute html =~ "Submitted N/A"
      refute html =~ "Reviewed"
      assert html =~ "Pending Review"
      refute html =~ "Approved"
    end

    test "renders reviewed subtitle and approved badge" do
      reviewed_at = ~U[2024-06-15 19:00:00Z]

      assigns =
        sample_application_header_assigns(%{
          user: %{state: :active},
          application: %{
            reviewed_at: reviewed_at,
            review_outcome: :approved
          }
        })

      html =
        rendered_to_string(~H"""
        <.admin_application_header
          id="admin-application-header"
          user={@user}
          application={@application}
        >
          Application
        </.admin_application_header>
        """)

      expected_date =
        YscWeb.Admin.DateTimeDisplay.format_utc_date(reviewed_at)

      assert html =~ ~s(id="admin-application-header")
      assert html =~ "Application"
      assert html =~ "Reviewed #{expected_date}"
      refute html =~ "Pending Review"
      assert html =~ "Approved"
      assert html =~ "bg-green-100"
    end

    test "renders rejected badge" do
      assigns =
        sample_application_header_assigns(%{
          user: %{state: :rejected},
          application: %{
            reviewed_at: ~U[2024-06-15 19:00:00Z],
            review_outcome: :rejected
          }
        })

      html =
        rendered_to_string(~H"""
        <.admin_application_header user={@user} application={@application}>
          Application
        </.admin_application_header>
        """)

      assert html =~ "Rejected"
      assert html =~ "bg-red-100"
      refute html =~ "Pending Review"
    end

    test "shows Submitted N/A when completed is missing" do
      assigns =
        sample_application_header_assigns(%{
          application: %{completed: nil}
        })

      html =
        rendered_to_string(~H"""
        <.admin_application_header user={@user} application={@application}>
          Application
        </.admin_application_header>
        """)

      assert html =~ "Submitted N/A"
    end

    test "keeps Submitted copy for pending applications that already have reviewed_at" do
      assigns =
        sample_application_header_assigns(%{
          application: %{
            reviewed_at: ~U[2024-06-15 19:00:00Z],
            review_outcome: :approved
          }
        })

      html =
        rendered_to_string(~H"""
        <.admin_application_header user={@user} application={@application}>
          Application
        </.admin_application_header>
        """)

      assert html =~ "Submitted"
      refute html =~ "Reviewed"
      assert html =~ "Pending Review"
      refute html =~ "Approved"
    end

    test "merges extra class onto the wrapper" do
      assigns = sample_application_header_assigns(%{})

      html =
        rendered_to_string(~H"""
        <.admin_application_header
          user={@user}
          application={@application}
          class="mb-6"
        >
          Review Application
        </.admin_application_header>
        """)

      assert html =~ "mb-6"
      assert html =~ "border-b"
    end
  end

  describe "admin_signup_application/1" do
    defp sample_application_assigns(overrides) do
      user = %{
        first_name: "Ada",
        last_name: "Lovelace",
        email: "ada@example.com",
        family_members: []
      }

      application = %{
        birth_date: ~D[1990-06-15],
        membership_type: :single,
        membership_eligibility: [:citizen_of_scandinavia],
        occupation: "Engineer",
        place_of_birth: "SE",
        citizenship: "NO",
        most_connected_nordic_country: "FI",
        link_to_scandinavia: "Family in Oslo",
        lived_in_scandinavia: "Two years in Stockholm",
        spoken_languages: "Swedish, English",
        hear_about_the_club: "A friend at Midsummer"
      }

      %{
        user: Map.merge(user, Map.get(overrides, :user, %{})),
        application:
          Map.merge(application, Map.get(overrides, :application, %{}))
      }
    end

    test "renders applicant details, answers, and stable country ids" do
      assigns = sample_application_assigns(%{})

      html =
        rendered_to_string(~H"""
        <.admin_signup_application user={@user} application={@application} />
        """)

      assert html =~ ~s(id="admin-signup-application-details")
      assert html =~ ~s(id="admin-signup-application-answers")
      assert html =~ "Applicant Details"
      assert html =~ "Ada"
      assert html =~ "Lovelace"
      assert html =~ "ada@example.com"
      assert html =~ "Jun 15, 1990"
      refute html =~ "Family members"
      assert html =~ "Answers"
      assert html =~ "Single"
      assert html =~ "I am a citizen of a Scandinavian country"
      assert html =~ "Engineer"
      assert html =~ ~s(id="application-place-of-birth")
      assert html =~ "Sweden"
      assert html =~ "fi-se"
      assert html =~ ~s(id="application-citizenship")
      assert html =~ "Norway"
      assert html =~ ~s(id="application-most-connected-nordic-country")
      assert html =~ "Finland"
      assert html =~ "Family in Oslo"
      assert html =~ "Two years in Stockholm"
      assert html =~ "Swedish, English"
      assert html =~ ~s(id="review-application-hear-about-the-club")
      assert html =~ "A friend at Midsummer"
    end

    test "lists family members and uses the family membership badge" do
      assigns =
        sample_application_assigns(%{
          user: %{
            family_members: [
              %{
                first_name: "Kid",
                last_name: "Lovelace",
                type: :child,
                birth_date: ~D[2015-03-01]
              }
            ]
          },
          application: %{membership_type: :family}
        })

      html =
        rendered_to_string(~H"""
        <.admin_signup_application user={@user} application={@application} />
        """)

      assert html =~ "Family members"
      assert html =~ "Child"
      assert html =~ "Kid"
      assert html =~ "Lovelace"
      assert html =~ "Mar 01, 2015"
      assert html =~ "bg-green-100"
    end

    test "omits family members when the association is not loaded" do
      assigns =
        sample_application_assigns(%{
          user: %{family_members: :not_loaded}
        })

      html =
        rendered_to_string(~H"""
        <.admin_signup_application user={@user} application={@application} />
        """)

      refute html =~ "Family members"
    end
  end
end
