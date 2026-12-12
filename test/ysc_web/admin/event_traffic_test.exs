defmodule YscWeb.Admin.EventTrafficTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias YscWeb.Admin.EventTraffic

  @day ~D[2026-12-10]

  defp traffic do
    %{
      days: [
        %{date: @day, member: 3, visitor: 6},
        %{date: Date.add(@day, 1), member: 0, visitor: 0},
        %{date: Date.add(@day, 2), member: 2, visitor: 0}
      ],
      member: 5,
      visitor: 6
    }
  end

  defp reach do
    %{
      viewed: %{member: 4, visitor: 6},
      tickets_opened: %{member: 2, visitor: 1}
    }
  end

  defp panel_html(attrs \\ []) do
    assigns =
      Keyword.merge(
        [traffic: traffic(), reach: reach(), buyers: 2, markers: %{}],
        attrs
      )

    render_component(&EventTraffic.panel/1, assigns)
  end

  test "draws a bar for each day, with the totals by audience" do
    doc = LazyHTML.from_fragment(panel_html())

    assert LazyHTML.text(LazyHTML.query(doc, "#event-views-members")) =~ "5"
    assert LazyHTML.text(LazyHTML.query(doc, "#event-views-visitors")) =~ "6"

    assert doc
           |> LazyHTML.query("#event-views-chart [data-tooltip]")
           |> Enum.count() ==
             3

    tooltips =
      doc
      |> LazyHTML.query("#event-views-chart [data-tooltip]")
      |> LazyHTML.attribute("data-tooltip")

    assert Enum.at(tooltips, 0) =~ "9 views"
    assert Enum.at(tooltips, 0) =~ "Members: 3"
    assert Enum.at(tooltips, 1) =~ "0 views"
  end

  test "marks days an update email went out" do
    markers = %{@day => [%{title: "Doors open at 6"}, %{title: nil}]}
    html = panel_html(markers: markers)

    assert html =~ "Update sent: Doors open at 6, Event update"
    assert html =~ "marks a day an event update email was sent"
  end

  test "shows the path from viewing to buying" do
    doc = LazyHTML.from_fragment(panel_html())
    funnel = LazyHTML.text(LazyHTML.query(doc, "#event-ticket-funnel"))

    assert funnel =~ "Viewed the event"
    assert funnel =~ "Opened the ticket modal"
    assert funnel =~ "Bought tickets (orders)"
    # 3 of 10 people opened the modal.
    assert funnel =~ "30%"
    assert funnel =~ "20%"
  end

  test "shows more than 100% when orders outnumber tracked viewers" do
    reach = %{
      viewed: %{member: 0, visitor: 1},
      tickets_opened: %{member: 0, visitor: 1}
    }

    doc = LazyHTML.from_fragment(panel_html(reach: reach, buyers: 2))
    funnel = LazyHTML.text(LazyHTML.query(doc, "#event-ticket-funnel"))

    assert funnel =~ "200%"

    refute LazyHTML.to_html(LazyHTML.query(doc, "#event-ticket-funnel")) =~
             "width: 200%"
  end

  test "lists where viewers came from" do
    sources = [
      %{name: "Instagram", viewers: 7, tickets_opened: 2},
      %{name: "Partiful", viewers: 3, tickets_opened: 1}
    ]

    doc = LazyHTML.from_fragment(panel_html(sources: sources))
    text = LazyHTML.text(LazyHTML.query(doc, "#event-sources"))

    assert text =~ "Instagram"
    assert text =~ "Partiful"
    refute text =~ "No arrivals recorded yet."
  end

  test "says so when there are no sources" do
    assert panel_html(sources: []) =~ "No arrivals recorded yet."
  end

  test "says so when there are no views" do
    html =
      panel_html(
        traffic: %{days: [], member: 0, visitor: 0},
        reach: %{
          viewed: %{member: 0, visitor: 0},
          tickets_opened: %{member: 0, visitor: 0}
        },
        buyers: 0
      )

    assert html =~ "No views counted yet."
    refute html =~ "event-views-chart"
  end
end
