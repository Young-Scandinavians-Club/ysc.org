defmodule YscWeb.Admin.SiteTrafficTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias YscWeb.Admin.SiteTraffic

  defp summary(attrs \\ %{}) do
    Map.merge(
      %{
        visitors: 20,
        home_visitors: 10,
        home_views: 14,
        scroll: [{25, 9}, {50, 6}, {75, 3}, {100, 1}],
        sections: [{"hero", 10}, {"pricing", 4}],
        apply_placements: [{"home_pricing", 3}, {"header", 1}],
        funnel: [
          visited: 20,
          apply_click: 4,
          form_opened: 3,
          about_you: 2,
          questions: 1,
          submitted: 1
        ],
        applications: 1,
        sources: [
          %{
            name: "Instagram",
            visitors: 8,
            tickets: 3,
            started: 2,
            applications: 1
          },
          %{
            name: "Partiful",
            visitors: 5,
            tickets: 0,
            started: 0,
            applications: 0
          }
        ]
      },
      attrs
    )
  end

  defp x_of(point), do: point |> String.split(",") |> hd() |> String.to_float()

  describe "panel/1" do
    test "shows the figures, the path to applying and each source" do
      html = render_component(&SiteTraffic.panel/1, summary: summary())

      doc = LazyHTML.from_fragment(html)

      assert LazyHTML.text(LazyHTML.query(doc, "#website-visitors")) =~ "20"
      assert LazyHTML.text(LazyHTML.query(doc, "#website-applications")) =~ "1"

      assert LazyHTML.text(LazyHTML.query(doc, "#website-apply-buttons")) =~
               "Home, pricing section"

      assert LazyHTML.text(LazyHTML.query(doc, "#website-conversion")) =~ "5%"

      steps = LazyHTML.query(doc, "#website-funnel-steps li")
      assert length(Enum.to_list(steps)) == 6

      assert LazyHTML.text(LazyHTML.query(doc, "#website-funnel-apply_click")) =~
               "20%"

      # One slice of the silhouette per step that anyone reached.
      slices = LazyHTML.query(doc, "#website-funnel-shape polygon")
      assert length(Enum.to_list(slices)) == 6

      funnel = LazyHTML.text(LazyHTML.query(doc, "#website-funnel"))
      assert funnel =~ "Clicked an Apply button"
      assert funnel =~ "Home, pricing section"
      assert funnel =~ "Header"

      sources = LazyHTML.text(LazyHTML.query(doc, "#website-sources"))
      assert sources =~ "Instagram"
      assert sources =~ "Partiful"

      list = LazyHTML.query(doc, "#website-sources-list li")
      assert length(Enum.to_list(list)) == 2
      assert LazyHTML.text(list) =~ "Instagram"
      assert LazyHTML.text(list) =~ ~r/3\s+opened tickets/
      assert LazyHTML.text(list) =~ "Just browsing"

      home = LazyHTML.text(LazyHTML.query(doc, "#website-home"))
      assert home =~ "Hero"
      assert home =~ "Membership pricing"
      assert home =~ "Scrolled 25%"
    end

    test "says so when no one has visited" do
      html =
        render_component(&SiteTraffic.panel/1,
          summary: summary(%{visitors: 0})
        )

      assert html =~ "No visits counted yet."
      refute html =~ "website-funnel"
    end

    test "draws no slice for a step nobody reached" do
      html =
        render_component(&SiteTraffic.panel/1,
          summary:
            summary(%{
              funnel: [
                visited: 20,
                apply_click: 4,
                form_opened: 0,
                about_you: 0,
                questions: 0,
                submitted: 0
              ]
            })
        )

      doc = LazyHTML.from_fragment(html)
      slices = LazyHTML.query(doc, "#website-funnel-shape polygon")
      assert length(Enum.to_list(slices)) == 2
    end

    test "shows a step that outgrew the one before it as it is" do
      html =
        render_component(&SiteTraffic.panel/1,
          summary:
            summary(%{
              funnel: [
                visited: 20,
                apply_click: 4,
                form_opened: 8,
                about_you: 2,
                questions: 1,
                submitted: 1
              ]
            })
        )

      doc = LazyHTML.from_fragment(html)

      assert LazyHTML.text(LazyHTML.query(doc, "#website-funnel-form_opened")) =~
               "200% of previous step"

      # Every slice ends where the next begins, whether the funnel narrows
      # (20 visitors -> 4 clicks) or widens (4 clicks -> 8 opens).
      slices =
        doc
        |> LazyHTML.query("#website-funnel-shape polygon")
        |> Enum.map(fn polygon ->
          [top_left, top_right, bottom_right, bottom_left] =
            polygon
            |> LazyHTML.attribute("points")
            |> List.first()
            |> String.split()
            |> Enum.map(&x_of/1)

          %{top: {top_left, top_right}, bottom: {bottom_left, bottom_right}}
        end)

      for [above, below] <- Enum.chunk_every(slices, 2, 1, :discard) do
        assert above.bottom == below.top
      end

      [_first, second, third | _] = slices

      assert elem(third.top, 1) - elem(third.top, 0) >
               elem(second.top, 1) - elem(second.top, 0)
    end

    test "shows a decimal for small shares and never rounds them to zero" do
      html =
        render_component(&SiteTraffic.panel/1,
          summary:
            summary(%{
              visitors: 10_000,
              applications: 1,
              funnel: [visited: 10_000, apply_click: 3, submitted: 1]
            })
        )

      doc = LazyHTML.from_fragment(html)

      assert LazyHTML.text(LazyHTML.query(doc, "#website-funnel-apply_click")) =~
               ~r/0\.1%/

      assert LazyHTML.text(LazyHTML.query(doc, "#website-funnel-submitted")) =~
               ~r/0\.1%/

      assert LazyHTML.text(LazyHTML.query(doc, "#website-conversion")) =~
               "0.1%"
    end

    test "shows empty home page bars when no one saw the home page" do
      html =
        render_component(&SiteTraffic.panel/1,
          summary:
            summary(%{
              home_visitors: 0,
              scroll: [{25, 0}, {50, 0}, {75, 0}, {100, 0}],
              sections: [{"hero", 0}]
            })
        )

      doc = LazyHTML.from_fragment(html)
      assert LazyHTML.text(LazyHTML.query(doc, "#website-scroll")) =~ "0%"
      assert LazyHTML.text(LazyHTML.query(doc, "#website-home")) =~ "Hero"
    end

    test "draws no funnel when the summary has no steps" do
      html =
        render_component(&SiteTraffic.panel/1, summary: summary(%{funnel: []}))

      doc = LazyHTML.from_fragment(html)
      assert Enum.empty?(LazyHTML.query(doc, "#website-funnel-steps li"))
      assert Enum.empty?(LazyHTML.query(doc, "#website-funnel-shape polygon"))
    end

    test "leaves out the Apply button list when none was used" do
      html =
        render_component(&SiteTraffic.panel/1,
          summary: summary(%{apply_placements: []})
        )

      doc = LazyHTML.from_fragment(html)
      assert Enum.empty?(LazyHTML.query(doc, "#website-apply-buttons"))
    end
  end

  describe "view_count/1" do
    test "totals views and splits them by audience" do
      html =
        render_component(&SiteTraffic.view_count/1,
          counts: %{member: 2, visitor: 5}
        )

      assert html =~ "7"
      assert html =~ "2 members · 5 visitors"
    end

    test "shows a plain zero without counts" do
      html = render_component(&SiteTraffic.view_count/1, counts: nil)

      assert html =~ "0"
      refute html =~ "members"
    end
  end

  describe "edition_visits/1" do
    test "describes the visits an edition brought" do
      html =
        render_component(&SiteTraffic.edition_visits/1,
          visits: %{visits: 9, events: 4, posts: 5}
        )

      assert html =~
               "Last 90 days: 9 visits to the site · 4 events · 5 articles"
    end

    test "shows nothing without visits" do
      assert render_component(&SiteTraffic.edition_visits/1, visits: nil) =~
               ~r/^\s*$/
    end
  end
end
