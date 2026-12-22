defmodule YscWeb.Endpoint do
  use Sentry.PlugCapture
  use Phoenix.Endpoint, otp_app: :ysc

  # The session will be stored in the cookie and signed.
  # The encryption_salt causes the session to also be encrypted, so its
  # contents cannot be read by the client (not just tamper-proof but opaque).
  # Base session options - secure flag is conditionally added based on environment
  @base_session_options [
    store: :cookie,
    key: "_ysc_key",
    signing_salt: "54CY4e5T",
    encryption_salt: "X9K2eeWufruBYeO0xGLavgTeJq0ebDGp",
    same_site: "Lax"
  ]

  # Session options - in production, secure flag is needed
  # In development, we omit it to allow HTTP connections
  # Uses code_reloading? macro which is available at compile time
  @session_options (if code_reloading? do
                      @base_session_options
                    else
                      Keyword.put(@base_session_options, :secure, true)
                    end)

  # :user_agent lets the pre-arrival waiver page record the signer's browser.
  @live_connect_info [:peer_data, :user_agent, session: @session_options]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: @live_connect_info]

  # Serve webmanifest without digest hash (browsers expect exact filename)
  # This must come first to take precedence over the digested static files
  plug Plug.Static,
    at: "/",
    from: {:ysc, "priv/static"},
    gzip: false,
    only: ~w(site.webmanifest)

  # Serve .well-known directory (for security.txt and other standards)
  plug Plug.Static,
    at: "/.well-known",
    from: {:ysc, "priv/static/.well-known"},
    gzip: false

  # Serve at "/" the static files from "priv/static" directory.
  #
  # In production, assets are fingerprinted by phx.digest so we can cache
  # them aggressively. In development we must NOT cache them or browsers will
  # ignore updates made by the esbuild/tailwind watchers even after LiveReload
  # triggers a page refresh.
  if code_reloading? do
    plug Plug.Static,
      at: "/",
      from: :ysc,
      gzip: false,
      only: YscWeb.static_paths(),
      # Without an explicit Cache-Control, only an ETag is sent, and browsers
      # apply heuristic freshness (RFC 7234) and can skip revalidation on a
      # plain reload — serving a stale asset until a hard reload forces one.
      # no-cache forces a conditional request on every load, so a normal
      # refresh always picks up rebuilt CSS/JS.
      cache_control_for_etags: "no-cache"
  else
    plug Plug.Static,
      at: "/",
      from: :ysc,
      encodings: [{"zstd", ".zst"}],
      gzip: true,
      brotli: true,
      only: YscWeb.static_paths(),
      # Digested root icons use the first path segment as `favicon-<digest>.ico`, etc.
      # `:only` matches exact segment names only; `:only_matching` allows those prefixes.
      only_matching: ~w(favicon apple-touch-icon android-chrome),
      # Aggressive caching for Cloudflare - Phoenix digest ensures all assets are hashed
      # 1 year cache (31536000 seconds) with immutable flag since hashed assets never change
      cache_control_for_etags: "public, max-age=31536000, immutable"
  end

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :ysc
  end

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  plug Plug.RequestId
  # Secrets that live in the URL path (webhook tokens, emailed bearer tokens)
  # must not appear in Phoenix request logs (see request_log_level/1).
  plug Plug.Telemetry,
    event_prefix: [:phoenix, :endpoint],
    log: {__MODULE__, :request_log_level, []}

  plug Stripe.WebhookPlug,
    at: "/webhooks/stripe",
    handler: Ysc.Stripe.WebhookHandler,
    secret: {Application, :get_env, [:stripity_stripe, :webhook_secret]}

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    # 30 MB — headroom above the 25 MB business-logic limit in TrixUploadsController.
    # Plug 1.21.0 splits in-memory `:length` from uploaded `:file_length`; set both
    # so Trix uploads keep the 30 MB cap and init does not warn.
    length: 30_000_000,
    file_length: 30_000_000,
    json_decoder: Phoenix.json_library(),
    # Cache raw body so webhook controllers can verify HMAC signatures
    body_reader: {YscWeb.Plugs.CacheRawBody, :read_body, []}

  plug Sentry.PlugContext,
    url_scrubber: {Ysc.SentryScrubber, :scrub_url},
    body_scrubber: {Ysc.SentryScrubber, :scrub_params}

  # Real client IP behind Fly Proxy / Cloudflare (see YscWeb.ClientIP)
  plug YscWeb.Plugs.ClientIP
  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options

  # Restrict /metrics to private IPs in production (before PromEx.Plug)
  plug YscWeb.Plugs.MetricsAuth

  # Prometheus metrics endpoint - must be before router
  plug PromEx.Plug, prom_ex_module: Ysc.PromEx, path: "/metrics"

  # Canonicalize URLs for SEO: redirect `/path/` → `/path` on all routes
  plug YscWeb.Plugs.TrailingSlashRedirect

  plug YscWeb.Router

  # `path_info` is still percent-encoded here (the router decodes it later), so
  # `/webhooks/%66lowroute/<token>/sms` would otherwise dodge the match and have
  # its token logged. Finding 107: emailed bearer tokens use the same shape.
  @doc false
  def request_log_level(%Plug.Conn{path_info: path_info})
      when is_list(path_info) do
    if secret_in_path?(path_info), do: false, else: :info
  end

  def request_log_level(_conn), do: :info

  defp secret_in_path?(path_info) do
    case Enum.map(path_info, &decode_segment/1) do
      ["webhooks", provider | _] when provider in ["flowroute", "printful"] ->
        true

      ["sauna-tiles" | _] ->
        true

      ["t", _token | _] ->
        true

      ["family-invite", _token | _] ->
        true

      ["waivers", "sign", _token | _] ->
        true

      ["newsletter", action, _token | _]
      when action in ["confirm", "unsubscribe"] ->
        true

      ["event-notifications", "unsubscribe", _token | _] ->
        true

      ["events", "photos", _token | _] ->
        true

      ["users", "reset-password", _token | _] ->
        true

      ["users", "settings", "confirm-email", _token | _] ->
        true

      _ ->
        false
    end
  end

  # An undecodable segment can't route to a token-bearing webhook, but fail
  # closed anyway: treat it as sensitive and skip the log line.
  defp decode_segment(segment) do
    URI.decode(segment)
  rescue
    ArgumentError -> "flowroute"
  end
end
