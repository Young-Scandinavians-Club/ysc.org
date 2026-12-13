defmodule YscWeb.EndpointRequestLogTest do
  use ExUnit.Case, async: true

  import Plug.Test

  describe "request_log_level/1" do
    test "suppresses request lines for webhooks that carry a secret in the path" do
      for path <- [
            "/webhooks/flowroute/secret/sms",
            "/webhooks/flowroute/secret/mms_dlr",
            "/webhooks/printful/secret",
            # percent-encoded provider segment still routes to the webhook
            "/webhooks/%66lowroute/secret/sms",
            "/webhooks/%70rintful/secret"
          ] do
        refute YscWeb.Endpoint.request_log_level(conn(:post, path))
      end
    end

    test "suppresses request lines for sauna tile design tokens" do
      for path <- [
            "/sauna-tiles/super-secret-tile-token",
            # percent-encoded first segment still carries the token
            "/%73auna-tiles/super-secret-tile-token"
          ] do
        refute YscWeb.Endpoint.request_log_level(conn(:get, path))
      end
    end

    test "suppresses request lines for emailed bearer path tokens (Finding 107)" do
      for path <- [
            "/t/ticket-access-token",
            "/t/ticket-access-token/qr.png",
            "/t/ticket-access-token/confirmation",
            "/family-invite/family-invite-token/accept",
            "/waivers/sign/waiver-sign-token",
            "/newsletter/confirm/newsletter-confirm-token",
            "/newsletter/unsubscribe/newsletter-unsub-token",
            "/event-notifications/unsubscribe/event-unsub-token",
            "/events/photos/photo-upload-token",
            "/users/reset-password/password-reset-token",
            "/users/settings/confirm-email/email-confirm-token"
          ] do
        refute YscWeb.Endpoint.request_log_level(conn(:get, path))
      end
    end

    test "logs everything else" do
      for path <- [
            "/",
            "/webhooks/ses",
            "/users/log-in",
            "/users/reset-password",
            "/events",
            "/tickets/some-order-id"
          ] do
        assert YscWeb.Endpoint.request_log_level(conn(:get, path)) == :info
      end
    end
  end
end
