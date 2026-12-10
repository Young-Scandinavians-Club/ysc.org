defmodule YscWeb.Components.PageMastheadTest do
  use ExUnit.Case, async: true

  use Phoenix.Component

  import Phoenix.LiveViewTest
  import YscWeb.CoreComponents

  describe "page_container/1" do
    test "renders the shared public-page column classes" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.page_container>
          <p>Choir body</p>
        </.page_container>
        """)

      assert html =~ "py-6 md:py-12 max-w-(--breakpoint-xl) mx-auto px-4"
      assert html =~ "Choir body"
      refute html =~ ~s(id=")
    end

    test "renders an id and merges extra classes" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.page_container id="choir-page" class="pb-12">
          <p>Choir body</p>
        </.page_container>
        """)

      assert html =~ ~s(id="choir-page")
      assert html =~ "pb-12"
      assert html =~ "Choir body"
    end
  end

  describe "calendar_embed/1" do
    test "renders a bordered iframe with the given id, src, and title" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.calendar_embed
          id="choir-google-calendar"
          src="https://calendar.google.com/calendar/embed?src=choir"
          title="YSC Choir Calendar"
        />
        """)

      assert html =~ "w-full overflow-hidden rounded-xl border border-zinc-200"
      assert html =~ ~s(id="choir-google-calendar")

      assert html =~
               ~s(src="https://calendar.google.com/calendar/embed?src=choir")

      assert html =~ ~s(title="YSC Choir Calendar")
      assert html =~ ~s(height="600")
      assert html =~ ~s(frameborder="0")
      assert html =~ ~s(scrolling="no")
    end

    test "merges extra classes onto the frame" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.calendar_embed
          id="board-meeting-calendar"
          src="https://calendar.google.com/calendar/embed?src=board"
          title="YSC Board Meeting Schedule"
          class="mt-4"
        />
        """)

      assert html =~ "mt-4"
      assert html =~ ~s(id="board-meeting-calendar")
    end
  end

  describe "page_masthead/1" do
    test "renders default size with eyebrow and h1 title" do
      assigns = %{}

      heex = ~H"""
      <.page_masthead id="events-masthead" eyebrow="Events" title="What's Next" />
      """

      html = rendered_to_string(heex)

      assert html =~ ~s|id="events-masthead"|
      refute html =~ "border-"
      refute html =~ "py-"
      assert html =~ "mb-10 md:mb-16"
      refute html =~ "text-center"
      assert html =~ "Events"
      assert html =~ "What&#39;s Next"
      assert html =~ "text-3xl sm:text-4xl md:text-7xl"
      assert html =~ "<h1"
      refute html =~ "<h2"
    end

    test "renders compact size with subtitle" do
      assigns = %{}

      heex = ~H"""
      <.page_masthead
        size={:compact}
        eyebrow="Legal"
        title="Privacy Policy"
        subtitle="Last updated: July 15, 2026"
      />
      """

      html = rendered_to_string(heex)

      refute html =~ "border-zinc-200"
      refute html =~ "py-"
      assert html =~ "mb-8 md:mb-10"
      refute html =~ "text-center"
      assert html =~ "text-3xl md:text-4xl"
      assert html =~ "type-display"
      assert html =~ "Last updated: July 15, 2026"
      refute html =~ "md:text-7xl"
    end

    test "renders h2 heading and merges title_class" do
      assigns = %{}

      heex = ~H"""
      <.page_masthead
        eyebrow="Since 1993"
        title="Experience Tahoe"
        heading_tag={:h2}
        title_class="tracking-tighter"
      />
      """

      html = rendered_to_string(heex)

      assert html =~ "<h2"
      assert html =~ "Experience Tahoe"
      assert html =~ "tracking-tighter"
      refute html =~ "<h1"
    end

    test "renders inner block content below the title" do
      assigns = %{}

      heex = ~H"""
      <.page_masthead eyebrow="History" title="75+ Years">
        <p class="history-serif">Established 1950</p>
      </.page_masthead>
      """

      html = rendered_to_string(heex)

      assert html =~ "Established 1950"
      assert html =~ "history-serif"
    end
  end

  describe "feature_card/1" do
    test "renders muted feature card with body slot" do
      assigns = %{}

      heex = ~H"""
      <.feature_card title="Private Dock Access">
        <p>Swim, boat, and unwind.</p>
      </.feature_card>
      """

      html = rendered_to_string(heex)

      assert html =~ "bg-zinc-50"
      assert html =~ "border-zinc-100"
      assert html =~ "Private Dock Access"
      assert html =~ "text-zinc-500"
      assert html =~ "Swim, boat, and unwind."
    end

    test "renders accent feature card styling" do
      assigns = %{}

      heex = ~H"""
      <.feature_card title="Ready to Book?" title_tone={:accent} class="text-center">
        <p>Sign in to view availability.</p>
      </.feature_card>
      """

      html = rendered_to_string(heex)

      assert html =~ "bg-blue-50/40"
      assert html =~ "border-blue-200"
      assert html =~ "text-blue-600"
      assert html =~ "text-center"
      assert html =~ "Sign in to view availability."
    end

    test "renders surface feature card styling with optional id" do
      assigns = %{}

      heex = ~H"""
      <.feature_card
        id="events-stay-connected"
        title="Stay Connected"
        title_tone={:surface}
      >
        <p>Read club news.</p>
      </.feature_card>
      """

      html = rendered_to_string(heex)

      assert html =~ ~s(id="events-stay-connected")
      assert html =~ "bg-white"
      assert html =~ "border-zinc-100"
      assert html =~ "Stay Connected"
      assert html =~ "Read club news."
      refute html =~ "bg-zinc-50"
      refute html =~ "bg-blue-50/40"
    end
  end

  describe "page_header/1" do
    test "renders eyebrow, h1, subtitle and actions" do
      assigns = %{}

      heex = ~H"""
      <.page_header
        id="hdr"
        eyebrow="Expenses"
        title="My Expense Reports"
        subtitle="2 drafts"
      >
        <:actions><a href="/new">New report</a></:actions>
      </.page_header>
      """

      html = rendered_to_string(heex)

      assert html =~ ~s|id="hdr"|
      assert html =~ "Expenses"
      assert html =~ "<h1"
      assert html =~ "My Expense Reports"
      assert html =~ "2 drafts"
      assert html =~ "New report"
    end

    test "omits optional parts" do
      assigns = %{}

      heex = ~H"""
      <.page_header title="Your Tickets" />
      """

      html = rendered_to_string(heex)

      assert html =~ "Your Tickets"
      refute html =~ "type-eyebrow"
    end
  end
end
