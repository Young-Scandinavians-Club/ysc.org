defmodule Ysc.SentryScrubberTest do
  use ExUnit.Case, async: true

  alias Ysc.SentryScrubber

  describe "scrub_url/1" do
    test "redacts default and auth-related query parameters" do
      conn =
        Plug.Test.conn(
          :get,
          "/users/log-in/auto?token=secret-login-token&setup_token=setup-abc&password=hunter2&code=oauth-code"
        )

      url = SentryScrubber.scrub_url(conn)
      query = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

      refute url =~ "secret-login-token"
      refute url =~ "setup-abc"
      refute url =~ "hunter2"
      refute url =~ "oauth-code"
      assert query["token"] == Sentry.Scrubber.scrubbed_value()
      assert query["setup_token"] == Sentry.Scrubber.scrubbed_value()
      assert query["password"] == Sentry.Scrubber.scrubbed_value()
      assert query["code"] == Sentry.Scrubber.scrubbed_value()
    end

    test "leaves non-sensitive query parameters unchanged" do
      conn = Plug.Test.conn(:get, "/events?filter=upcoming&page=2")

      assert SentryScrubber.scrub_url(conn) ==
               "http://www.example.com/events?filter=upcoming&page=2"
    end

    test "redacts the FlowRoute webhook token from the URL path" do
      conn =
        Plug.Test.conn(
          :post,
          "/webhooks/flowroute/super-secret-webhook-token/sms_dlr"
        )

      url = SentryScrubber.scrub_url(conn)

      refute url =~ "super-secret-webhook-token"
      assert url =~ "/webhooks/flowroute/[REDACTED]/sms_dlr"
    end

    test "redacts the Printful webhook token from the URL path (Finding 91)" do
      conn =
        Plug.Test.conn(
          :post,
          "/webhooks/printful/super-secret-printful-token"
        )

      url = SentryScrubber.scrub_url(conn)

      refute url =~ "super-secret-printful-token"
      assert url =~ "/webhooks/printful/[REDACTED]"
      refute url =~ "/webhooks/printful/[REDACTED]/"
    end

    test "redacts the sauna tile design token from the URL path" do
      conn =
        Plug.Test.conn(
          :get,
          "/sauna-tiles/super-secret-tile-token"
        )

      url = SentryScrubber.scrub_url(conn)

      refute url =~ "super-secret-tile-token"
      assert url =~ "/sauna-tiles/[REDACTED]"
    end

    test "redacts emailed bearer path tokens (Finding 107)" do
      for {path, token, redacted} <- [
            {"/t/ticket-access-token/qr.png", "ticket-access-token",
             "/t/[REDACTED]/qr.png"},
            {"/family-invite/family-invite-token/accept", "family-invite-token",
             "/family-invite/[REDACTED]/accept"},
            {"/waivers/sign/waiver-sign-token", "waiver-sign-token",
             "/waivers/sign/[REDACTED]"},
            {"/newsletter/confirm/newsletter-confirm-token",
             "newsletter-confirm-token", "/newsletter/confirm/[REDACTED]"},
            {"/newsletter/unsubscribe/newsletter-unsub-token",
             "newsletter-unsub-token", "/newsletter/unsubscribe/[REDACTED]"},
            {"/event-notifications/unsubscribe/event-unsub-token",
             "event-unsub-token",
             "/event-notifications/unsubscribe/[REDACTED]"},
            {"/events/photos/photo-upload-token", "photo-upload-token",
             "/events/photos/[REDACTED]"},
            {"/users/reset-password/password-reset-token",
             "password-reset-token", "/users/reset-password/[REDACTED]"},
            {"/users/settings/confirm-email/email-confirm-token",
             "email-confirm-token", "/users/settings/confirm-email/[REDACTED]"}
          ] do
        url = SentryScrubber.scrub_url(Plug.Test.conn(:get, path))
        refute url =~ token
        assert url =~ redacted
      end
    end

    test "does not redact non-token paths that share a prefix" do
      conn = Plug.Test.conn(:get, "/users/reset-password")
      assert SentryScrubber.scrub_url(conn) =~ "/users/reset-password"
      refute SentryScrubber.scrub_url(conn) =~ "[REDACTED]"
    end
  end

  describe "scrub_params/1" do
    test "redacts sensitive form fields" do
      conn =
        Plug.Test.conn(:post, "/users/log-in", %{
          "email" => "user@example.com",
          "password" => "hunter2",
          "token" => "one-time-token"
        })

      params = SentryScrubber.scrub_params(conn)

      assert params["email"] == "user@example.com"
      assert params["password"] == Sentry.Scrubber.scrubbed_value()
      assert params["token"] == Sentry.Scrubber.scrubbed_value()
    end
  end
end
