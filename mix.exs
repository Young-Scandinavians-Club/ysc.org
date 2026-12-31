defmodule Ysc.MixProject do
  use Mix.Project

  def project do
    [
      app: :ysc,
      version: "2.81.0",
      elixir: "~> 1.20",
      elixirc_options: elixirc_options_for(Mix.env()),
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      listeners: [Phoenix.CodeReloader],
      dialyzer: [
        plt_file: {:no_warn, "priv/plts/dialyzer.plt"},
        plt_add_apps: [:mix, :credo, :stripity_stripe],
        list_unused_filters: true
      ],
      # Requires Hex >= 2.5.1-dev for ignore_advisories (see etc/scripts/install_hex.sh).
      # cloak/cloak_ecto: no patched release on Hex. We only use Cloak.Ciphers.AES.GCM
      # (see lib/ysc/vault.ex), not the affected AES-CTR cipher or PBKDF2 field.
      # idna 8.0.0 fixes EEF-CVE-2026-117678 (punycode labels decoded before the
      # 63-octet check). swoosh 1.30+ allows idna 8 and hackney 4.11+ requires
      # it, so that advisory is no longer ignored. Do not add it back.
      hex: [
        ignore_advisories: [
          "EEF-CVE-2026-95105",
          "EEF-CVE-2026-94206"
        ]
      ],
      test_coverage: [
        tool: ExCoveralls,
        ignore_modules: [
          Mix.Tasks.CheckQuickbooksSync,
          Mix.Tasks.Ci.EmailPreviews,
          Mix.Tasks.Ci.QueryExplain,
          Mix.Tasks.CopyVendorAssets,
          Mix.Tasks.DebugEmails,
          Mix.Tasks.ExpireCheckoutSessions,
          Mix.Tasks.GenerateVideoPosters,
          Mix.Tasks.LintNotificationSamples,
          Mix.Tasks.Message.Requeue,
          Mix.Tasks.Quickbooks.RetrySyncs,
          Mix.Tasks.Quickbooks.VerifySandbox,
          Mix.Tasks.ShellLint,
          Mix.Tasks.StripStaticImageMetadata,
          Mix.Tasks.TestOutageEmail,
          Mix.Tasks.TestSubscriptionExpiration,
          Mix.Tasks.Webhook.Reprocess,
          Ysc.Application,
          Ysc.Alerts.DiscordHttpClient,
          Ysc.Ci.QueryExplain,
          Ysc.Cldr,
          Ysc.Cldr.Currency,
          Ysc.Cldr.DateTime.Format,
          Ysc.Cldr.DateTime.Formatter,
          Ysc.Cldr.List,
          Ysc.Cldr.Unit,
          Ysc.Credo.NoExternalUrlsInTestConfig,
          Ysc.Credo.NoSleepInTests,
          Ysc.Credo.DateFieldSchemaTypes,
          Ysc.Credo.DateFieldConversions,
          Ysc.Customers.Behaviour,
          Ysc.Flowroute.Client,
          Ysc.Payments.Behaviour,
          Ysc.PromEx,
          Ysc.PropertyOutages.Scraper,
          Ysc.PropertyOutages.Scheduler,
          Ysc.PropertyOutages.OutageScraperWorker,
          Ysc.Quickbooks.Client,
          Ysc.Quickbooks.ClientBehaviour,
          Ysc.SNS.SignatureVerifier,
          Ysc.Stripe.InvoiceBehaviour,
          Ysc.Stripe.PaymentIntentBehaviour,
          Ysc.Stripe.PaymentMethodBehaviour,
          Ysc.Stripe.RetryHelper,
          Ysc.Stripe.SetupIntentBehaviour,
          Ysc.StripeBehaviour,
          Ysc.StripeClient,
          YscWeb.AdminMoneyLive,
          YscWeb.AdminMediaLive,
          YscWeb.AdminSettingsLive,
          YscWeb.AdminUserDetailsLive,
          YscWeb.AdminMembershipsLive,
          YscWeb.AdminBookingsLive,
          YscWeb.AdminEventsNewLive,
          YscWeb.AdminNewsletterEditorLive,
          YscWeb.AdminPostEditorLive,
          YscWeb.DevButtonShowcaseLive,
          YscWeb.DevAvatarShowcaseLive,
          Ysc.Stripe.WebhookHandler,
          Ysc.Quickbooks.Sync,
          Ysc.ExpenseReports.QuickbooksSync,
          YscWeb.Workers.ImageProcessor,
          YscWeb.Workers.ImageReprocessor,
          YscWeb.Workers.QuickbooksSyncExpenseReportBackupWorker,
          YscWeb.Workers.QuickbooksSyncExpenseReportWorker,
          YscWeb.Workers.CreateStripeCustomerWorker,
          YscWeb.Telemetry,
          YscWeb.Uploads,
          YscWeb.EventDetailsLive,
          YscWeb.TahoeBookingLive,
          YscWeb.ExpenseReportLive,
          YscWeb.BookingCheckoutLive,
          YscWeb.CoreComponents,
          YscWeb.Components.AvailabilityCalendar,
          YscWeb.AdminEventsLive.TicketTierForm,
          YscWeb.AdminEventsLive.TicketTierManagement,
          LivePhone,
          YscWeb.Components.Autocomplete,
          YscWeb.MediaPickerComponent,
          YscWeb.UploadComponent,
          YscWeb.AgendaEditComponent,
          YscWeb.AgendasLive.FormComponent,
          YscWeb.AdminEventsLive.ScheduleEventForm,
          YscWeb.AdminEventsLive.TicketReservationForm,
          YscWeb.TrixUploadsController,
          Ysc.Tickets.StripeService,
          YscWeb.AdminNewslettersLive,
          YscWeb.AdminUsersLive,
          YscWeb.AdminEventsLive,
          YscWeb.AdminPostsLive,
          YscWeb.AdminDashboardLive,
          YscWeb.BookingReceiptLive,
          YscWeb.AccountSetupLive,
          YscWeb.OrderConfirmationLive,
          YscWeb.UserTicketsLive,
          YscWeb.UserLoginLive,
          Ysc.Subscriptions,
          Ysc.Tickets,
          Ysc.Media,
          Ysc.Customers,
          YscWeb.HomeLive,
          YscWeb.PasskeyRegistrationLive,
          YscWeb.PaymentSuccessLive,
          Ysc.Controllers.StripePaymentMethodController,
          YscWeb.Workers.QuickbooksSyncRetryWorker,
          YscWeb.Workers.QuickbooksSyncRefundWorker,
          YscWeb.Workers.QuickbooksSyncPayoutWorker,
          Ysc.Stripe.WebhookReconciliationWorker
        ]
      ]
    ]
  end

  def cli, do: []

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Ysc.Application, []},
      extra_applications: [:logger, :runtime_tools, :os_mon, :tzdata]
    ]
  end

  # Gradual typing in tests produces many warnings on intentional invalid-arg assert_raise calls.
  defp elixirc_options_for(:test), do: []
  defp elixirc_options_for(_), do: [module_definition: :interpreted]

  # Specifies which paths to compile per environment.
  # dev/ contains custom Credo checks (Credo is only a dev/test dep), so we must not compile it in prod.
  defp elixirc_paths(:test), do: ["lib", "test/support", "dev"]
  defp elixirc_paths(:dev), do: ["lib", "dev"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      # GHSA-rhv4-8758-jx7v: Decimal < 3.0.0 (DoS via unbounded exponent).
      # GHSA-6c27-994x-c52f / CVE-2026-97853: Decimal < 3.1.2 (DoS via
      # unbounded Decimal.round/3 places).
      # GHSA-qmqp-j3wm-3563 / CVE-2026-137152: Decimal 3.2.0 only (DoS via
      # Decimal.parse/1 SystemLimitError on a long run of fraction zeros).
      # Override pulls 3.2.x onto transitive ~> 2.x (e.g. retry_on,
      # ex_money). 3.2.1 includes the 3.1.2 and 3.2.0 security fixes plus
      # faster arithmetic. We round money with small places (0/1/2) and
      # compare finite amounts; we do not pass NaN, custom Context, or
      # user-controlled places. Ecto :decimal fields still parse request
      # params, so do not ignore this advisory.
      {:decimal, "~> 3.2.1", override: true},
      # ex_aws 2.7+ and stripity_stripe 3.3+ require hackney 4.x; tzdata still lists ~> 1.17
      # and its Hackney adapter expects the 1.x body/ref API. See Ysc.Tzdata.HttpClient.
      # App HTTP uses Req (ExAws.Request.Req, Ysc.Stripe.HttpClient,
      # Ysc.Tzdata.HttpClient). We do not call hackney APIs, pin cacerts,
      # follow redirects with basic_auth, use proxy_auth_fun, HTTP/3, or
      # WebTransport. 4.8.x is pooling / HTTP/2 / HTTP/3 correctness plus
      # h2 0.12.5, certifi 2.18.0 (drops compromised eMudhra CAs).
      # 4.9.1 is docs-only over 4.9.0 (max_body_size 512 MiB /
      # {error, body_too_large}, pinned CA trust, same-origin redirects,
      # IP-literal SSRF spellings, proxy_auth_fun CR/LF/NUL).
      # 4.10.0: HTTP/1.1 chunked max_body_size is checked as chunk data
      # arrives (a single huge chunk used to bypass the cap until the
      # whole chunk was buffered); chunk-size lines > 4096 bytes or more
      # than 16 hex digits are refused. HTTP/2 and HTTP/3 wait for a free
      # stream (checkout_timeout) instead of failing at the peer's
      # concurrent-stream limit; a GOAWAY / refused / rejected request is
      # retried once on a fresh connection (function bodies are not sent
      # twice). Function request bodies work on HTTP/2 and HTTP/3.
      # 4.10.1: insecure / {verify, verify_none} actually disable TLS
      # verification (they were ignored). We do not pass insecure.
      # 4.10.2: pooled checkout slots are released if the caller dies or
      # times out; close returns within ~1s; TLS 1.3 session tickets are
      # resumed one-at-a-time per host; connect_options socket opts stick
      # on pooled connections; streamed Content-Length bodies are sent as
      # declared. extras: h2 0.15.1 (TLS close without waiting for the
      # peer), webtransport 0.5.5 (unused; needs h2 0.15.1), quic 2.6.1,
      # ssl_verify_fun 1.1.9, certifi 2.18.0. We do not use HTTP/3,
      # WebTransport, unix sockets, cookies/1, function request bodies,
      # or insecure. Requires webtransport ~> 0.5.3, certifi ~> 2.18.0,
      # quic ~> 2.6.1, h2 ~> 0.15.0 (we pin 0.15.1).
      # 4.11.0: idna 8.0.0 (EEF-CVE-2026-117678), stricter IDN hostnames
      # (empty label, invalid xn-- label, > 253 chars refused), HTTP/3
      # certificate name checks. 4.11.1 / 4.12.0 harden WebTransport and
      # HTTP/3 (unused). 4.12.0: HTTP/1.1 response headers are capped at
      # 1 MiB / 1000 fields (`max_header_size`, `max_headers`; the S3, SES
      # and Stripe responses we read are far below that); SOCKS5 handshake
      # and HTTP/3 recv_timeout now time out. 4.12.4: close/1 and an owner
      # DOWN take effect at once; a new pooled TLS connection stays open
      # for its first request. 4.13.0: a 204 / 304 no longer closes the
      # connection; `max_keepalive_timeout` env; redirect with a query-only
      # Location keeps the path. 4.13.2 / 4.13.3: HTTP/3 memory bounds,
      # relative redirect fragments, no SNI for IP literals. extras:
      # idna 8.0.0, h2 0.20.0, quic 3.4.0, webtransport 0.5.16, certifi
      # 2.19.0 (optional EU bundle; default bundle unchanged), parse_trans
      # 3.4.2. swoosh 1.30+ allows idna 8. We do not call hackney
      # directly or use HTTP/3, WebTransport, SOCKS5, or WebSocket.
      # 4.14.0 security: IP-literal hosts always full-handshake TLS
      # tickets (GHSA-5577-x5fw-pp55); TLS upgrade refuses pooled
      # connections with leftover HTTP bytes (GHSA-qg6w-vwrc-55c8);
      # HTTP/3 redirects drop credential headers across origins
      # (GHSA-xgrc-fxvx-2g92). Also Alt-Svc linear parse, empty WS
      # fragments counted, HTTP/2 1 MiB header-list. 4.14.1: certifi
      # 2.20.0 (Mozilla 2026-12-03; Buypass Class 2/3, QuoVadis Root
      # CA 1 G3/3 G3, Certigna Root CA dropped). 4.15.0: Host header
      # becomes :authority on HTTP/2 and HTTP/3; duplicate Host
      # refused. 4.15.1: h2 0.21.1 / quic 3.5.0 / webtransport
      # 0.5.17. HTTP/2 COMPRESSION_ERROR when a peer changes the
      # HPACK table size (proxies/CDNs that set it to zero);
      # cancelling a download no longer closes the whole HTTP/2
      # connection. HTTP/1.1 async / {async, once} responses return
      # the pooled connection after done; a late close/1 on a
      # connection already back in the pool is a no-op. Idle pooled
      # connections that fail reuse are closed. HTTP/3 extras
      # (unused): CA-only issuer check, resume re-verify after 7
      # days / expiry.
      # 4.15.2: h2 0.22.0 / quic 3.6.1 (lists ~> 3.6.0) /
      # webtransport 0.5.18. No hackney src/ changes besides
      # the version and extras; HTTP/2 five-second protocol-error
      # close is the h2 0.22.0 GOAWAY fix we already pin.
      # HTTP/3 extras (unused): ignore packets not from the
      # connected or preferred address (RFC 9000 §9); large
      # upload stall; unknown_stream after refused early data;
      # WebTransport flow-control close. App HTTP still uses
      # Req. We do not call hackney, use HTTP/3, async, or
      # insecure.
      {:hackney, "~> 4.15.2", override: true},
      # 0.12.0: serve_socket/2 for embedders that own the TLS listener; handshake
      # now runs in the per-connection process. We do not start h2 servers;
      # hackney talks to h2_connection client APIs only, so those are unused.
      # 0.12.1: decode rejected HEADERS (and CONTINUATION) before dropping them
      # (RFC 9113 §4.3) so HPACK stays in sync after RST_STREAM.
      # 0.12.2: h2_client CLI matches `{closed, Reason}` (h2_connection never
      # sent a bare `closed` atom). We do not run h2_client. hackney already
      # handles `{closed, Reason}`.
      # 0.12.3: SETTINGS_INITIAL_WINDOW_SIZE increase drains buffered DATA
      # (RFC 9113 §6.9.2). Unused in app code; hackney still uses
      # h2_connection client APIs.
      # 0.12.4: existing streams stay valid after GOAWAY (RFC 9113 §6.8);
      # cancel/trailers/respond work in goaway states. A received GOAWAY
      # stays in goaway_received so new requests return
      # {error, goaway_received}. hackney cancel_stream/send_trailers
      # after a peer GOAWAY used to get {error, unknown_request}.
      # 0.12.5: optional connection_window_size (65535..2147483647,
      # default still 65535) raises the connection receive window via
      # a stream-0 WINDOW_UPDATE after SETTINGS. We do not start h2
      # servers. hackney 4.10.0 still passes connection_window_size =>
      # 32 MiB (and initial_window_size 8 MiB) so HTTP/2 downloads
      # over slow links are not stuck at 64 KB/RTT. Invalid values
      # return {error, {invalid_option, {connection_window_size, V}}}.
      # 0.12.6: extension settings by number in the settings map are
      # actually sent (WebTransport). Unused.
      # 0.12.7: MadeYouReset (CVE-2025-8671) caps server stream resets
      # per second. We do not start h2 servers.
      # 0.13.0: SETTINGS flood (CVE-2019-9515) — at most 20 SETTINGS
      # frames per second from a peer, then the connection closes.
      # Applies to clients too. Optional notify_peer_settings /
      # connection_info/1 / report_peer_settings are off by default.
      # 0.14.0: peercert/1; server owns its listen socket; stop_server/1
      # waits. We do not start h2 servers in production.
      # 0.15.0: optional notify_stream_available for clients (off by
      # default). Public client APIs unchanged.
      # 0.15.1: owner/stream handlers learn the peer is gone before the
      # socket closes; TLS close no longer waits ~5s for the peer.
      # Unused in app code; hackney 4.15.2 needs h2 ~> 0.22.0.
      # 0.16.0: opt-in max_body_size (default infinity). 0.17.0 - 0.19.1:
      # server-side and HTTP/2 edge fixes; 0.19.0 stops linking a client
      # connection to the process that opened it (it watches its owner
      # and reports {closed, Reason}). 0.20.0: no SNI for an IP-literal
      # TLS connect, IPv6 works, and h2:connection_info/1 / peercert/1
      # return {error, closed} instead of exiting. 0.21.0: server
      # dispatch/flow-control options, TCP_NODELAY, Content-Length
      # 1*DIGIT, duplicate Host rejected (server APIs unused). 0.21.1:
      # emit HPACK dynamic table size updates after a peer SETTINGS
      # change (RFC 7541 §4.2/§6.3) so COMPRESSION_ERROR is not sent;
      # in-flight DATA after RST is discarded without another reset.
      # 0.21.2: a GOAWAY for a connection error (ENHANCE_YOUR_CALM
      # flood) no longer parks the connection and server owner for
      # five seconds when the peer already closed its socket (TLS
      # especially). We do not start h2 servers; hackney can send
      # GOAWAY on HTTP/2 connection errors.
      # 0.22.0: optional server connection_handler (one process
      # handles requests in arrival order) and request_end_stream
      # (skip the synthetic empty data event for bodiless requests).
      # Unused — we do not start h2 servers. Public client APIs
      # unchanged. hackney 4.15.2 lists h2 ~> 0.22.0;
      # webtransport 0.5.18 lists h2 ~> 0.22.0. Override keeps
      # 0.22.0 (do not bump to 0.23.0 in this PR). We only
      # reach h2 through hackney's client APIs.
      {:h2, "~> 0.22.0", override: true},
      # ex_cldr_calendars 2.4.4 pins digital_token ~> 1.0; ex_cldr_numbers allows 1.x or 2.x but
      # otherwise resolves to 2.0, which blocks the calendars upgrade.
      {:digital_token, "~> 2.1", override: true},
      {:argon2_elixir, "~> 5.0"},
      {:atomex, "~> 0.5"},
      # EEF-CVE-2026-47079/47080/48590: entity-like sequences, CDATA ]]> breakout,
      # and invalid element/attribute names; fixed in xml_builder 2.4.1+. atomex
      # still lists ~> 2.1, so pin the patched floor (used for Atom feeds).
      {:xml_builder, "~> 2.4.1", override: true},
      # Vendored to fix a Range.new/2 deprecation warning upstream hasn't
      # released a fix for — see vendor/blurhash/README.md.
      {:blurhash, path: "vendor/blurhash"},
      # EEF-CVE-2026-111497: OOB write in the bundled Brotli decoder; fixed
      # in 0.3.4. PhoenixBakery compresses assets at compile time (runtime: false).
      {:brotli, "~> 0.3.4", runtime: false},
      {:cachex, "~> 4.1"},
      # 1.18.0: fixes EEF-CVE-2026-142369 (CRITICAL / CVE-2026-142369 /
      # GHSA-h7pp-632v-pgqg — unsafe binary_to_term on the request cookie in
      # ChromicPDF.Plug). Keeps the 1.17.2 CloseTarget Target.disposeBrowserContext
      # fix (#349). Capture and print APIs are unchanged. We use
      # ChromicPDF.capture_screenshot/2 for TV posters, not print_to_pdf or ChromicPDF.Plug.
      {:chromic_pdf, "~> 1.18.0"},
      {:cloak_ecto, "~> 1.3"},
      # Cowboy 2.23 requires cowlib >= 2.24 and OTP 27+ (we run OTP 27/28).
      # 2.23: cowboy_req:read_part/2 accepts max_header_list_size (default
      # 2048, was hardcoded); HTTP/2 idle_timeout no longer resets on
      # frames while no request is in progress; multipart parts end only
      # on a full boundary line; part headers split across chunks after
      # the preamble are kept; starting a listener without socket_opts
      # no longer crashes. We serve HTTP via Phoenix.Endpoint.Cowboy2Adapter
      # and Plug.Parsers :multipart (Plug.Cowboy in tests). We do not call
      # cowboy_req:read_part/2, cowboy_static, Unix sockets, or structured
      # field encoders. Cowboy still allows ranch >= 1.8; we pin 2.5.0.
      # 2.21/2.22 still apply: HTTP/2 max_header_list_size 32768
      # (EEF-CVE-2026-113431), HTTP/1.1 pipelined buffering
      # (EEF-CVE-2026-115701), structured-field VCHAR
      # (EEF-CVE-2026-43966), cowboy_static no longer reads code archives.
      {:cowboy, "~> 2.23", override: true},
      {:cowlib, "~> 2.24", override: true},
      # 2.4.0: trusted_proxies transport option (opt-in; absent means any
      # peer may send a PROXY header). PROXY v1 lines > 107 bytes are
      # rejected before decode; {local, Path} cleanup only deletes
      # sockets/FIFOs; child_spec/5 raises on invalid transport options;
      # set_transport_options/2 updates stored max_connections. We do not
      # enable PROXY protocol (Fly client IP is HTTP headers via
      # YscWeb.ClientIP). Sandbox idle shutdown uses :ranch.procs/2
      # (unchanged). extras: none.
      {:ranch, "~> 2.5.0", override: true},
      {:credo, "~> 1.7.19", only: [:dev, :test], runtime: false},
      {:csv, "~> 3.2"},
      # 1.1.0: cancel/1 also clears a queued repeat? while a worker is
      # running; apply/3 stall timeout updates on later calls (shadowing
      # fix); negative timeouts raise FunctionClauseError; Timer startup
      # is synchronous (:proc_lib); Debouncer.init/1 clears stale
      # schedules on restart. New helpers: sync/0, await/2, cancel_all/0.
      # We only call Debouncer.delay/3 from AdminPostEditorLive (2s
      # autosave; key is post_id or "new_post") with a 0-arity closure
      # that captures assigns and broadcasts. We do not call
      # apply/immediate/cancel, use self() inside the callback, or pass
      # a negative timeout. extras: none.
      {:debouncer, "~> 1.1.0"},
      # Pure-Elixir .xlsx writer (no NIF, no deps); used for the admin sauna
      # tile order export.
      {:elixlsx, "~> 0.6.0"},
      # 1.4.9: plt_add_apps loads the listed apps (operator-precedence
      # parens around `|| []`); :call_with_opaque formats OTP 28
      # {position, type, type_string} triples and drops a stray `}`. Mix
      # tasks, @dialyzer attributes, and list_unused_filters are
      # unchanged. 1.4.8 OTP 28 warning names remain. extras: none
      # (erlex 0.2.9). We use plt_add_apps [:mix, :credo, :stripity_stripe]
      # and no ignore file; CI uses OTP 27, .tool-versions lists OTP 28.
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      # 0.3.0: optional :resource_types (defaults [:a, :aaaa], also :srv).
      # Fly 6PN uses AAAA on ${FLY_APP_NAME}.internal; we do not pass :srv.
      # 0.3.1: look up the hostname of a `{basename, query}` tuple instead
      # of passing the tuple to Resolver.lookup/2 (FunctionClauseError on
      # the real resolver). We pass a string query (`DNS_CLUSTER_QUERY`)
      # or `:ignore`, not a tuple, so the fix is unused. Public APIs
      # unchanged.
      {:dns_cluster, "~> 0.3.1"},
      {:ecto_enum, "~> 1.4"},
      {:ecto_psql_extras, "~> 0.8"},
      {:ecto_sql, "~> 3.13"},
      # EEF-CVE-2026-133555 (HIGH): db_connection 2.10.2 accepted MFArgs in
      # enumerable protocol implementations. 2.10.3 rejects them. Transitive
      # via postgrex/ecto_sql; pin the patched floor. Do not ignore this CVE.
      {:db_connection, "~> 2.10.3", override: true},
      {:ecto_ulid, "~> 0.3"},
      {:eqrcode, "~> 0.2"},
      # 0.10.1: bin_path/0 no longer calls target/0 when :path is set, so
      # start does not raise on an architecture without an esbuild build
      # if MIX_ESBUILD_PATH (or config :esbuild, :path) points at a
      # working executable. We do not set :path; the Mix wrapper still
      # downloads into _build. Public APIs (bin_path/0, run/2,
      # install_and_run/2, configured_version/0) are unchanged.
      {:esbuild, "~> 0.10.1", runtime: Mix.env() == :dev},
      # 2.8.3 / ex_aws_s3 2.6.1. 2.8.0/2.6.0 still patch hex.audit advisories
      # published 2026-11-24: EEF-CVE-2026-59697 (IMDSv2 token request
      # followed redirects), EEF-CVE-2026-59698 (.. in S3 keys),
      # EEF-CVE-2026-62269 (query-string injection via unencoded keys),
      # EEF-CVE-2026-120720 (bucket name as request host). ex_aws_s3:
      # XML/header injection and presigned-URL host control
      # (EEF-CVE-2026-131902, 62273, 63581, 63582, 63583, 65621, 63585,
      # 63584). We upload with configured bucket names and generated keys
      # via ExAws.Request.Req; we do not pass untrusted bucket names with
      # bucket_as_host. Do not ignore these CVEs.
      # 2.8.2: ExAws.Request.Req sends "" as nil so bodyless GET/HEAD/DELETE
      # stay those methods (Req rewrote a non-nil body into POST and broke
      # SigV4). :redirect / :receive_timeout from :req_opts are kept
      # (put_new, not put). HEAD CaseClauseError is hackney-only. Elixir
      # floor is 1.17 / OTP 27 (we are 1.20 / OTP 27–28).
      # 2.8.3: JSON operations no longer send an empty x-amz-content-sha256
      # (Amazon Location Places; unused — we only call S3).
      # 2.6.1: delete_multiple_objects/3 sends `delete` as a sub-resource
      # so the 2.8.0 path encoder does not treat `/?delete` as a key. We
      # call delete_object/2, not delete_multiple_objects/3.
      {:ex_aws_s3, "~> 2.6.1"},
      {:ex_aws, "~> 2.8.3"},
      {:ex_cldr_calendars, "~> 2.4"},
      {:ex_cldr_currencies, "~> 2.17"},
      # 2.25.7: drop deprecated mix.exs `xref: [exclude: [:eprof]]` that
      # warned on Elixir 1.20 when compiling as a dependency.
      # 2.25.8: `meta_zones/1` returns `%{}` for locales without metazone
      # names (`:und`) so timezone format symbols `z`/`zzzz`/`v`/`vvvv`
      # and `Cldr.DateTime.Timezone.non_location_format/2` do not raise
      # BadMapError. Public `Cldr.DateTime.to_string/3` APIs are
      # unchanged. We configure `Cldr.DateTime` as a Ysc.Cldr provider
      # (generated Format/Formatter modules) but format dates with
      # Calendar/strftime, not Cldr timezone names. Pin the patched floor.
      {:ex_cldr_dates_times, "~> 2.25.8"},
      {:ex_cldr_numbers, "~> 2.38"},
      {:ex_cldr_person_names, "~> 1.1"},
      {:ex_cldr_territories, "~> 2.12"},
      {:ex_cldr_units, "~> 3.20"},
      {:ex_cldr, "~> 2.47"},
      # Stay on 1.12 / ex_money 5.x. 2.x pulls ex_money 6 (Localize instead of
      # Cldr). That breaks `mix compile`: module attributes like
      # `Money.new(:USD, "0.30")` call Localize.Locale.Loader, which Mix does
      # not start. Runtime `Money.Ecto.Composite.Type.equal?/2` also raises on
      # a nil amount during changeset cast. Do not bump until the Cldr backend
      # (`Ysc.Cldr`, `default_cldr_backend`) is migrated.
      {:ex_money_sql, "~> 1.12"},
      # 0.4.12: libphonenumber metadata v9.0.41 (0.4.11 was v9.0.26);
      # debug logging is opt-in via config :ex_phone_number, :debug_log
      # (default off). Elixir floor is ~> 1.15 (we are 1.20). Public
      # parse/format/valid APIs and Metadata.get_for_region_code /
      # get_region_code_for_number are unchanged. extras: none
      # (sweet_xml 0.7.5).
      {:ex_phone_number, "~> 0.4.12"},
      {:excoveralls, "~> 0.18", only: :test, runtime: false},
      {:file_type, "~> 0.1.0"},
      # 0.24.0: close HTTP/1 connections after request/response errors
      # before returning them to the pool (stale Mint 1.11 refs after
      # receive timeouts). Also HTTP QUERY method, pool_timeout wait for
      # dynamic HTTP/2 pools, async TLS shutdown. We use Finch.build/4 +
      # Finch.request/2 (QuickBooks, Discord, Flowroute, outage scraper).
      # We do not use :query, start_pool/3, or SSLKEYLOGFILE. No documented
      # 0.23→0.24 breaking changes.
      {:finch, "~> 0.25.0"},
      # 1.12.0: EEF-CVE-2026-144982 (default partial_chain skipped hostname
      # checks when the trust store held an end-entity cert), EEF-CVE-2026-140329
      # (HTTP/2 CONTINUATION fragments kept whole socket reads alive),
      # EEF-CVE-2026-134902 (quadratic HTTP/1 response-line reparsing),
      # EEF-CVE-2026-143856 (HTTP/2 PING ACKs blocked forever without
      # send_timeout), EEF-CVE-2026-144881 (quadratic connection /
      # transfer-encoding header concat), EEF-CVE-2026-142018 (quadratic
      # content-length error formatting). 1.12.2: EEF-CVE-2026-155482
      # (unbounded content-length parsed with String.to_integer/1, so a
      # huge value cost CPU on every HTTP/1 body fragment). 1.11.0 still
      # covers EEF-CVE-2026-91043 / 92103 / 94194. Finch still lists mint
      # ~> 1.8, so pin the patched floor. Do not ignore these advisories.
      {:mint, "~> 1.12.0", override: true},
      # 1.1.1: CVE-2026-144493 (MEDIUM / GHSA-w8f2-6855-r9xf) copies
      # decoded string literals before adding them to the HPACK dynamic
      # table, so table entries no longer keep the header block / socket
      # read alive. CVE-2026-129527 (MEDIUM / GHSA-7989-xcgc-c464)
      # encodes :never_store headers as never-indexed literals that
      # reference only the static table. CVE-2026-139970 (MEDIUM /
      # GHSA-q77q-96f5-6mh9) HPAX.resize/2 no longer grows an encoding
      # table past the max_table_size given to HPAX.new/2. mint lists
      # hpax ~> 1.1; we do not call HPAX. Pin the patched floor. Do not
      # ignore these advisories.
      {:hpax, "~> 1.1.1", override: true},
      # 0.38.5: quadratic-time parsing of unbalanced tags in the built-in
      # mochiweb parser is linear again (open-element names are tracked so
      # a non-matching end tag is rejected without scanning the stack;
      # parse tree unchanged). Functional :nth-child / :nth-of-type match
      # with O(1) remainder arithmetic instead of scanning an+b values.
      # We parse with Floki.parse_fragment/1 then find/text/raw_html
      # (newsletter HTML, SES no-track, open-in-new-tab, SMS strip). We
      # do not pass attributes_as_maps, html_parser, or parser_args, or
      # call find/2 on an unparsed string. Public APIs unchanged.
      {:floki, "~> 0.38.5"},
      # 0.29.0: Flop.Schema is a behaviour (`use Flop.Schema` + `@flop_options`)
      # instead of a protocol (`@derive`). field_info/2, get_field/3, and
      # primary_key/1 take the schema module. Schema option accessors are gone
      # (use Flop.get_option/3 and Flop.allowed_fields/2). We paginate with
      # validate_and_run/3 + page pagination; join fields still declare ecto_type.
      # 0.29.1: InvalidParamsError/InvalidCursorError messages omit raw params
      # and cursors (fields still hold them). get_field/3 on a plain map without
      # the join path's first key falls back to the field name. Non-struct
      # Flop.Schema + Ecto adapter raises. max_cursor_size applies to unvalidated
      # cursors.
      # 0.29.2: reject cursors that contain a struct (EEF-CVE-2026-130411
      # CRITICAL — crafted cursor could execute code). Encode date/time/
      # decimal cursor values as strings. We paginate with page pagination,
      # not cursors; pin the patched floor. Do not ignore this CVE.
      {:flop, "~> 0.29.2"},
      # 0.27.0: requires Flop 0.29; sortable/filterable via allowed_fields/2.
      {:flop_phoenix, "~> 0.27.0"},
      {:gen_smtp, "~> 1.3"},
      {:gettext, "~> 1.1"},
      {:goth, "~> 1.4"},
      # 7.6.1: Hammer.ETS.FixWindow.set/4 typespec is non_neg_integer() so
      # Dialyzer accepts set(key, scale, 0) (runtime always did). Tutorial
      # and v7 upgrade guide suggest {:hammer, "~> 7.0"} not "~> 7.0.0".
      # 7.6.0: LeakyBucket/TokenBucket deny wait + cost>1 + Atomic
      # FixWindowPerKey hang. We use default :fix_window (hit/3 scale+limit),
      # not SlidingWindow or TokenBucket. mix hammer.install is unused
      # (Igniter optional). Pin the patched floor.
      {:hammer, "~> 7.6.1"},
      # 1.5.5: CSS.scrub treats nested tags inside <style> as empty (parser can
      # pass a tree instead of a string); HTML5 also tightens meta http-equiv
      # and object data=. We use BasicHTML / TrixScrubber / strip_tags, not
      # HTML5, but pin the patched floor.
      # 1.5.6: CSS.scrub decodes invalid CSS escapes (surrogates / > U+10FFFF)
      # as U+FFFD instead of crashing; HTML5 object data= also rejects
      # http(s) URLs (CVE to be published). We still do not use HTML5 or
      # CSS.scrub in app code; pin the patched floor.
      {:html_sanitize_ex, "~> 1.5.6"},
      {:image, "~> 1.2"},
      {:iso, "~> 1.4"},
      {:jason, "~> 1.4"},
      # 1.11.13: EEF-CVE-2026-65625..65632 (AES-GCM tag length, RSA PKCS1
      # unwrap, JWE zip bomb, shared_secret recursion, weak PKCS#8 PBKDF2,
      # X25519 timing, RSA JWK factoring DoS, ECDSA length). crypto_fallback
      # default is now false. We sign Google Wallet JWTs with Joken RS256 PEM
      # maps (native OTP crypto); we do not decrypt JWE, derive ECDH secrets,
      # or export encrypted PKCS#8. joken lists ~> 1.11.12 and goth ~> 1.11,
      # so pin the patched floor.
      {:jose, "~> 1.11.13", override: true},
      # 2.8.0: default exp/nbf reject non-numeric values (RFC 7519 NumericDate;
      # Erlang term order used to treat a string/null exp as never-expire).
      # Before hooks that halt with a non-`{:error, reason}` tuple now return
      # {:error, :wrong_hook_return} instead of succeeding. We still sign
      # Google Wallet JWTs with Signer.create("RS256", %{"pem" => ...}) and
      # generate_and_sign/3 on an empty token config — no default claims,
      # peek, hooks, or JWK signers. 2.7.0 Elixir 1.16 / OTP 26 floor and
      # JOSE.JWK Signer.create remain. jose stays on the 1.11.13 override
      # (joken still lists ~> 1.11.12).
      {:joken, "~> 2.8.0"},
      # 3.0.3: require spek ~> 0.5.0 (associativity flattening in Spek.optimize/1).
      # 3.0.4: literal allow/deny true|false eval via Spek so Elixir 1.20 does not
      # warn about dead authorize?/4 branches; missing-rule warnings put policy
      # and check modules in the message instead of Logger metadata. DSL and
      # authorize/4 return values are unchanged.
      {:let_me, "~> 3.0"},
      # 0.10.0: gettext on put_toast/send_toast messages is gone; connection-notice
      # translation is opt-in via :gettext_backend. 0.10.1/0.10.2: custom Phoenix
      # flash components rerender on same-kind replacement and LiveView navigation.
      {:live_toast, "~> 0.11"},
      # 2.3.17: IPv4 lookup in IPv4-less MMDB trees returns not_found
      # instead of {error, not_found}. GeoIP.lookup/1 already matches
      # :not_found (empty map). GeoLite2-City includes IPv4, so that
      # path is unused. 2.3.16 Accept-header commas remain unused
      # (custom S3 fetcher). Public :locus.lookup/2 and start_loader/3
      # APIs are unchanged.
      {:locus, "~> 2.3.17"},
      {:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false},
      # passbook pins nested_filter ~> 1.2.2; override keeps drop_by_key/drop_by_value
      # used in Passbook.Pass.generate_json/1.
      # 2.2.0: filter/take_by_key/compact accept empties: :prune (default) | :keep;
      # compact prune_empty is a deprecated alias (removed in 3.0). We do not
      # call filter, take_by_key, or compact in app code.
      {:nested_filter, "~> 2.2", override: true},
      {:mjml_eex, "~> 0.13"},
      # 1.3.0: Elixir 1.15 floor; Process.info parent for allowances when
      # `$callers` is missing. 1.3.1: shared-mode verify after an unexpected
      # call no longer crashes (empty expectation map instead of nil).
      # 1.3.2: walking parent PIDs returns [] when Process.info/2 is nil
      # (an ancestor already exited) instead of raising CaseClauseError.
      {:mox, "~> 1.3", only: :test},
      # 2.24.3: Elixir 1.17 / OTP 26 floor (we are 1.20 / OTP 27–28). Staging
      # and pruning re-check job state so a concurrent cancel/retry is not
      # revived or deleted. Unique advisory lock keys are hashed from field
      # values (stable across builds; they change once on this upgrade).
      # Cron DST: next_at/last_at use the match date's offset; fixed-hour
      # entries run once on fall-back. Cron expressions trim whitespace.
      # update_job accepts scheduled_in, waits for row locks, returns
      # {:error, :not_found}, and only reschedules available/scheduled jobs.
      # We do not call update_job. Reindexer timeout default is 1 hour
      # (was 15s). {:snooze, 0} is in Worker.result(). Shutdown grace
      # includes producer ack time. Inline inserted_at is unused (Basic).
      # 2.24.2 snooze jsonb_set / pkill release remain. We snooze with
      # {:snooze, seconds} in EmailNotifier / NewsletterSender and do not
      # mutate job.meta during perform. AdminSettingsLive still uses
      # Oban.Notifier.listen/1 (:ok). extras: none.
      {:oban, "~> 2.24.3"},
      {:passbook, "~> 0.1"},
      {:phoenix_bakery, "~> 1.0", runtime: false},
      # 4.7.1: mix.exs uses elixirc_options no_warn_undefined instead of
      # the removed xref: [exclude: ...] (Elixir 1.20 warning when compiling
      # as a dependency). CheckRepoStatus still defaults migration_lock:
      # false via put_new (4.7.0 already disabled the lock). Sandbox
      # decode_metadata/1 validates repo/owner/trap_exit types so a
      # client-supplied header cannot pass a non-pid owner. We plug
      # CheckRepoStatus in the code-reloader block only and do not use
      # Phoenix.Ecto.SQL.Sandbox. extras: none.
      {:phoenix_ecto, "~> 4.7.1"},
      {:phoenix_html_helpers, "~> 1.0"},
      {:phoenix_html, "~> 4.3"},
      # 0.9.1: skip Ecto repos that cannot resolve an extras module
      # (dynamic/unnamed names from Ecto.Repo.all_running/0). We only
      # have named Ysc.Repo + ecto_psql_extras; pin the patched floor.
      {:phoenix_live_dashboard, "~> 0.9.1"},
      {:phoenix_live_reload, "~> 1.7", only: :dev},
      # 1.2.18: a LiveComponent in the clone of a locked element used to
      # be destroyed even though the server re-rendered it while it was
      # being removed (#4546; same as 1.2.17 #4545 via a different path).
      # Client destroy now uses findComponentOrClone so a lock clone
      # keeps the cid. Public Elixir APIs are unchanged. We nest
      # LiveComponents in admin search, media picker, ticket tiers, and
      # uploaders.
      # 1.2.17: three security fixes. EEF-CVE-2026-147458 (MEDIUM /
      # GHSA-2q9v-377w-w77r): a join accepted a static token in place of
      # the session token and the reverse, skipping live_session on_mount
      # hooks (auth/onboarding/admin live there). CVE-2026-144882: a join
      # accepted a client-provided `sticky` flag. CVE-2026-134907:
      # quadratic time/memory when a client registers many upload
      # entries. Do not ignore these advisories.
      # 1.2.16: EEF-CVE-2026-144442 (MEDIUM / GHSA-j3px-pm98-mpw3).
      # dynamic_tag/1 used to accept a tag name when html_escape/1 left
      # it unchanged, so space / tab / `/` / `=` injected attributes
      # (onerror). Tag names must now start with an ASCII letter and
      # cannot contain whitespace, controls, or "'<>&/= . We call
      # dynamic_tag from CoreComponents.header/1 with attr :tag values
      # ~w(h1 h2 h3) (compile-time whitelist). Do not ignore this CVE.
      # 1.2.15 is 1.2.14 plus generated client TS decls (same Elixir/JS).
      # 1.2.14: EEF-CVE-2026-126334 (MEDIUM / GHSA-v4p7-3pm2-wq6c). A
      # router-mounted LiveView joined without `"url"`/`"redirect"` used
      # to skip its live_session on_mount hooks. Auth/onboarding/admin
      # checks live in live_session hooks, so pin the patched floor.
      # Also: refuse joins whose url has no host; only call
      # handle_params/3 on patch when defined. 1.2.13: upload
      # file-reader/chunk-timeout/errored-entry handling; wait for
      # ancestor locks before auto_upload; hooked <svg> inner updates;
      # live-link target/download on child clicks; form recovery
      # completion order; reload-cookie clear; focus retry only if
      # focus did not move. Socket opts (e.g.
      # max_channels_per_transport) now forward to Phoenix.Socket. We
      # auto_upload receipts/avatars/media and nest children in <.link>;
      # we do not set formtarget, ColocatedCSS, onDocumentPatch, or
      # max_channels_per_transport. 1.2.12: hook disconnected() runs
      # once; JS.push no longer mutates opts; assign_async falsy keys;
      # caret restore for search/url/tel.
      {:phoenix_live_view, "~> 1.2.18"},
      # 0.13.0: regex assert_path/refute_path; LiveView phx-change sends
      # `_unused_*` for untouched fields; only the activated submitter's
      # data is sent (implicit submit uses the first). 0.13.1: Elixir 1.18
      # floor (we are 1.20). 0.14.0: LiveView assertion retry interval is
      # configurable (`:timeout_interval_wait_time`, default 100 ms);
      # unsupported assertion options raise; fill_in refuses readonly
      # fields; trigger-action submits keep typed values; phx-change
      # honors phx-no-unused-field. We only set `:endpoint` in
      # config/test.exs and do not import PhoenixTest in ConnCase yet.
      # Registration and security LiveViews use phx-trigger-action; we
      # still drive those with LiveViewTest, not PhoenixTest.
      {:phoenix_test, "~> 0.14.0", only: :test, runtime: false},
      # 0.1.17: optional system Lexbor (`LAZY_HTML_SYSTEM_LEXBOR=true`,
      # unused), Lexbor v3.0.1, remaining unbounded tree ops on dirty
      # CPU schedulers, smaller inspect/2. 0.1.16: query/2 and filter/2
      # raise ArgumentError on invalid CSS (Lexbor null selector list
      # after discarded :has/:is/:where) instead of crashing. 0.1.15:
      # to_tree/2 copies text/comment binaries so the result does not
      # retain the whole document. Public query APIs are unchanged.
      # extras: none (fine 0.2.0, elixir_make 0.10.1). We use lazy_html
      # only in tests via LiveViewTest (from_fragment/from_document
      # without limits); we do not parse untrusted HTML with lazy_html
      # (that's html_sanitize_ex). 0.1.14 parse-limit options remain.
      # 0.1.13: EEF-CVE-2026-92106 (LOW) escapes <style>/<script> text
      # inside SVG and MathML on to_html/2. phoenix_live_view lists it
      # optional ~> 0.1.0; pin the patched floor.
      {:lazy_html, "~> 0.1.17", only: :test},
      {:phoenix_turnstile, "~> 1.2"},
      # 1.8.18: EEF-CVE-2026-121807 (HIGH / GHSA-mp48-9ff3-7rrv)
      # unauthenticated long-poll bodies and WebSocket frames used to
      # decode into 8–11× their wire size in the socket process (one
      # ~8MB message ≈ 300MB). Incoming messages now decode under
      # :max_parse_heap_size (default 4_000_000 words / 32MB on 64-bit);
      # oversize decode closes the socket. Do not ignore this advisory.
      # We mount LiveView websocket only (vsn 2.0.0) and keep the
      # default cap. Also encodes interpolated values in static ~p urls
      # (#6909), raises on standalone "." path segments (#6910), copies
      # Presence.syncDiff state (#6919), and uses the default serializer
      # on LongPoll fallback (#6920; we do not enable longpoll).
      # 1.8.17: EEF-CVE-2026-129344 (HIGH / GHSA-5vmc-qgf8-rw36) an
      # unencodable channel broadcast used to DoS every client on the
      # topic; fastlane now stops only channels using the failing
      # serializer. EEF-CVE-2026-128361 (HIGH / GHSA-pvfx-rx4x-phrr)
      # Presence stringifies keys so a non-binary key cannot crash the
      # tracker. We track editor presence with string socket ids
      # (`YscWeb.Presence`). 1.8.16: phoenix.js connection-handling
      # races (#6867) and WebSocket close code 1000 is no longer
      # special-cased (#6880). Endpoint.socket/3 accepts
      # max_channels_per_transport (default 100). We broadcast
      # "disconnect" on logout and keep the default channel cap.
      # Requires phoenix_pubsub ~> 2.4 (lock 2.4.1); we only call
      # subscribe/2, unsubscribe/2, broadcast/3. 1.8.15 replaceTransport
      # detach-before-close is superseded by the Connection class.
      # 1.8.14: LongPoll fetch timer leak (we use websocket only);
      # VerifiedRoutes :router must be a compile-time module; local path
      # validation is shared across redirect, static_path, and ~p.
      # 1.8.13: phoenix.js reconnects after Chrome freeze/resume.
      # 1.8.12: clear return_to after login; drop channel messages
      # without a join_ref. EEF-CVE-2026-56811/56812: channel join DoS +
      # Presence JS prototype collision; fixed in 1.8.9+. phx.gen.cert
      # Chromium cert and phx.new Tailwind 4.3.3 are unused.
      {:phoenix, "~> 1.8.18"},
      # plug 1.20.0/1.20.1 retired on Hex (accidental Plug.Conn.upgrade break).
      # 1.20.5: CVE-2026-130409 caps query params (`:max_params`, default
      # 10_000) and JSON decode heap (`:max_parse_heap_size`, default
      # 4_000_000 words / 32MB). CVE-2026-135639 caps headers per multipart
      # part (`:max_headers`, default 10). decode/4 is deprecated in favor of
      # decode/3; multipart_to_params must be a module, not an MFA. We do not
      # call decode/4 or pass multipart_to_params. Both endpoints use
      # Plug.Parsers with :urlencoded/:multipart/:json (Jason) and keep the
      # defaults. CacheRawBody remains a body_reader MFA (unchanged). 1.20.4
      # still covers EEF-CVE-2026-120287 (empty multipart headers vs :length).
      # 1.20.6: Plug.CSRFProtection.get_csrf_token_for/1 raises for URLs
      # browsers may resolve to a different host; Plug.Conn.Utils.params/1
      # handles escaped quotes; multipart part header names/values reject
      # line breaks. We call Phoenix.Controller.get_csrf_token/0 (not
      # get_csrf_token_for/1).
      # 1.21.0: EEF-CVE-2026-155471 (LOW / GHSA-98gh-x2cw-f3v8)
      # Plug.Upload temp dirs are owner-checked (mode 0700). JSON and
      # in-memory multipart :length default 8MB → 1MB. Uploaded files
      # are limited by :file_length (default 8MB). The endpoint sets
      # length and file_length to 30_000_000 for Trix. Do not ignore
      # this advisory. Phoenix still lists plug ~> 1.14, so pin the
      # patched floor.
      {:plug, "~> 1.21.0", override: true},
      # 2.2.1: ArgumentError on wrong-typed Plug.Crypto args no longer puts
      # the secret key base in the stacktrace (EEF-CVE-2026-105963 /
      # GHSA-ffw9-w85g-f2vh). Public sign/verify/encrypt/decrypt and
      # secure_compare APIs are unchanged. Phoenix/Plug still list ~> 2.2,
      # so pin the patched floor.
      {:plug_crypto, "~> 2.2.1", override: true},
      {:plug_cowboy, "~> 2.9"},
      # 0.23.1: Hex retired 0.23.0 (SCRAM authentication). Rejects
      # iteration counts below 1 (Postgres can store i=0 and the client
      # looped forever in PBKDF2) and uses :crypto.pbkdf2_hmac/5.
      # CVE-2026-151446: channel_binding: :require waits for a verified
      # SCRAM-SHA-256-PLUS SASLFinal before accepting AuthenticationOk.
      # We reach Postgres through Ecto / Postgrex (Ysc.Repo) and do not
      # set channel_binding: :require. Public query APIs are unchanged.
      # ecto_sql still lists postgrex ~> 0.19 or ~> 1.0, so pin the
      # patched floor. Do not ignore this advisory.
      {:postgrex, "~> 0.23.1"},
      {:prom_ex, "~> 1.12"},
      # 0.7.5: put_aws_sigv4 drops generated Authorization / x-amz-* headers
      # before re-signing a retry; 303 See Other becomes GET except HEAD.
      # We do not pass :aws_sigv4 (S3 is ExAws). Stripe uses Req.request with
      # redirect: false. Other callers are GET or POST (303 POST already
      # became GET). Pin the patched floor.
      {:req, "~> 0.7.5"},
      {:retry_on, "~> 0.1"},
      # 14.3.0: Sentry.LoggerHandler default :capture_excluded_domains is
      # [:cowboy] only (was [:cowboy, :bandit]), so Bandit request crashes
      # reach Sentry again. Bandit apps that also plug Sentry.PlugCapture
      # can double-report; Cowboy apps should keep PlugCapture. We serve
      # HTTP via Phoenix.Endpoint.Cowboy2Adapter and use PlugCapture in
      # YscWeb.Endpoint, plus LoggerHandler in Ysc.Application (no custom
      # excluded domains). Also: default header denylist matches by
      # substring; %{key} placeholders without params stay in logs; W3C
      # baggage whitespace; Quantum 5-field crons (unused). extras: none.
      # 14.2.0: dynamic sampling context as the envelope trace header.
      # 13.5.0: optional Oban cron should_report_error_check_in_callback; tracing
      # span/parent fixes. We do not enable Sentry.Integrations.Oban or OpenTelemetry.
      # 13.5.1: rate-limit windows log once; per-event 429 drops at :debug (SDK spec).
      {:sentry, "~> 14.3.0"},
      # 0.20.0: default engine is offline `next` (legacy via
      # `--engine legacy --private`). Newly covered code and cross-file
      # evidence can change findings/confidence; skip fingerprints and
      # Sobelow.run/0 stay. Elixir floor stays ~> 1.12. A bare `--exit`
      # still means `--exit low` and overrides `.sobelow-conf`; CI
      # passes `--exit high` to keep the committed fail-on-high gate.
      # 0.16.0: XSS.Raw covers HEEx/~H (and ignores benign local raw/1);
      # XSS.SendResp follows put_resp_content_type / put_resp_header;
      # github format; --include-mix-tasks/--include-scripts/--summary.
      {:sobelow, "~> 0.20.0", only: [:dev, :test], runtime: false},
      # 3.3.3: require hackney ~> 4.9 for its security fixes. No lib/
      # changes (CI/config/lock only). We route Stripe HTTP through
      # Ysc.Stripe.HttpClient (Req); 3.3.2 already stopped setting
      # Connection: keep-alive, which hackney 4.x rejected with
      # :protocol_error. Public Stripe.* APIs we call (Customer,
      # Subscription, PaymentIntent, Refund, Invoice, PaymentMethod,
      # SetupIntent, SubscriptionSchedule, Charge, Checkout.Session,
      # Converter, Webhook, WebhookPlug) are unchanged. extras: none
      # (hackney is on the 4.15.2 override).
      {:stripity_stripe, "~> 3.3.3"},
      # EEF-CVE-2026-54893: Microsoft Graph adapter URL path injection; fixed in 1.26.3+.
      # 1.27.1: AmazonSES returns {:error, %{code, message}} instead of crashing when
      # SES error XML is missing Code/Message nodes (we use SES).
      # 1.28.0: TurboSMTP adapter. 1.28.1: Customer.io CC. We use AmazonSES, so
      # both are unused.
      # 1.29.1: Sendmail runs the binary directly (no shell) and string
      # cmd_args are deprecated; Customer.io attachments and Mailgun tags
      # fixes (we use AmazonSES). 1.30.0: allows IDNA 8.x (hackney 4.11+).
      # 1.31.0: AmazonSES returns {:error, {type, message}} for malformed
      # addresses instead of raising MatchError; Cloudflare adapter and
      # the Test adapter's fail_next_delivery/2 are unused. 1.31.1:
      # GHSA-qvfg-97fv-4gh6 SMTP command / email header injection;
      # AmazonSES deliver/2 returns {:error, reason} for control
      # characters in addresses and header names.
      # 1.32.0: AmazonSESV2 adapter (SES API v2 SendEmail; we keep
      # AmazonSES Query API). SMTP.com / Sequenzy / Teneo adapters
      # unused. Inline-attachment cid on SendGrid/Mailgun etc. unused
      # (we do not attach files). ASCII domain addresses no longer make
      # deliver/2 exit. Pin the floor.
      {:swoosh, "~> 1.32.0"},
      # 0.5.2: httpc download uses max_header_size: 32_768 so GitHub
      # release redirects do not fail with {:header_too_long, {:max, 10240}}
      # on OTP 27+ (default max is 10240). Also fixes "overide" →
      # "override" in the proxy/cert error message. Public APIs
      # (bin_path/1, run/2, install_and_run/2, configured_version/0)
      # are unchanged. We do not set :path; the Mix wrapper still
      # downloads into _build. Tailwind CSS stays 4.3.3.
      {:tailwind, "~> 0.5.2", runtime: Mix.env() == :dev},
      # 1.2.0: tags may be a 1-arity function (supersedes tag_values in docs).
      # tag_values is still supported and emits no deprecation warning. We keep
      # tag_values because PromEx/Peep, LiveDashboard, and prometheus_core still
      # read metric.tags as a list of keys plus metric.tag_values/1.
      {:telemetry_metrics, "~> 1.2"},
      {:telemetry_poller, "~> 1.3"},
      {:timex, "~> 4.0"},
      # 0.11.0: ?scope= is ignored by default and default_scope is always
      # sent to Facebook (including when allowed_request_params lists
      # :scope). Set allowed_scopes: [...] to let requests pick, or
      # :any for the old behavior. Tokens are requested with POST;
      # expired tokens report unauthorized; token errors are text.
      # 0.10.1: stop pinning Graph API v2.8 and prefer picture.data.url
      # for profile images. We already set default_scope:
      # "email,public_profile" and profile_fields including
      # picture.type(large). Login/reauth URLs never pass ?scope= (only
      # redirect_to / reauth / return_to / mobile_redirect_uri /
      # code_challenge). We do not set allowed_scopes,
      # allowed_request_params, uid_field, or token_url. extras: none
      # (oauth2 stays 2.1.1).
      {:ueberauth_facebook, "~> 0.11.0"},
      # 0.14.0: info.email is nil unless Google reports the address as
      # verified (email_verified). Set allow_unverified_email: true to
      # always report it. We already reject unverified Google emails in
      # AuthController (provider_email_verified?/1) and do not set that
      # option. hd is enforced at callback when set (we do not set hd).
      # ?scope= is ignored by default; set allowed_scopes: [...] or :any
      # to restore request-param scopes. Login/reauth URLs never pass
      # scope (only redirect_to / reauth / return_to /
      # mobile_redirect_uri / code_challenge). uid_field: :email fails
      # with missing_email when there is no verified address (we keep
      # the default uid_field: :sub). Token/userinfo errors fail the
      # callback instead of raising. extras: none (oauth2 stays 2.1.1).
      {:ueberauth_google, "~> 0.14.0"},
      {:ueberauth, "~> 0.10"},
      {:uuid, "~> 1.1"},
      {:wax_, "~> 0.7"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      precommit: [
        "format",
        "compile --warnings-as-errors",
        "credo --strict",
        "dialyzer",
        "shell_lint",
        "cmd python3 etc/scripts/lint_fly_config.py",
        "lint_notification_samples"
      ],
      test: [
        "ecto.create --quiet",
        "ecto.migrate --quiet",
        "run priv/repo/test_seeds.exs",
        "test"
      ],
      "assets.setup": [
        "tailwind.install --if-missing",
        "esbuild.install --if-missing"
      ],
      "assets.build": [
        "copy_vendor_assets",
        "generate_video_posters",
        "strip_static_image_metadata",
        "tailwind default",
        "tailwind admin",
        "esbuild default",
        "esbuild admin",
        "esbuild html5_qrcode"
      ],
      "assets.deploy": [
        "copy_vendor_assets",
        "generate_video_posters",
        "strip_static_image_metadata",
        "tailwind default --minify",
        "tailwind admin --minify",
        "esbuild default --minify",
        "esbuild admin --minify",
        "esbuild html5_qrcode",
        "phx.digest"
      ]
    ]
  end
end
