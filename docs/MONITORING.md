# Monitoring and Alerting

Where to look when something is wrong, and what runs on its own to catch problems.

| Channel   | Used for                                                   | Docs                                   |
| --------- | ---------------------------------------------------------- | -------------------------------------- |
| Sentry    | Exceptions (server and browser), `Ysc.Logging.error/2`     | below, [LOGGING.md](LOGGING.md)        |
| Discord   | Financial / reconciliation / webhook alerts and reports    | [DISCORD_ALERTS.md](DISCORD_ALERTS.md) |
| Telemetry | Latency, traffic, errors, memory (`lib/ysc_web/telemetry.ex`) | below                               |
| Grafana   | Membership application funnel and stuck applicants         | [below](#membership-applications)      |

## Scheduled health checks

All are Oban cron jobs in `config/config.exs`; each can also be run on demand from a console.

| Time (UTC) | Worker                                   | Checks                                                     | Docs                                   |
| ---------- | ---------------------------------------- | ---------------------------------------------------------- | -------------------------------------- |
| 00:00      | `Ysc.Ledgers.BalanceCheckWorker`         | Ledger debits = credits; logs imbalanced accounts (no Discord) | [RECONCILIATION_SYSTEM.md](RECONCILIATION_SYSTEM.md) |
| 01:00      | `Ysc.Ledgers.ReconciliationWorker`       | Payments, refunds, entities and payouts vs. ledger         | [RECONCILIATION_SYSTEM.md](RECONCILIATION_SYSTEM.md) |
| 02:00      | `Ysc.Stripe.WebhookReconciliationWorker` | Last 24h of Stripe events vs. `webhook_events`             | [STRIPE_WEBHOOKS.md](STRIPE_WEBHOOKS.md) |
| 03:00      | `YscWeb.Workers.WebhookRetryWorker`      | Retries pending / failed / stuck webhooks                  | [STRIPE_WEBHOOKS.md](STRIPE_WEBHOOKS.md) |
| 03:00      | `YscWeb.Workers.QuickbooksSyncRetryWorker` | Re-enqueues unsynced payments, refunds, payouts          | [QUICKBOOKS.md](QUICKBOOKS.md)         |

## Sentry

Sentry is loaded as a separate script (`/assets/sentry.min.js`) **before** the app bundle in `root.html.heex` and `admin_root.html.heex`. It is copied from `assets/vendor/bundle.tracing.replay.min.js` by `mix copy_vendor_assets`, which runs as part of `mix assets.build` / `mix assets.deploy`. It must not be `import`ed from `app.js`: the bundle is an IIFE that assigns `window.Sentry`, and esbuild leaves `window.Sentry` undefined (symptom: `Cannot read properties of undefined (reading 'init')`).

**User context.** The root layouts expose `window.currentUser = {id, email, role, state}` (or `null` when anonymous) and `app.js` calls `Sentry.setUser` from it once Sentry has initialised, so errors are tagged with the affected member. It is set on full page loads only; a login or logout is a full navigation, so no extra wiring is needed. Only those four fields are sent. To verify: log in, check `window.currentUser` in the console, trigger an error and confirm the Sentry event carries the user.

Server-side errors reach Sentry through `Ysc.Logging.error/2` (never use `Logger` directly); see [LOGGING.md](LOGGING.md). Passkey failures are tagged `component:passkey_auth`; see [AUTHENTICATION.md](AUTHENTICATION.md).

## Telemetry guardrails

Defined in `lib/ysc_web/telemetry.ex` and the basis for alerts:

| Signal     | Metric                                                         | Alert when                    |
| ---------- | -------------------------------------------------------------- | ----------------------------- |
| Latency    | `phoenix.live_view.mount.stop.duration`                        | p95 > 200 ms                  |
| Traffic    | `phoenix.endpoint.stop.duration`, `phoenix.endpoint.stop` (by status) | spike in 4xx/5xx       |
| Errors     | `phoenix.error_rendered`                                       | any non-zero count            |
| Saturation | `vm.memory.total`, `vm.memory.processes`, `vm.memory.processes_used` | > 80% of RAM (OOM risk) |

Memory in LiveView processes is the main scaling risk. Follow the LiveView performance rules in [AGENTS.md](../AGENTS.md) (streams for collections, `temporary_assigns`, `assign_async`, minimal assigns, `consume_uploaded_entry` promptly). For slow queries see [QUERY_OPTIMIZATION_GUIDE.md](QUERY_OPTIMIZATION_GUIDE.md) and [QUERY_EXPLAIN_CI.md](QUERY_EXPLAIN_CI.md).

## Membership applications

The application form (`YscWeb.UserRegistrationLive`) gets about one submission a day, so a broken form can go unnoticed for days. In December 2026 a family applicant tried three times before we found that a browser-validated field on a hidden wizard step was cancelling her submit with no message. These signals are there to catch the next one.

**Stuck applicants (Sentry).** When a session fails a submit, clicks a disabled Next / Submit button, or fills in the whole form (Submit enabled), the form schedules `YscWeb.Workers.StuckApplicantCheckWorker` for 30 minutes later. If no account with the applicant's email was created since the session started, it reports *"Membership applicant may be stuck"* to Sentry (tag `feature:membership_application`, `state` = `failed_submit` / `blocked` / `ready`), with their email, last step and the fields that were rejected, so the board can reach out. One check per session, after its last problem.

**Browser-side failures (Sentry).** The `MembershipApplicationForm` hook (`assets/js/membership_application_form.js`) reports what never reaches the server, tagged `component:membership_application`: `submit_while_disconnected` (Submit clicked while the LiveView socket was down) and `native_validation_blocked` (the browser cancelled the submit; shouldn't happen, the form sets `novalidate`).

**Funnel metrics (Prometheus / Grafana).** Emitted by `YscWeb.MembershipApplicationTelemetry`, exported by `Ysc.PromEx`. Import `etc/grafana/ysc-membership-applications.json` into Fly's Grafana (it asks for the Prometheus data source).

| Metric (`ysc_membership_application_…`) | Tags | Read it as |
| --------------------------------------- | ---- | ---------- |
| `started_total`                         | `remount`, `via_invite` | Form sessions; `remount="true"` is a reconnect, not a new visitor |
| `step_reached_total`                    | `step` (0 eligibility, 1 about you, 2 questions) | Funnel: first visit to each step per session |
| `submitted_total`, `submit_duration_milliseconds` | `outcome` (`created`, `invalid`, `email_taken`, `rate_limited`), `membership_type`, `attempt` | Submits reaching the server |
| `field_rejected_total`                  | `step`, `field`, `source` (`save`, `blocked_click`) | Which fields stop people. **`step="unmapped"` is an error the form shows on no step: always a bug** |
| `abandoned_total`                       | `last_step`, `state`, `reason`, `submit_failures` | Forms closed without an application. Includes network drops that recover, so read it as a rate |
| `stuck_check_total`                     | `outcome` (`resolved`, `stuck`), `state` | Results of the 30-minute check |

Worth alerting on: any `stuck_check_total{outcome="stuck"}` or `field_rejected_total{step="unmapped"}` increase, and `submitted_total{outcome="created"}` flat for a week while `step_reached_total{step="2"}` is not.
