defmodule QueryConsole.MixProject do
  use Mix.Project

  def project do
    [
      app: :query_console,
      version: "0.1.0",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  def application do
    [
      mod: {QueryConsole.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      # 1.8.18: EEF-CVE-2026-121807 (HIGH / GHSA-mp48-9ff3-7rrv)
      # unauthenticated long-poll bodies and WebSocket frames used to
      # decode into 8–11× their wire size in the socket process (one
      # ~8MB message ≈ 300MB). Incoming messages now decode under
      # :max_parse_heap_size (default 4_000_000 words / 32MB on 64-bit);
      # oversize decode closes the socket. Do not ignore this advisory.
      # Query Console has no Presence module and mounts LiveView with
      # websocket + longpoll (vsn 2.0.0), so the default cap applies to
      # both transports. 1.8.18 also uses the default serializer when
      # falling back to LongPoll (#6920), encodes interpolated values in
      # static ~p urls (#6909), and raises on standalone "." path
      # segments (#6910). 1.8.17: EEF-CVE-2026-129344 (HIGH /
      # GHSA-5vmc-qgf8-rw36) an unencodable channel broadcast used to
      # DoS every client on the topic; fastlane now stops only channels
      # using the failing serializer. EEF-CVE-2026-128361 (HIGH /
      # GHSA-pvfx-rx4x-phrr) Presence stringifies keys so a non-binary
      # key cannot crash the tracker. 1.8.16: phoenix.js
      # connection-handling races (#6867) and WebSocket close code 1000
      # is no longer special-cased (#6880). Endpoint.socket/3 accepts
      # max_channels_per_transport (default 100). We keep the default
      # channel cap. Requires phoenix_pubsub ~> 2.4 (lock 2.4.1); we
      # only start {Phoenix.PubSub, name: QueryConsole.PubSub}. 1.8.15
      # replaceTransport detach-before-close is superseded by the
      # Connection class. 1.8.14: LongPoll fetch timers are cleared
      # after success or abort (#6811); VerifiedRoutes :router must be a
      # compile-time module. 1.8.13: phoenix.js reconnects after Chrome
      # freeze/resume. 1.8.10: longpoll POST timeout close-and-retry.
      # phx.gen.auth / phx.gen.cert / phx.new unused (Tailwind stays 4.1.7).
      {:phoenix, "~> 1.8.18"},
      # plug 1.20.0/1.20.1 retired on Hex (accidental Plug.Conn.upgrade break).
      # 1.20.5: CVE-2026-130409 caps query params (`:max_params`, default
      # 10_000) and JSON decode heap (`:max_parse_heap_size`, default
      # 4_000_000 words / 32MB). CVE-2026-135639 caps headers per multipart
      # part (`:max_headers`, default 10). decode/4 is deprecated in favor of
      # decode/3; multipart_to_params must be a module, not an MFA. We do not
      # call decode/4 or pass multipart_to_params. The endpoint uses
      # Plug.Parsers with :urlencoded/:multipart/:json (Jason) and keeps the
      # defaults. 1.20.4 still covers EEF-CVE-2026-120287 (empty multipart
      # headers vs :length).
      # 1.20.6: Plug.CSRFProtection.get_csrf_token_for/1 raises for URLs
      # browsers may resolve to a different host; Plug.Conn.Utils.params/1
      # handles escaped quotes; multipart part header names/values reject
      # line breaks. We call Phoenix.Controller.get_csrf_token/0 (not
      # get_csrf_token_for/1).
      # 1.21.0: EEF-CVE-2026-155471 (LOW / GHSA-98gh-x2cw-f3v8)
      # Plug.Upload temp dirs are owner-checked (mode 0700). JSON and
      # in-memory multipart :length default 8MB → 1MB. Uploaded files
      # are limited by :file_length (default 8MB). Query Console keeps
      # those defaults. Do not ignore this advisory. Phoenix still lists
      # plug ~> 1.14, so pin the patched floor.
      {:plug, "~> 1.21.0", override: true},
      # 2.2.1: ArgumentError on wrong-typed Plug.Crypto args no longer puts
      # the secret key base in the stacktrace (EEF-CVE-2026-105963 /
      # GHSA-ffw9-w85g-f2vh). Public sign/verify/encrypt/decrypt and
      # secure_compare APIs are unchanged. Phoenix/Plug still list ~> 2.2,
      # so pin the patched floor.
      {:plug_crypto, "~> 2.2.1", override: true},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      # 3.14.3: EEF-CVE-2026-118391 (HIGH / GHSA-cxjx-vmm2-qr8r) — do not
      # cache queries with interpolated JSON paths, splice/1, or constant/1
      # (each distinct value used to create a new query-cache entry and
      # prepared statement). Also include join prefixes and hints in the
      # cache key, and keep interpolated true filters that a later
      # or_where depends on. We do not interpolate JSON paths or splice/1
      # in app code; AnalyticsRepo.query/3 runs raw SQL. lotus lists
      # ecto ~> 3.10, phoenix_ecto ~> 3.5, and ecto_sql ~> 3.14.0 (which
      # still allows 3.14.2), so pin the patched floor.
      {:ecto, "~> 3.15"},
      # 0.23.1: Hex retired 0.23.0 (SCRAM authentication). Rejects
      # iteration counts below 1 (Postgres can store i=0 and the client
      # looped forever in PBKDF2) and uses :crypto.pbkdf2_hmac/5.
      # CVE-2026-151446: channel_binding: :require waits for a verified
      # SCRAM-SHA-256-PLUS SASLFinal before accepting AuthenticationOk.
      # 0.22.4 still covers EEF-CVE-2026-66838 (stream/4 comment
      # breakout). We use Postgrex.query/start_link and
      # AnalyticsRepo.query, not stream/4, :comment, or
      # channel_binding: :require. Public query APIs and BinaryExtension
      # are unchanged. Pin the patched floor. Do not ignore this
      # advisory.
      {:postgrex, "~> 0.23.1"},
      # EEF-CVE-2026-133555 (HIGH / GHSA-gmmq-fw75-wq46): db_connection
      # 2.10.2 accepted MFArgs in Enumerable protocol implementations, so
      # a forged DBConnection.Stream / PrepareStream could execute an
      # arbitrary MFA via the :log option. 2.10.3 normalizes :log in
      # stream/4 and prepare_stream/4 and no longer apply/3s MFArgs from
      # protocol reduce. Also: :configure may return {:error, exception},
      # stale ownership deadlines are ignored, checkouts after deadline
      # are rejected, and user options are wrapped so they do not leak to
      # logs. We reach db_connection through Ecto SQL / Postgrex
      # (QueryConsole.Repo, AnalyticsRepo.query/3). We match
      # DBConnection.ConnectionError in Release and the runner, and
      # DBConnection.EncodeError in Postgrex.ULID. We do not call
      # DBConnection.stream/4, pass :log MFArgs, or decode untrusted
      # binary_to_term. ecto_sql and postgrex list db_connection ~> 2.9
      # (still allows 2.10.2), so pin the patched floor. Do not ignore
      # this CVE.
      {:db_connection, "~> 2.10.3", override: true},
      # GHSA-6c27-994x-c52f / CVE-2026-97853: Decimal < 3.1.2 (DoS via
      # unbounded Decimal.round/3 places).
      # GHSA-qmqp-j3wm-3563 / CVE-2026-137152: Decimal 3.2.0 only (DoS via
      # Decimal.parse/1 SystemLimitError on a long run of fraction zeros).
      # 3.2.1 includes those fixes plus faster arithmetic. Query Console
      # serializes Postgrex numeric cells with Decimal.to_string/1
      # (unchanged in 3.2.1). We do not call round/3, compare NaN, or
      # pass a custom Context. ecto and postgrex still list ~> 3.0, so
      # pin the patched floor. Do not ignore this advisory.
      {:decimal, "~> 3.2.1", override: true},
      # 4.4.0: attributes_escape/1 rejects binary attribute names that
      # contain whitespace, quotes, `>`, `/`, `=`, control chars, or DEL
      # (EEF-CVE-2026-117645 MEDIUM). Atom keys stay dasherized without
      # that check. Also adds json_escape/1 (unused). Form APIs we use
      # (FormField, normalize_value/2, options_for_select/2) are unchanged.
      # We import Phoenix.HTML and spread `{@rest}` from LiveView global
      # attrs (compile-time names); we do not pass user-controlled
      # attribute names to attributes_escape/1. Pin the patched floor.
      {:phoenix_html, "~> 4.4.0"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      # 1.2.16: EEF-CVE-2026-144442 (MEDIUM / GHSA-j3px-pm98-mpw3).
      # dynamic_tag/1 used to accept a tag name when html_escape/1 left
      # it unchanged, so space / tab / `/` / `=` injected attributes
      # (onerror). Tag names must now start with an ASCII letter and
      # cannot contain whitespace, controls, or "'<>&/= . Query Console
      # does not call dynamic_tag (header/1 uses a literal <h1>). Pin
      # the patched floor. Do not ignore this CVE.
      # 1.2.15 is 1.2.14 plus generated client TS decls (same Elixir/JS).
      # 1.2.14: EEF-CVE-2026-126334 (MEDIUM / GHSA-v4p7-3pm2-wq6c). A
      # router-mounted LiveView joined without `"url"`/`"redirect"` used
      # to skip its live_session on_mount hooks. Lotus dashboard mounts
      # via live_session (QueryConsoleWeb.LotusMount). Includes the
      # 1.2.9 / 1.1.33 fix for EEF-CVE-2026-64941 (LOW /
      # GHSA-36m4-rm57-3prf), which rejects ASCII tab, LF, CR, and
      # encoded tab (`/%09`) in LiveView redirect / push_navigate /
      # push_patch `:to` paths so `/\t/evil.com` cannot become a
      # scheme-relative open redirect. lotus_web 1.4 allows LiveView
      # >= 1.1 and < 1.3. We only pass compile-time `~p` paths
      # (`/auth/ysc`, `/workbooks/:id`); we do not forward user input
      # to `redirect/2`.
      {:phoenix_live_view, "~> 1.2.16"},
      # 0.1.17: optional system Lexbor (`LAZY_HTML_SYSTEM_LEXBOR=true`,
      # unused), Lexbor v3.0.1, remaining unbounded tree ops on dirty
      # CPU schedulers, smaller inspect/2. 0.1.16: query/2 and filter/2
      # raise ArgumentError on invalid CSS (Lexbor null selector list
      # after discarded :has/:is/:where) instead of crashing. 0.1.15:
      # to_tree/2 copies text/comment binaries so the result does not
      # retain the whole document. Public query APIs are unchanged.
      # extras: none (fine 0.2.0, elixir_make 0.10.1). We use lazy_html
      # only in tests via LiveViewTest (from_fragment/from_document
      # without limits). 0.1.14 parse-limit options remain. 0.1.13:
      # EEF-CVE-2026-92106 (LOW) escapes <style>/<script> text inside
      # SVG and MathML on to_html/2. phoenix_live_view lists it
      # optional ~> 0.1.0; pin the patched floor.
      {:lazy_html, "~> 0.1.17", only: :test},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.3", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      # 1.2.0: tags may be a 1-arity function (supersedes tag_values in docs).
      # tag_values is still supported and emits no deprecation warning. We keep
      # list tags ([:route], [:event]) because QueryConsoleWeb.Telemetry is
      # Phoenix-generated LiveDashboard-style metrics. We do not pass
      # tag_values or a tags function. ConsoleReporter is commented out.
      {:telemetry_metrics, "~> 1.2"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      # 0.3.0: optional :resource_types (defaults [:a, :aaaa], also :srv).
      # Fly 6PN uses AAAA on ${FLY_APP_NAME}.internal; we do not pass :srv.
      # 0.3.1: look up the hostname of a `{basename, query}` tuple instead
      # of passing the tuple to Resolver.lookup/2 (FunctionClauseError on
      # the real resolver). We pass a string query (`DNS_CLUSTER_QUERY`)
      # or `:ignore`, not a tuple, so the fix is unused. Public APIs
      # unchanged.
      {:dns_cluster, "~> 0.3.1"},
      # 1.12.5: EEF-CVE-2026-74836 (HIGH) bounds/cancels HTTP/2 sends blocked on
      # the connection window; EEF-CVE-2026-75484 (MEDIUM) rejects HTTP/2 header
      # values with CR/LF/NUL.
      # 1.13.0/1.13.1: EEF-CVE-2026-105659 (HIGH) bounds HTTP/2 blocked sends by
      # progress so a WINDOW_UPDATE trickle cannot reset the 15s deadline;
      # EEF-CVE-2026-105660 (MEDIUM) validates HTTP/1 absolute-form and
      # authority-form request-target hosts with the same grammar as Host.
      # 1.13.1 reverts the 1.13.0 stale-conn check that broke Phoenix
      # Plug.Parsers error rendering. Requires Thousand Island 1.6 (peername
      # at accept).
      # 1.14.0: HTTP/2 receive-window enforcement (EEF-CVE-2026-108525),
      # cookie/HPACK header-list limits (EEF-CVE-2026-109584), SETTINGS
      # quadratic work (EEF-CVE-2026-108529), HPACK encoder table cap
      # (EEF-CVE-2026-110499), stream-error rollback (EEF-CVE-2026-111103),
      # HTTP/2 body-read deadline (EEF-CVE-2026-115269), HTTP/1 tiny-chunk
      # coalescing (EEF-CVE-2026-111101), chunk-extension smuggling
      # (EEF-CVE-2026-114216), content-length/port quadratic parse
      # (EEF-CVE-2026-113436), WebSocket 1-byte continuations
      # (EEF-CVE-2026-114213), WebSocket frames after close
      # (EEF-CVE-2026-110314). Defaults: max_concurrent_streams 500,
      # max_header_list_size 262144. HTTP/2 read_body may return more
      # than :length (up to the stream window).
      # 1.14.1: collect HTTP/2 request bodies into one binary so 1-byte
      # DATA frames cannot amplify stream-process memory
      # (EEF-CVE-2026-116078 HIGH / GHSA-pxjf-g536-7r93). Also strip
      # connection-specific HTTP/2 response headers, reject host vs
      # :authority mismatch, close HTTP/1 after 2xx CONNECT, trim HTTP/1
      # header trailing whitespace, and parse Accept-Encoding q-values
      # with the RFC 9110 grammar.
      # 1.15.0: hibernate idle connections after 15s (override via
      # thousand_island_options genserver_options hibernate_after);
      # skip compression under 300 bytes or for already-compressed
      # content types (compress_threshold / incompressible_content_types);
      # resolve common Accept-Encoding values without parsing; flatten
      # HTTP/2 response iolists; validate_utf8 aliases validate_text_frames.
      # HTTP/2 CONNECT with only :method/:authority is passed to the plug
      # (reject :scheme/:path, RFC 9113 §8.5); out-of-order stream ids
      # close with PROTOCOL_ERROR; invalid :method/:path is a stream
      # PROTOCOL_ERROR. Bandit error responses include Date. HTTP/2
      # trailer logs are a count, not contents (GHSA-j9wq-h5xx-5qx5).
      # We use Bandit.PhoenixAdapter (bandit_pid/1 for idle shutdown)
      # and do not set http_options, http_2_options, websocket_options,
      # or thousand_island_options, or call Plug.Conn.read_body ourselves.
      # Public adapter APIs are unchanged.
      {:bandit, "~> 1.16.0"},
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
      # covers EEF-CVE-2026-91043 / 92103 / 94194. We reach mint through
      # Finch and Req (SSO token POST). Finch still lists mint ~> 1.8, so
      # pin the patched floor. Do not ignore these advisories.
      {:mint, "~> 1.12.0", override: true},
      # 1.1.1: CVE-2026-144493 (MEDIUM / GHSA-w8f2-6855-r9xf) copies
      # decoded string literals before adding them to the HPACK dynamic
      # table, so table entries no longer keep the header block / socket
      # read alive. CVE-2026-129527 (MEDIUM / GHSA-7989-xcgc-c464)
      # encodes :never_store headers as never-indexed literals that
      # reference only the static table. CVE-2026-139970 (MEDIUM /
      # GHSA-q77q-96f5-6mh9) HPAX.resize/2 no longer grows an encoding
      # table past the max_table_size given to HPAX.new/2. mint and
      # bandit list hpax ~> 1.1; we do not call HPAX. Pin the patched
      # floor. Do not ignore these advisories.
      {:hpax, "~> 1.1.1", override: true},
      # 0.24.0: close HTTP/1 connections after request/response errors
      # before returning them to the pool (stale Mint 1.11 refs after
      # receive timeouts). Also HTTP QUERY method, pool_timeout wait for
      # dynamic HTTP/2 pools, async TLS shutdown. We reach Finch only
      # through Req.post/2 (SSO token exchange); Req starts the Req.Finch
      # pool. We do not use :query, start_pool/3, or SSLKEYLOGFILE. No
      # documented 0.23→0.24 breaking changes. Req lists finch ~> 0.21,
      # so pin the floor as a direct dep like the main app.
      {:finch, "~> 0.25.0"},
      # 0.7.5: put_aws_sigv4 drops generated Authorization / x-amz-* headers
      # before re-signing a retry; 303 See Other becomes GET except HEAD.
      # We only call Req.post/2 with json: for SSO token exchange — no
      # :params, :path_params, :form_multipart, or :aws_sigv4. Token
      # exchange expects 200 (no 303 follow). Pin the patched floor.
      {:req, "~> 0.7.5"},
      # 0.29.0: ECMA-262 regex translation, 64 MiB match memory cap, and
      # bounded_match?/2 now takes compile_bounded_regex/1's
      # {regex, depth_limit} tuple (not %Regex{}). Breaking for custom
      # normalizers and RegexExt callers. We do not call JSV or RegexExt
      # in app code; ReqLLM.Schema.validate/2 uses JSV.build!/1 +
      # JSV.validate/2 for JSON-schema tool args.
      # 0.26.2: EEF-CVE-2026-117680 (LOW) treats regex match-budget exhaustion
      # as an indeterminate result instead of a non-match, so
      # patternProperties cannot skip their subschema and `not`/`pattern`
      # deny-lists cannot invert a false miss. Validation returns
      # JSV.ValidationError with kind :indeterminate_pattern. minLength /
      # maxLength count Unicode code points (spec), not grapheme clusters.
      # req_llm lists jsv ~> 0.11, so pin the patched floor.
      {:jsv, "~> 0.29.0", override: true},
      {:lotus, "~> 2.0"},
      {:lotus_web, "~> 2.0"},
      # Lotus 2.0 made req_llm optional. Query Console enables the Lotus AI
      # assistant (OPENROUTER_API_KEY), so it must be a direct dep. Also pulls
      # in llm_db, which config/runtime.exs configures.
      # 1.33.0: Google request-cache option, OpenAI GPT-6.3 Astra persistent
      # reasoning, catalog-gateway transcription, Bedrock base_url /
      # bedrock-runtime compatible APIs, Vertex embedContent multimodal.
      # Requires llm_db >= 2026.12.2 (lock 2026.11.6 → 2026.12.3) and mint
      # >= 1.12.1 (lock 1.12.2). extras: zoi 0.19.0 → 0.20.1
      # (req_llm allows ~> 0.19 or ~> 0.20; no Breaking heading),
      # msgpax 2.4.0 (new llm_db dep for the MessagePack CDB catalog).
      # mix precommit unlocked unused toml (llm_db no longer lists it).
      # No Breaking heading. We do not call ReqLLM in app code — Lotus
      # uses it for OpenRouter HTTP. We do not use Google/OpenAI/Bedrock/
      # Vertex/transcription APIs, start_responses_session, or Realtime
      # WebSockets. Public Lotus APIs unchanged.
      {:req_llm, "~> 1.33.0"},
      {:cachex, "~> 4.0"},
      {:pg_query_ex, "~> 0.10.0"},
      # pg_query_ex 0.10.0 ships protox-generated modules that check the
      # generator version at compile time; protox 2.1.0 fails with "Mismatch
      # detected between the protox generated code and the runtime". Stay on
      # 2.0.x until pg_query_ex regenerates against a newer protox.
      {:protox, "~> 2.0.9", override: true},
      {:ecto_ulid, "~> 0.3"}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      test: [
        "ecto.create --quiet",
        "ecto.migrate --quiet --repo QueryConsole.Repo",
        "test"
      ],
      "ecto.setup": [
        "ecto.create",
        "ecto.migrate --repo QueryConsole.Repo",
        "run priv/repo/seeds.exs"
      ],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      "assets.setup": [
        "tailwind.install --if-missing",
        "esbuild.install --if-missing"
      ],
      "assets.build": ["tailwind query_console", "esbuild query_console"],
      "assets.deploy": [
        "tailwind query_console --minify",
        "esbuild query_console --minify",
        "phx.digest"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "test"
      ]
    ]
  end
end
