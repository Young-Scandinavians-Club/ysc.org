defmodule Ysc.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  require Ysc.Logging

  # Resolved at compile time; Mix is not available in releases.
  @env Mix.env()

  @dialyzer {:nowarn_function, start: 2}

  @impl true
  def start(_type, _args) do
    # Ensures Stripe uses Req even if an older release omitted http_module in config.
    Application.put_env(:stripity_stripe, :http_module, Ysc.Stripe.HttpClient)
    Application.put_env(:stripity_stripe, :use_connection_pool, false)
    Ysc.Stripe.DonationPaymentLink.validate_configured_links!()

    # Req 0.6+ disables automatic gzip/brotli/zstd decompression by default; keep prior
    # behavior for external API and asset downloads (Google, GitHub, SNS certs, etc.).
    Req.default_options(compressed: true)

    :logger.add_handler(:ysc_sentry_handler, Sentry.LoggerHandler, %{
      filters: [
        discard_chromic_pdf_protocol_timeouts:
          {&Ysc.SentryLoggerFilter.discard_chromic_pdf_protocol_timeout/2, []},
        discard_locus_rate_limits:
          {&Ysc.SentryLoggerFilter.discard_locus_rate_limit/2, []}
      ],
      config: %{
        # Explicit allowlist only — do not forward newly added Logger options
        # automatically. Keep scrubbed diagnostic identifiers used at error sites
        # (DB ids and enum-ish codes — never free-form payloads or response bodies).
        capture_metadata: [
          :user_id,
          :reason,
          :collection_id,
          :google_photos_operation,
          :google_photos_status,
          :google_photos_error
        ],
        # Most call sites use Ysc.Logging.error/2 without an :error struct; still report
        # those Logger.error lines to Sentry (crashes were already captured by default).
        capture_log_messages: true,
        capture_level: :error
      }
    })

    maybe_start_geo_ip_loader()

    # Add shutdown task for sandbox environment only
    base_children =
      [
        # Start the Vault for encryption
        Ysc.Vault,
        # Start the Telemetry supervisor
        YscWeb.Telemetry,
        # Start the Ecto repository
        Ysc.Repo,
        # Start the PubSub system
        {Phoenix.PubSub, name: Ysc.PubSub},
        # Tracks which admins are currently viewing/editing which resource
        YscWeb.Presence,
        # Start DNS cluster to cluster the app
        {DNSCluster,
         query: Application.get_env(:ysc, :dns_cluster_query) || :ignore},
        # Start Finch
        {Finch, name: Ysc.Finch},
        # Start cache
        {Cachex, name: :ysc_cache},
        # Replicate Ysc.DistributedCache writes to this node's local cache
        Ysc.DistributedCache.Sync,
        # Warm site settings cache on boot (avoids cold DB hits on public pages)
        {Ysc.Settings, []},
        # Auth rate limiting (credential stuffing protection)
        {Ysc.AuthRateLimit, [clean_period: :timer.minutes(1)]},
        {Ysc.LoginCodeRateLimit, [clean_period: :timer.minutes(10)]},
        # Newsletter rate limiting (bot protection)
        {Ysc.NewsletterRateLimit, [clean_period: :timer.minutes(1)]},
        # Membership application submits (bot protection)
        {Ysc.RegistrationRateLimit, [clean_period: :timer.minutes(1)]},
        # QR scan rate limiting (brute-force protection)
        {Ysc.ScanRateLimit, [clean_period: :timer.minutes(1)]},
        # Email verification code brute-force protection (account setup)
        {Ysc.EmailVerificationRateLimit, [clean_period: :timer.minutes(1)]},
        # Kiosk `/api/v1/mobile` JSON API (per-IP abuse / scraping)
        {Ysc.MobileAPIRateLimit, [clean_period: :timer.minutes(1)]},
        # FlowRoute webhook routes (token brute-force protection)
        {Ysc.FlowrouteWebhookRateLimit, [clean_period: :timer.minutes(1)]},
        {Ysc.PrintfulWebhookRateLimit, [clean_period: :timer.minutes(1)]},
        # Public `/up/dbs` health check (runs a Repo query per request)
        {Ysc.HealthCheckRateLimit, [clean_period: :timer.minutes(1)]},
        # Admin help LLM (guide finder + step clarifier)
        {Ysc.AdminHelpRateLimit, [clean_period: :timer.minutes(1)]},
        # Start Apple Wallet certificate manager
        Ysc.AppleWallet.CertManager,
        # Start Google Wallet credentials manager
        Ysc.GoogleWallet.Credentials,
        # Google Photos OAuth token cache
        Ysc.GooglePhotos.TokenStore,
        # Task supervisor for fire-and-forget async work (e.g. OAuth avatar sync)
        {Task.Supervisor, name: Ysc.TaskSupervisor}
      ] ++
        chromic_pdf_children() ++
        [
          # Start the Endpoint (http/https)
          YscWeb.Endpoint,
          # Start a worker by calling: Ysc.Worker.start_link(arg)
          # {Ysc.Worker, arg}
          {Oban, Application.fetch_env!(:ysc, Oban)}
        ]

    # Start Goth (Google OAuth2 token server) only when Google Wallet is configured
    base_children =
      base_children ++ Ysc.GoogleWallet.Credentials.goth_child_spec()

    # PromEx periodically polls metrics (including DB-backed plugins). In tests, this can
    # generate noisy ownership errors due to the SQL sandbox.
    base_children =
      if @env == :test do
        base_children
      else
        base_children ++ [Ysc.PromEx]
      end

    children =
      base_children ++
        if sandbox_environment?() do
          [{Task, fn -> shutdown_when_inactive(:timer.minutes(10)) end}]
        else
          []
        end

    # Newsletter disposable-domain checks use a named public ETS table. Load it
    # before accepting HTTP traffic: the supervision tree includes Endpoint, so
    # starting the supervisor first would allow requests that hit
    # `EmailValidator.validate_email/1` to crash with ArgumentError from
    # `:ets.lookup/2` while the table is still missing.
    Ysc.Newsletter.EmailValidator.init_ets_table()

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Ysc.Supervisor]

    supervisor =
      case Supervisor.start_link(children, opts) do
        {:ok, sup} ->
          sup

        {:error, reason} ->
          raise "failed to start Ysc.Supervisor: #{inspect(reason)}"
      end

    # Start the outage scraper scheduler
    Ysc.PropertyOutages.Scheduler.start_scheduler()

    # Start the expense report QuickBooks sync scheduler
    Ysc.ExpenseReports.Scheduler.start_scheduler()

    # Start the ticket timeout scheduler
    Ysc.Tickets.Scheduler.start_scheduler()

    if @env != :test do
      Ysc.GooglePhotos.maybe_seed_from_env()
    end

    {:ok, supervisor}
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    YscWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # Check if we're running in the sandbox environment
  defp sandbox_environment? do
    System.get_env("ENVIRONMENT", "development") |> String.downcase() ==
      "sandbox"
  end

  defp chromic_pdf_children do
    if Application.get_env(:ysc, :chromic_pdf_enabled, true) do
      [{ChromicPDF, Application.get_env(:ysc, ChromicPDF, [])}]
    else
      []
    end
  end

  defp maybe_start_geo_ip_loader do
    if Ysc.Env.deployed?() and Code.ensure_loaded?(:locus) do
      # GeoLite2-City is published weekly by CI into the shared app-resources
      # bucket. Machines only load from S3 (never MaxMind) so cold starts and
      # multi-machine fleets cannot burn the MaxMind daily download quota.
      #
      # Failures here must never prevent the app from booting: lookups already
      # degrade to %{} when the database is unavailable.
      case :locus.start_loader(
             :city,
             {:custom_fetcher, Ysc.GeoIP.DatabaseFetcher, []},
             update_period: :timer.hours(24),
             error_retries: {:backoff, :timer.hours(6)}
           ) do
        :ok ->
          :ok

        {:error, reason} ->
          Ysc.Logging.warning(
            "GeoIP loader failed to start; continuing without geolocation",
            extra: %{reason: inspect(reason)}
          )

          :ok
      end
    end
  rescue
    error ->
      Ysc.Logging.warning(
        "GeoIP loader raised during start; continuing without geolocation",
        extra: %{error: Exception.message(error)}
      )

      :ok
  end

  # Shuts down the application if no active HTTP connections are found.
  # This supports "scale to 0" on fly.io for the sandbox environment.
  defp shutdown_when_inactive(every_ms) do
    Process.sleep(every_ms)

    if :ranch.procs(YscWeb.Endpoint.HTTP, :connections) == [] do
      System.stop(0)
    else
      shutdown_when_inactive(every_ms)
    end
  end
end
