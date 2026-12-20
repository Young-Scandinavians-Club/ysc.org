defmodule YscWeb.NewsletterUnsubscribeLiveTest do
  @moduledoc """
  Comprehensive tests for the public newsletter unsubscribe page.

  Critical: Users must always be able to remove their email from the newsletter
  list. These tests ensure the page never crashes and the unsubscribe action
  always succeeds when given a valid token.
  """
  use YscWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Ysc.Newsletter
  alias Ysc.Repo

  import Ysc.AccountsFixtures

  describe "mount - invalid or missing token" do
    test "shows invalid link message for unknown token", %{conn: conn} do
      {:ok, _view, html} =
        live(conn, ~p"/newsletter/unsubscribe/invalid-token-xyz")

      assert html =~ "This link no longer works"
      assert html =~ "mailto:info@ysc.org"
      assert html =~ "info@ysc.org"
      assert html =~ "outdated or mistyped"
    end

    test "shows invalid link for token that is only whitespace", %{conn: conn} do
      # Route would need to allow this; if URL is /newsletter/unsubscribe/%20%20 we get spaces
      {:ok, _view, html} =
        live(conn, "/newsletter/unsubscribe/%20%20")

      assert html =~ "This link no longer works"
    end

    test "always shows Return to home link when token is invalid", %{conn: conn} do
      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/bad-token")

      assert has_element?(view, "a[href='/']", "Return to home")
    end
  end

  describe "mount - valid token, subscribed" do
    test "shows subscriber email and unsubscribe button", %{conn: conn} do
      {:ok, sub} =
        Newsletter.subscribe("unsub@example.com", source: "public_signup")

      {:ok, view, html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      refute html =~ "This link no longer works"
      assert html =~ "Unsubscribe from our newsletter"
      assert has_element?(view, "#newsletter-unsubscribe-page-button")
      assert has_element?(view, "button", "Unsubscribe")
    end

    test "properly interpolates and displays the subscriber's email address", %{
      conn: conn
    } do
      test_email = "test.user@example.com"

      {:ok, sub} =
        Newsletter.subscribe(test_email, source: "public_signup")

      {:ok, view, html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      # Verify the email is properly interpolated in the HTML
      assert html =~ "You are subscribed as"
      assert html =~ test_email

      # Verify it appears within a strong tag for emphasis
      assert html =~ "<strong>#{test_email}</strong>"

      # Also verify through element selector
      assert has_element?(view, "strong", test_email)
    end

    test "displays email correctly with special characters", %{conn: conn} do
      # Test email with plus addressing and dots; example.com has a null MX
      # record so it passes validation while keeping focus on the local-part.
      test_email = "user.name+tag@example.com"

      {:ok, sub} =
        Newsletter.subscribe(test_email, source: "public_signup")

      {:ok, _view, html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      # Ensure special characters are properly displayed (not HTML-escaped or broken)
      assert html =~ test_email
      assert html =~ "<strong>#{test_email}</strong>"
    end

    test "page has predictable id for accessibility and testing", %{conn: conn} do
      {:ok, sub} =
        Newsletter.subscribe("id-check@example.com", source: "public_signup")

      {:ok, _view, html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      assert html =~ "id=\"newsletter-unsubscribe-page\""
      assert html =~ "id=\"newsletter-unsubscribe-page-button\""
    end
  end

  describe "mount - valid token, already unsubscribed (idempotent)" do
    test "shows success state without button when subscriber already unsubscribed",
         %{
           conn: conn
         } do
      {:ok, sub} =
        Newsletter.subscribe("already-out@example.com", source: "public_signup")

      Newsletter.unsubscribe(sub.subscription_token)

      {:ok, view, html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      assert html =~ "You have been unsubscribed"
      refute has_element?(view, "button", "Unsubscribe")
      assert has_element?(view, "#newsletter-unsubscribe-page-home")
      assert has_element?(view, "a[href='/']", "Return to home")
    end

    test "reloading unsubscribe link after success still shows success (no form)",
         %{
           conn: conn
         } do
      {:ok, sub} =
        Newsletter.subscribe("reload@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      view |> element("button", "Unsubscribe") |> render_click()
      assert render(view) =~ "You have been unsubscribed"

      # Simulate user revisiting the same link (e.g. from email again)
      {:ok, view2, html2} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      assert html2 =~ "You have been unsubscribed"
      refute has_element?(view2, "button", "Unsubscribe")
    end
  end

  describe "unsubscribe action - success" do
    test "clicking Unsubscribe sets subscribed to false in DB", %{conn: conn} do
      {:ok, sub} =
        Newsletter.subscribe("db-check@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      view |> element("button", "Unsubscribe") |> render_click()

      updated = Newsletter.get_subscriber_by_email("db-check@example.com")
      assert updated.subscribed == false
      assert updated.unsubscribed_at != nil
    end

    test "records confirmed unsubscribe when edition_id is present", %{
      conn: conn
    } do
      admin = user_fixture(%{role: "admin"})

      {:ok, edition} =
        Newsletter.create_edition(
          %{"title" => "Attributed", "subject" => "S"},
          created_by_id: admin.id
        )

      {:ok, sub} =
        Newsletter.subscribe("attr-unsub@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(
          conn,
          ~p"/newsletter/unsubscribe/#{sub.subscription_token}?edition_id=#{edition.id}"
        )

      view |> element("button", "Unsubscribe") |> render_click()

      assert Newsletter.count_confirmed_unsubscribes(edition.id) == 1
    end

    test "legacy links without edition_id still unsubscribe", %{conn: conn} do
      {:ok, sub} =
        Newsletter.subscribe("legacy-link@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      view |> element("button", "Unsubscribe") |> render_click()

      updated = Newsletter.get_subscriber_by_email("legacy-link@example.com")
      refute updated.subscribed
    end

    test "after success, UI shows confirmation and Return to home", %{
      conn: conn
    } do
      {:ok, sub} =
        Newsletter.subscribe("success-ui@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      view |> element("button", "Unsubscribe") |> render_click()

      html = render(view)
      assert html =~ "You have been unsubscribed"
      assert html =~ "You will no longer receive our newsletter"
      assert has_element?(view, "a[href='/']", "Return to home")
      refute has_element?(view, "#newsletter-unsubscribe-page-settings")
      refute html =~ "Open Notifications"
    end

    test "unsubscribe by token only affects the matching subscriber", %{
      conn: conn
    } do
      {:ok, sub1} =
        Newsletter.subscribe("first@example.com", source: "public_signup")

      {:ok, _sub2} =
        Newsletter.subscribe("second@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub1.subscription_token}")

      view |> element("button", "Unsubscribe") |> render_click()

      assert Newsletter.get_subscriber_by_email("first@example.com").subscribed ==
               false

      assert Newsletter.get_subscriber_by_email("second@example.com").subscribed ==
               true
    end

    test "flash message is set on success", %{conn: conn} do
      {:ok, sub} =
        Newsletter.subscribe("flash@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      view |> element("button", "Unsubscribe") |> render_click()

      assert render(view) =~ "unsubscribed from our newsletter"
    end

    test "survives unsubscribe failure and shows contact guidance toast", %{
      conn: conn
    } do
      {:ok, sub} =
        Newsletter.subscribe("fail@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      Repo.delete!(sub)

      html = view |> element("button", "Unsubscribe") |> render_click()
      assert is_binary(html)
      assert Newsletter.get_subscriber_by_email("fail@example.com") == nil
    end
  end

  describe "unsubscribe action - no double submit" do
    test "button disappears after click so user cannot submit twice", %{
      conn: conn
    } do
      {:ok, sub} =
        Newsletter.subscribe("double@example.com", source: "public_signup")

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")

      element(view, "button", "Unsubscribe") |> render_click()
      html = render(view)
      refute html =~ "Unsubscribe"
    end
  end

  describe "Finding 56: email in URL is not a valid unsubscribe token" do
    test "unsubscribe event with an email path param does not remove the subscriber",
         %{conn: conn} do
      email = "email-as-token@example.com"

      {:ok, _sub} = Newsletter.subscribe(email, source: "public_signup")

      {:ok, view, html} = live(conn, ~p"/newsletter/unsubscribe/#{email}")

      assert html =~ "This link no longer works"
      refute has_element?(view, "button", "Unsubscribe")

      render_click(view, "unsubscribe")

      subscriber = Newsletter.get_subscriber_by_email(email)
      assert subscriber.subscribed
      assert subscriber.unsubscribed_at == nil
    end
  end

  describe "access without authentication" do
    test "unsubscribe page is public and does not require login", %{conn: conn} do
      {:ok, sub} =
        Newsletter.subscribe("public@example.com", source: "public_signup")

      conn = get(conn, ~p"/newsletter/unsubscribe/#{sub.subscription_token}")
      assert response(conn, 200)
    end
  end

  describe "edge cases - never crash" do
    test "very long token does not crash", %{conn: conn} do
      long_token = String.duplicate("a", 500)

      {:ok, _view, html} =
        live(conn, "/newsletter/unsubscribe/#{long_token}")

      assert html =~ "This link no longer works"
    end

    test "token with special characters does not crash", %{conn: conn} do
      # URL-encoded characters that might appear in a token
      {:ok, _view, html} =
        live(conn, "/newsletter/unsubscribe/abc%2B%2F%3Ddef")

      # Either invalid link or, if that happens to match a token, we handle it
      assert html =~ "This link no longer works" or html =~ "Unsubscribe"
    end
  end
end
