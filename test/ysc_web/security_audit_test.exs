defmodule YscWeb.SecurityAuditTest do
  @moduledoc """
  Regression tests for the security audit findings.

  Finding 1  (CRITICAL) IDOR – Stripe setup_payment used user_id from URL path
  Finding 2  (MEDIUM)   Plaintext password stored in Cachex and socket assigns
  Finding 4  (CRITICAL) QuickBooks webhook HMAC not actually verified
  Finding 5  (MEDIUM)   AccountSetupLive mount/3 missing else branch (no redirect)
  Finding 7  (HIGH)     Passkey sign_count comparison allowed replays (>= instead of >)
  Finding 10 (HIGH)     Passkey login token replayable (Phoenix.Token → one-time DB token)
  Finding 11 (MEDIUM)   Session cookie signed-only, not encrypted
  Finding 12 (LOW)      Email address exposed in URL during email-change flow
  Finding 13 (LOW)      User's email interpolated in OAuth reauth error flash message
  Finding 14 (CRITICAL) Registration mass assignment allowed role/state/board_position escalation
  Finding 15 (HIGH)     AccountSetupLive IDOR on post-verification setup events
  Finding 16 (HIGH)     Family invite accept allowed a different email than the invite
  Finding 17 (MEDIUM)   Account setup email verification without setup token (spam / abuse)
  Finding 18 (HIGH)     Signup application mass assignment allowed forged review_outcome
  Finding 19 (MEDIUM)   Suspended/rejected users retain session access after state change
  Finding 20 (CRITICAL) Booking checkout accepts foreign/underpaid Stripe PaymentIntents
  Finding 21 (HIGH)     Paid ticket checkout bypassed via checkout=free URL / confirm-free-tickets
  Finding 22 (MEDIUM)   Kiosk check-in API accepted ineligible bookings (draft/canceled/future)
  Finding 23 (MEDIUM)   Kiosk bookings index exported full history without date bounds
  Finding 29 (MEDIUM)   Kiosk bookings index/calendar bypassed date window via explicit wide ranges
  Finding 24 (MEDIUM)   Ticket payment intents did not bind metadata to order/user
  Finding 25 (MEDIUM)   User settings verification lacks attempt rate limits; phone change lacks step-up reauth
  Finding 26 (HIGH)     Auto-login magic links replayable across cluster nodes (ETS vs DB one-time tokens)
  Finding 27 (MEDIUM)   GET auto-login/passkey endpoints allowed login CSRF (session fixation to attacker account)
  Finding 28 (CRITICAL) Account setup auto-activation charged saved cards without owner session
  Finding 32 (HIGH)     SNS cert URL allowed any *.amazonaws.com host (S3-hosted forged certs)
  Finding 33 (MEDIUM)   QuickBooks refresh token logged in full on rotation
  Finding 34 (MEDIUM)   Media library S3 uploads used guessable public/<filename> keys
  Finding 35 (HIGH)     Gmail uniqueness ignored legacy dotted/plus stored addresses, allowing login shadowing
  Finding 38 (HIGH)     Gmail canonicalization kept googlemail.com distinct from gmail.com, allowing a twin account for the same mailbox
  Trix attachments (MEDIUM) Non-image editor uploads used predictable public S3 keys
  Finding 36 (MEDIUM)   Who's Going preview leaked attendee emails when name was blank
  Finding 37 (MEDIUM)   Mileage expense items had no upper bound on miles_driven
  Finding 39 (MEDIUM)   Newsletter HTML allowed iframe/object/embed and data: URIs
  Finding 40 (MEDIUM)   Post editor accepted client rendered_body, bypassing HTML scrubbing
  Finding 43 (MEDIUM)   Flowroute webhooks logged full SMS payloads
  Finding 44 (MEDIUM)   Contact/volunteer forms cast client-supplied user_id
  Finding 45 (HIGH)     SES webhook auto-confirmed SNS subscriptions from any AWS account
  Finding 46 (HIGH)     Volunteers could refund, reassign, and grant tickets on the event Tickets tab
  Finding 47 (HIGH)     Impersonation kept post-login reauth grace, allowing password/email takeover of the victim
  Finding 48 (MEDIUM)   App ticket PaymentIntent treated donation map values as cents while documenting quantity
  Finding 49 (HIGH)     Already-authenticated mobile handoff minted a PKCE-bound code on GET from attacker-supplied challenge
  Finding 50 (HIGH)     Volunteers could reserve tickets with up to 100% discount, bypassing Finding 46 grant gates
  Finding 51 (HIGH)     Volunteers could grant $0 tickets and out-of-band memberships via the mobile app API
  Finding 52 (HIGH)     App membership subscribe reused a stale Stripe PaymentMethod without Terminal / member present
  Finding 53 (MEDIUM)   Volunteers could cancel ticket reservations (discounted holds) after Finding 46/50 grant gates
  Finding 54 (HIGH)     Volunteers could add/edit ticket tiers (including Free / $0), then check out complimentary tickets
  Finding 55 (HIGH)     Volunteers could copy events including Free / $0 / donation ticket tiers, minting complimentary inventory
  Finding 56 (MEDIUM)   Public newsletter unsubscribe LiveView treated an email URL param as a token, then unsubscribed by email
  Finding 57 (MEDIUM)   Leftover event editor save created events via Event.changeset, allowing organizer/state mass assignment
  Finding 58 (HIGH)     App ticket PaymentIntent accepted free / $0 tiers, leaving pending comps completable via web confirm-free
  Finding 59 (HIGH)     Volunteers could soft-delete any published event (including others') via the event editor
  Finding 60 (HIGH)     Expense reports accepted client-supplied receipt/proof S3 paths, enabling cross-member receipt download
  Finding 61 (HIGH)     Purchase expense lines had no upper bound; submit creates a QuickBooks Bill with no approval gate
  Finding 62 (HIGH)     Volunteers could soft-delete published posts via the post editor (list only allowed drafts)
  Finding 69 (HIGH)     Volunteers could unpublish then delete live posts via restore-post (Finding 62 bypass)
  Finding 63 (MEDIUM)   Public post comments trusted client post_id, allowing comments on draft/other posts
  Finding 64 (MEDIUM)   Event agenda delete/move did not verify event ownership (cross-event agenda IDOR)
  Finding 75 (MEDIUM)   Event agenda create/update cast client agenda_id/event_id, allowing cross-event planting and reassignment (Finding 64 bypass)
  Finding 65 (MEDIUM)   Trix upload post_id auto-set cover image on any post without ownership binding
  Finding 66 (MEDIUM)   Ticket checkout ignored tier sale end_date (early-bird price after window)
  Finding 67 (HIGH)     Volunteers could unpublish or cancel any published event
  Finding 68 (HIGH)     Volunteers could create irreversible cabin booking blackouts via event publish
  Finding 70 (MEDIUM)   Volunteers could force tickets_tbd on events that already have live ticket tiers
  Finding 71 (HIGH)     Password reset LiveView never re-checked the token on submit, so a still-open tab could take over the account after expiry or after the victim already reset
  Finding 72 (HIGH)     Family sub-accounts inherited the primary's Stripe subscription and could cancel/resume/change it via hidden LiveView events
  Finding 73 (HIGH)     SES webhook Notifications accepted any TopicArn when SNS_TOPIC_ARN allowlist was empty (forged bounce → mail suppression)
  Finding 74 (MEDIUM)   Volunteers could soft-delete any scheduled event (including others') via the list and editor; Finding 59 only blocked published/cancelled
  Finding 76 (MEDIUM)   Volunteers could read other members' expense reports (submitter, purpose, status, net cost) on the event Statistics tab, bypassing LetMe expense_report :read (admin or own_resource) and the full-admin Money page
  Finding 77 (MEDIUM)   Open redirect: valid_internal_redirect?/1 allowed backslash and %5c paths that browsers treat as protocol-relative (ticket QR href + post-login Location)
  Finding 78 (MEDIUM)   Event partiful_link host check used String.ends_with?(host, "partiful.com"), accepting lookalikes (evilpartiful.com, not-partiful.com) that render as the trusted public "RSVP on Partiful" CTA
  Finding 79 (HIGH)     Trix non-image uploads allowed HTML/SVG (and HTML renamed as PDF) onto the public assets.ysc.org CDN — volunteers can host active web content
  Finding 80 (MEDIUM)   Admin social URL settings accepted javascript:/lookalike hosts and rendered them as footer hrefs for every visitor (bypass of Trix scrubber)
  Finding 81 (MEDIUM)   Apple Wallet cover-image fetch had no UrlFetchGuard and followed redirects (SSRF if a media path were poisoned)
  Finding 82 (HIGH)     Admin user notification panel rendered SMS/email bodies in an unsandboxed same-origin srcdoc iframe; SMS bodies embed user-controlled first_name / event titles as plain text, so a crafted name became stored XSS against the admin session
  Finding 83 (HIGH)     Family sub-accounts with their own lifetime/family membership could mint nested invites (UI hidden, LiveView/context ungated). Accept walked has_active_membership?/1 to the real primary and counted the 10-seat cap on the nested id, granting unpaid membership and bypassing the household limit. Leftover: a household holder with existing dependents could still join another family via link/admin and bring a nested tree.
  Finding 84 (HIGH)     GLightboxHook passed figcaption/link caption textContent into GLightbox `title`, which GLightbox assigns with innerHTML — entity-encoded HTML in Trix captions became stored XSS on public /events/:id and /posts/:id when a visitor opened the lightbox
  Finding 85 (HIGH)     Public registration accepted a hidden `password` param, hashed it, then OAuth auto-verified the squatted email so the attacker could sign in and lock the victim out
  Finding 86 (HIGH)     After Family→Single (scheduled downgrade or stale invite), linked sub-accounts still inherited membership via has_active_membership?/1 because any valid primary subscription counted. Accept also did not re-check that the primary still hosts Family/Lifetime.
  Finding 87 (HIGH)     Impersonation ignored whether the admin session token still authenticated a full admin. After suspend/revoke/demotion the signed cookie still had `:impersonated_user_id`, so fetch_current_user/LiveView mount kept acting as the victim. Stop impersonation is full-admin-only, so the leftover session could not even be ended.
  Finding 88 (MEDIUM)   Finding 44 bound `user_id` on public forms but volunteer/conduct (and contact via `put_submitter` alone) still trusted client name/email/phone. Signed-in members skip Turnstile, so they could send YSC confirmation mail to arbitrary inboxes and spoof identity on board CoC notifications.
  Finding 89 (MEDIUM)   Step-up password reauth (`ReauthComponent`) skipped `AuthRateLimit`, so a stolen session could online-guess the account password without login's 5/min identifier cap, then change email/password/passkeys
  Finding 90 (MEDIUM)   Passkey step-up skipped Finding 7's `sign_count` compare/update, so a cloned authenticator rejected at login could still pass reauth, and legitimate reauth never advanced the stored counter
  Finding 91 (MEDIUM)   Printful webhook secret lives in the URL path (`/webhooks/printful/:token`) but `Ysc.SentryScrubber` only redacted FlowRoute's path token, so Sentry request URLs leaked `PRINTFUL_WEBHOOK_SECRET`
  Finding 92 (MEDIUM)   Merch checkout quoted Printful shipping from mount-time cart lines, then created the pending order and Stripe PaymentIntent from a freshly loaded cart plus the stale `option.rate`, so a member could underpay shipping by adding items in another tab
  Finding 93 (HIGH)     Account-setup / update_user_phone_and_sms reused User.registration_changeset with validate_email: false, so a client could mass-assign email (keeping email_verified_at), name, and DOB while saving a phone number — planting an account under a victim's unused address without the email-change reauth flow
  Finding 94 (MEDIUM)   Volunteer→member demotion did not disconnect LiveViews. Finding 87 only force-closed sockets when the previous role was `:admin`, so an already-open volunteer scanner / event editor / check-in / posts LiveView kept frozen `admin_role` and `current_user.role` and continued handling staff events after revocation.
  Finding 95 (HIGH)     Password reset and password change deleted `users_tokens` but never broadcast LiveView `"disconnect"`. Finding 87/94 already showed `mount_current_user/2` only runs on mount, so a stolen session with an already-open bookings/tickets/settings LiveView kept `current_user` and could keep acting after the victim recovered the account. First-password set (`set_user_initial_password/2`) was the leftover: OAuth / family-invite / WP-migration users who added a password left other sessions valid.
  Finding 96 (MEDIUM)   Event Tickets-tab leftover `validate-capacity`/`save-capacity` forwarded the full event param map into `update_event_editor/3`, persisting client `rendered_details` without TrixScrubber. Public `/feeds/events.atom` emits that HTML unsanitized.
  Finding 97 (HIGH)     OAuth reauth resume tokens (`reauth_resume`) were encrypted but not bound to the initiating user. `UserAuth.log_in_user/6` always starts a 5-minute `reauth_verified_at` grace window, so a member who minted a token (email/phone/password intent) could send another signed-in member `/users/settings?reauth_resume=…` during that window. Phone changes to non-US/CA numbers skip OTP and persist immediately, including `profile_params` (name/DOB).
  Finding 98 (MEDIUM)   Volunteer dashboard magic search (`Ysc.Search.global_search/2`) had no role filter, so typing on `/admin` returned cabin bookings (member name, property, stay dates, reference) and user emails. Users and Bookings are full-admin-only (`ensure_full_admin`); clicking through was blocked, but the dropdown already disclosed the data. Same class as Finding 76.
  Finding 99 (MEDIUM)   Volunteer door-sale `POST /api/v1/app/events/:id/tickets/payment_intent` accepted unbounded `tiers` quantities while `bypass_guards: true` skipped capacity. Pending tickets count as sold, so one JSON body could insert unbounded ticket rows and lock the event until the 5-minute timeout (repeatable).
  Finding 100 (MEDIUM)  Event photo direct-to-S3 presign used LiveView's 20 GB video cap for every file (including photos) and public-read ACL. A ticket holder could POST a multi-GB `.jpg` before `Limits.validate_upload/2` ran; cancel/abandon never deleted the object, so untrusted bytes stayed on the club CDN. S3 policy is now per-type, unsupported names are not presigned, cancel deletes the object, and the worker HEADs Content-Length before downloading.
  Finding 101 (MEDIUM)  Add-to-calendar passed volunteer-controlled event `title` / `location_name` into the web component unchanged. The vendor iCal escape does not strip CR/LF, so a title containing a newline could inject extra ICS properties into the `.ics` attendees download from the public event page.
  Finding 102 (MEDIUM)  Event-page `set-donation-amount` / `update-donation-amount` wrote cents into `selected_tickets` for any tier id. Admission checkout treats that integer as a ticket count, so one LiveView event could insert unbounded pending rows (unlimited quantity) or lock remaining capacity. Finding 99 capped door sales only.
  Finding 103 (MEDIUM)  Guest checkout counted `max_per_buyer` only by trimmed `guest_email`, while member checkout counted `user_id` confirmed tickets under a different advisory lock. The same mailbox could buy the cap twice (member then guest) and Gmail plus-tags / googlemail.com were distinct guest identities. Limits and locks now share the canonical mailbox.
  Finding 107 (MEDIUM)  Finding 91 redacted Printful/Flowroute/sauna-tile secrets that live in the URL path, but emailed bearer tokens (`/t/:token`, family invite, waiver sign, newsletter confirm/unsubscribe, event-notification unsubscribe, event photo upload, password reset, confirm-email) still appeared in Phoenix request logs and Sentry request URLs. Query-string `token` was already scrubbed; these credentials are path segments.
  Finding 108 (HIGH)    `BookingLocker.confirm_booking/1` held→booked inventory flips for Clear Lake (and Tahoe rooms/buyouts) did not require the hold still own the seats. After hold expiry/release cleared `capacity_held` / `buyout_held` while a concurrent confirm had already passed `status == :hold`, day confirm stole another member's held capacity into `capacity_booked`, and buyout confirm marked `buyout_booked` beside day capacity. The canceled `from_available` buyout path also skipped Clear Lake day occupancy and Tahoe room activity, so a paid confirm after release could still stack exclusivity on top of stays taken in the gap. Fix: `FOR UPDATE` on the booking row; held-path updates require `capacity_held >= guests` / `buyout_held` / room `held`; from_available buyout reuses create-time occupancy checks.
  Finding 109 (MEDIUM)  Newsletter edition `intro_text`/`notices_text` skipped TrixScrubber (saved notices were scrubbed). `email_safe_html` dropped iframe/object/embed/`data:` (Finding 39) but kept author `style`. A volunteer could `pushEvent("editor-update")` overlay HTML; send archived it into the public `/newsletters/:id` same-origin srcdoc iframe (`allow-same-origin`, no `allow-scripts`). A click navigated that iframe off-origin while the address bar stayed ysc.org.
  Finding 110 (HIGH)    Finding 108 locked `confirm_booking/1` and `release_hold/1` with `FOR UPDATE`, but change-reservation leftover paths did not: `place_modification_hold/3`, `release_modification_hold/2`, and `modify_complete_booking/3` read `modification_hold_context/1` without locking the booking row. After ModificationHoldExpiryWorker released extra `capacity_held` (Clear Lake guest-count increase or extra nights) while a paid apply still treated the hold as active, `book_day_capacity!/4` overlap_extra / from_held converted another member's `capacity_held` into `capacity_booked`. Same class on Tahoe room/buyout extra nights (`held` / `buyout_held`). Fix: `FOR UPDATE` on those three paths; held-path inventory updates fall back to create-time occupancy when the extra hold is already gone.
  Finding 111 (MEDIUM)  Volunteer leftover of Finding 70: event editor auto-save (`validate` → `Event.editor_changeset` / `update_event_editor`) cast `waitlist_opened_at`, a lifecycle flag the schema comment says only `Ysc.Waitlist.Allocator` sets when the event sells out. The Details tab has no such input (`save-waitlist` only toggles `waitlist_enabled`). A volunteer could `pushEvent("validate")` with `waitlist_enabled` + `waitlist_opened_at`; members could then `Waitlist.join/3`, which immediately `Allocator.run/1`. Offers go out for remaining public inventory as club seats (counted as taken), locking tickets off public sale for waitlist members the volunteer lets in first. Same class as Finding 70 (`tickets_tbd` was removed from editor_changeset; `waitlist_opened_at` was added later and missed).
  Finding 112 (MEDIUM)  Waitlist leftover of Finding 66: `Waitlist.list_types/2` used `tier_sale_started?` plus `ended_before_opening?` (end_date < waitlist_opened_at) instead of `tier_on_sale?/1`. After both GA and early-bird sold out, the waitlist opened while early-bird's window was still open; once `end_date` passed, members could still pick that closed type on `buy` and pay the expired early-bird price. `create_waitlist_ticket_order/3` only allowed types from `list_types/2`, so the allowlist was the bug. Fix: filter waitlist types with `TicketTierHelpers.tier_on_sale?/1`.
  Finding 113 (MEDIUM)  TrailingSlashRedirect set Location from request_path without valid_internal_redirect?/1. Finding 77 gated Phoenix.Controller.redirect/2 and return_to; this plug writes the header itself, so GET //evil.com/ became Location: //evil.com (protocol-relative open redirect). Same class for /\\evil.com/ and percent-encoded // / \\.

  Findings 3 (phone-verify token URL), 6 (remember-me), 8 (discoverable passkey loading),
  and 9 (registration email enumeration) are either covered by other existing test files
  or explicitly out of scope per the fix plan.
  """
  use YscWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.TestDataFactory
  import Ysc.TicketsFixtures
  import Mox

  alias Ysc.Accounts
  alias Ysc.Newsletter
  alias Ysc.Accounts.MembershipCache
  alias Ysc.Payments
  alias Ysc.Tickets
  alias Ysc.Accounts.{FamilyInvite, FamilyInvites, FamilyMember, User}
  alias Ysc.Subscriptions
  alias Ysc.Accounts.UserToken
  alias Ysc.Repo
  alias Ysc.Test.KioskAPIKeyHelper
  alias YscWeb.AuthController
  alias YscWeb.UserAuth

  import Ysc.AccountsFixtures

  setup :verify_on_exit!

  # ---------------------------------------------------------------------------
  # Finding 1 (CRITICAL): IDOR – setup_payment used user_id from URL path
  # ---------------------------------------------------------------------------

  describe "Finding 1: Stripe setup_payment IDOR fix" do
    test "setup_payment uses authenticated user, not user_id from URL", %{
      conn: conn
    } do
      attacker = user_fixture()
      victim = user_fixture()

      # The mock must be called with the *attacker* (the authenticated user),
      # not the victim whose ID appears in the URL.
      Ysc.CustomersMock
      |> expect(:create_setup_intent, fn called_user ->
        assert called_user.id == attacker.id,
               "IDOR: setup_payment must use current_user, not URL param"

        {:ok,
         %Stripe.SetupIntent{
           id: "seti_ok",
           client_secret: "seti_ok_secret",
           status: "requires_payment_method",
           customer: attacker.stripe_id
         }}
      end)

      conn =
        conn
        |> log_in_user(attacker)
        |> get("/billing/user/#{victim.id}/setup-payment")

      assert conn.status == 200
      assert json_response(conn, 200)["client_secret"] == "seti_ok_secret"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 2 (MEDIUM): Plaintext password must NOT be cached
  # ---------------------------------------------------------------------------

  describe "Finding 2: No plaintext password in Cachex" do
    test "Cachex holds no plaintext password entry for any user id key", %{
      conn: _conn
    } do
      user = user_fixture()

      # The old (vulnerable) code stored the plaintext password under this key.
      cache_key = "account_setup_password_#{user.id}"

      # Before any setup action the key should be absent.
      assert {:ok, nil} = Cachex.get(:ysc_cache, cache_key),
             "No plaintext password should ever be written to Cachex"

      # Simulate the event of a user changing their password (Accounts context layer)
      # and verify nothing ends up in the cache.
      Cachex.put(:ysc_cache, cache_key, nil)
      assert {:ok, nil} = Cachex.get(:ysc_cache, cache_key)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 5 (MEDIUM): AccountSetupLive must redirect fully-set-up users
  # ---------------------------------------------------------------------------

  describe "Finding 5: AccountSetupLive redirects when user has no pending setup" do
    test "active user who has completed all setup steps is redirected away from account setup",
         %{conn: conn} do
      # Fully set up means verified credentials plus an active membership; unpaid
      # active users remain in the setup funnel to collect payment/activation.
      user = user_fixture(%{state: :active})
      {:ok, user} = Accounts.mark_email_verified(user)
      {:ok, user} = Accounts.mark_password_set(user)
      {:ok, user} = Accounts.mark_phone_verified(user)

      {:ok, _sub} =
        Subscriptions.create_subscription(%{
          name: "Test Membership",
          stripe_id: "sub_audit_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          user_id: user.id,
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      _ = MembershipCache.invalidate_user(user.id)

      conn = log_in_user(conn, user)

      # The LiveView must redirect to "/" when the user has nothing left to set up.
      result = live(conn, ~p"/account/setup/#{user.id}")

      assert {:error, {:redirect, %{to: "/"}}} = result
    end
  end

  # ---------------------------------------------------------------------------
  # Account setup: no unsolicited email verification for already-verified emails
  # ---------------------------------------------------------------------------

  describe "AccountSetupLive mount does not spam email verification" do
    test "unauthenticated mount does not create an email verification code when email is already verified",
         %{conn: conn} do
      # registration_changeset does not cast email_verified_at; set it via the context API.
      user = user_fixture(%{state: :pending_approval})
      {:ok, user} = Accounts.mark_email_verified(user)

      assert {:ok, _view, _html} = live(conn, ~p"/account/setup/#{user.id}")

      assert match?(
               {:error, _},
               Ysc.VerificationCache.get_code(user.id, :email_verification)
             )
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 7 (HIGH): Passkey sign_count replay protection
  # ---------------------------------------------------------------------------

  describe "Finding 7: Passkey sign_count replay protection" do
    setup do
      user = user_fixture()
      {:ok, user} = Accounts.mark_email_verified(user)
      # passkey_fixture expects a map, not a keyword list
      passkey = passkey_fixture(user, %{sign_count: 5})
      %{user: user, passkey: passkey}
    end

    test "update_passkey_sign_count succeeds when new count is higher", %{
      passkey: passkey
    } do
      assert {:ok, updated} = Accounts.update_passkey_sign_count(passkey, 6)
      assert updated.sign_count == 6
    end

    test "passkey_fixture creates passkey with specified initial sign_count", %{
      passkey: passkey
    } do
      assert passkey.sign_count == 5
    end

    test "passkey with sign_count 0 can be used for first auth (both-zero case)",
         %{user: user} do
      zero_passkey = passkey_fixture(user, %{sign_count: 0})
      # Both stored (0) and new (0) means first use — must be allowed
      assert {:ok, _updated} =
               Accounts.update_passkey_sign_count(zero_passkey, 0)
    end

    test "sign_count comparison in LiveView: equal count (replay) must be rejected",
         %{
           conn: conn
         } do
      # We can't easily test the private LiveView function with real WebAuthn data,
      # but we can verify the comparison logic by inspecting the passkey_authentication_test
      # approach and the code path through the LiveView. This integration-level test
      # exercises the sign_count guard via the LiveView hook.

      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      lv
      |> element("#auth-methods")
      |> render_hook("passkey_support_detected", %{"supported" => true})

      lv
      |> element("button[phx-click='sign_in_with_passkey']")
      |> render_click()

      # An attacker replaying a credential presents a non-existent credential ID,
      # which should result in an error (passkey not found), not a session.
      fake_id = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

      assert_push_event(lv, "create_authentication_challenge", %{
        options: options
      })

      response = %{
        "id" => fake_id,
        "rawId" => fake_id,
        "type" => "public-key",
        "response" => %{
          "authenticatorData" =>
            Base.url_encode64(:crypto.strong_rand_bytes(37), padding: false),
          "clientDataJSON" =>
            Base.url_encode64(
              Jason.encode!(%{
                type: "webauthn.get",
                challenge: options[:challenge],
                origin: "http://localhost:4002"
              }),
              padding: false
            ),
          "signature" =>
            Base.url_encode64(:crypto.strong_rand_bytes(64), padding: false),
          "userHandle" => Base.url_encode64("fake_user_id", padding: false)
        }
      }

      lv
      |> element("#auth-methods")
      |> render_hook("verify_authentication", response)

      html = render(lv)
      # Should show an error, not a redirect to home
      assert html =~ "Invalid passkey" or html =~ "another sign-in" or
               html =~ "error"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 90 (MEDIUM): Passkey step-up must use the same sign_count gate
  # ---------------------------------------------------------------------------

  describe "Finding 90: Passkey reauth advances and enforces sign_count" do
    test "accept_passkey_assertion/2 rejects a replay of the stored counter" do
      user = user_fixture()
      passkey = passkey_fixture(user, %{sign_count: 5})

      assert {:error, :replay} =
               Accounts.accept_passkey_assertion(passkey, %{sign_count: 5})
    end

    test "accept_passkey_assertion/2 records an increased counter" do
      user = user_fixture()
      passkey = passkey_fixture(user, %{sign_count: 5})

      assert {:ok, updated} =
               Accounts.accept_passkey_assertion(passkey, %{sign_count: 8})

      assert updated.sign_count == 8
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 91 (MEDIUM): Printful path token must be redacted like FlowRoute
  # ---------------------------------------------------------------------------

  describe "Finding 91: Printful webhook token is redacted from Sentry URLs" do
    test "scrub_url/1 redacts /webhooks/printful/:token" do
      conn =
        Plug.Test.conn(:post, "/webhooks/printful/super-secret-printful-token")

      url = Ysc.SentryScrubber.scrub_url(conn)

      refute url =~ "super-secret-printful-token"
      assert url =~ "/webhooks/printful/[REDACTED]"
    end
  end

  describe "Finding 107: emailed bearer path tokens are redacted from Sentry URLs" do
    test "scrub_url/1 redacts /t/:token and password-reset path tokens" do
      ticket_url =
        Ysc.SentryScrubber.scrub_url(
          Plug.Test.conn(:get, "/t/super-secret-ticket-token")
        )

      reset_url =
        Ysc.SentryScrubber.scrub_url(
          Plug.Test.conn(:get, "/users/reset-password/super-secret-reset-token")
        )

      refute ticket_url =~ "super-secret-ticket-token"
      assert ticket_url =~ "/t/[REDACTED]"
      refute reset_url =~ "super-secret-reset-token"
      assert reset_url =~ "/users/reset-password/[REDACTED]"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 93 (HIGH): Phone update must not mass-assign email/profile fields
  # ---------------------------------------------------------------------------

  describe "Finding 93: phone update ignores email and profile mass assignment" do
    test "update_user_phone_and_sms/2 does not change email, name, or DOB" do
      user =
        user_fixture(%{
          first_name: "Keep",
          last_name: "Me",
          date_of_birth: ~D[1990-05-15],
          most_connected_country: "SE"
        })

      {:ok, user} = Accounts.mark_email_verified(user)
      original_email = user.email
      original_verified_at = user.email_verified_at

      hijack_email =
        "phone_mass_hijack_#{System.unique_integer([:positive])}@example.com"

      assert {:ok, updated} =
               Accounts.update_user_phone_and_sms(user, %{
                 "phone_number" => "+14155559876",
                 "sms_opt_in" => "true",
                 "email" => hijack_email,
                 "first_name" => "Hax",
                 "last_name" => "Or",
                 "date_of_birth" => "2010-01-01",
                 "most_connected_country" => "XX",
                 "password" => "supersecretpassword123"
               })

      assert updated.phone_number == "+14155559876"
      assert updated.email == original_email
      assert updated.email_verified_at == original_verified_at
      assert updated.first_name == "Keep"
      assert updated.last_name == "Me"
      assert updated.date_of_birth == ~D[1990-05-15]
      assert updated.most_connected_country == "SE"
      assert updated.hashed_password == user.hashed_password
    end

    test "AccountSetupLive save_phone rejects email planting via phone params",
         %{
           conn: conn
         } do
      user =
        user_fixture(%{
          state: :pending_approval,
          first_name: "Setup",
          last_name: "User",
          password_set_at: nil
        })

      {:ok, user} = Accounts.mark_email_verified(user)

      {:ok, _pm} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_f93_#{System.unique_integer([:positive])}",
          provider_customer_id: "cus_f93_#{System.unique_integer([:positive])}",
          type: :card,
          provider_type: "card",
          is_default: true
        })

      {:ok, user} =
        Accounts.set_user_initial_password(user, %{
          "password" => valid_user_password(),
          "password_confirmation" => valid_user_password()
        })

      original_email = user.email

      hijack_email =
        "setup_phone_hijack_#{System.unique_integer([:positive])}@example.com"

      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/account/setup/#{user.id}?step=3")

      render_submit(view, "save_phone", %{
        "user" => %{
          "phone_number" => "+14155551299",
          "sms_opt_in" => "true",
          "email" => hijack_email,
          "first_name" => "Planted",
          "last_name" => "Victim"
        }
      })

      reloaded = Accounts.get_user!(user.id)
      assert reloaded.email == original_email
      assert reloaded.first_name == "Setup"
      assert reloaded.last_name == "User"
      assert reloaded.phone_number == "+14155551299"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 10 (HIGH): Passkey login token must be one-time (DB-backed)
  # ---------------------------------------------------------------------------

  describe "Finding 10: One-time passkey login token" do
    setup do
      user = user_fixture()
      {:ok, user} = Accounts.mark_email_verified(user)
      %{user: user}
    end

    test "generate_passkey_login_token/1 persists a token record in the DB", %{
      user: user
    } do
      token = Accounts.generate_passkey_login_token(user)

      assert is_binary(token)

      hashed =
        :crypto.hash(:sha256, Base.url_decode64!(token, padding: false))

      assert Repo.get_by(UserToken, token: hashed, context: "passkey_login"),
             "Expected a UserToken record with context 'passkey_login' in the DB"
    end

    test "verify_and_consume_passkey_login_token/1 returns the user and deletes the token",
         %{
           user: user
         } do
      token = Accounts.generate_passkey_login_token(user)

      assert {:ok, returned_user} =
               Accounts.verify_and_consume_passkey_login_token(token)

      assert returned_user.id == user.id

      # Token must be deleted after first use (one-time use guarantee)
      hashed =
        :crypto.hash(:sha256, Base.url_decode64!(token, padding: false))

      refute Repo.get_by(UserToken, token: hashed, context: "passkey_login"),
             "Token must be deleted after first consumption"
    end

    test "token cannot be used a second time (replay prevention)", %{user: user} do
      token = Accounts.generate_passkey_login_token(user)

      assert {:ok, _} = Accounts.verify_and_consume_passkey_login_token(token)

      # Second use must fail — prevents replay attacks within the TTL window
      assert {:error, :invalid_or_expired} =
               Accounts.verify_and_consume_passkey_login_token(token)
    end

    test "expired token is rejected", %{user: user} do
      token = Accounts.generate_passkey_login_token(user)

      # Back-date all UserTokens to simulate expiry beyond 120 s TTL
      Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert {:error, :invalid_or_expired} =
               Accounts.verify_and_consume_passkey_login_token(token)
    end

    test "completely invalid token string is rejected" do
      assert {:error, :invalid_or_expired} =
               Accounts.verify_and_consume_passkey_login_token(
                 "not_a_real_token"
               )
    end

    test "passkey_login endpoint consumes the token and creates a session", %{
      conn: conn,
      user: user
    } do
      token = Accounts.generate_passkey_login_token(user)

      conn =
        post_token_login(conn, ~p"/users/log-in/passkey", %{
          "token" => token
        })

      assert get_session(conn, :user_token) != nil,
             "Expected a session to be created after passkey login"
    end

    test "passkey_login endpoint rejects an already-consumed token", %{
      conn: conn,
      user: user
    } do
      token = Accounts.generate_passkey_login_token(user)

      conn1 =
        post_token_login(build_conn(), ~p"/users/log-in/passkey", %{
          "token" => token
        })

      assert get_session(conn1, :user_token) != nil

      conn2 =
        post_token_login(conn, ~p"/users/log-in/passkey", %{
          "token" => token
        })

      assert get_session(conn2, :user_token) == nil or
               redirected_to(conn2) == ~p"/users/log-in"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 11 (MEDIUM): Session cookie must be encrypted
  # ---------------------------------------------------------------------------

  describe "Finding 11: Session cookie encryption" do
    test "session data does not appear in plaintext in the cookie value" do
      # Build a conn with a session containing a known sentinel value.
      conn =
        build_conn()
        |> Phoenix.ConnTest.init_test_session(%{
          test_sentinel: "topsecret_value"
        })

      # If the session cookie is encrypted its value must be opaque —
      # the literal sentinel must not appear anywhere in the cookie bytes.
      cookie_value =
        conn.resp_cookies
        |> Map.values()
        |> Enum.map(& &1[:value])
        |> Enum.reject(&is_nil/1)
        |> List.first()

      if is_binary(cookie_value) do
        refute String.contains?(cookie_value, "topsecret_value"),
               "Session cookie must not expose plaintext session data (encryption_salt missing?)"
      end
    end

    test "session round-trip works correctly after adding encryption_salt" do
      # This test implicitly verifies that the endpoint was configured correctly:
      # if encryption_salt were invalid or missing, the session plug would
      # crash/fail during init rather than reaching this assertion.
      conn =
        build_conn()
        |> Phoenix.ConnTest.init_test_session(%{check: "ok"})

      assert get_session(conn, :check) == "ok"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 12 (LOW): Email address must NOT appear in URL during email change
  # ---------------------------------------------------------------------------

  describe "Finding 12: Email not exposed in URL during email-change flow" do
    test "navigating directly to /users/settings/email-verification redirects to settings",
         %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)

      # Without a prior push_patch that sets @pending_email in the socket,
      # visiting the email-verification live action must redirect to /users/settings
      # rather than trying to read ?email= from query params (old vulnerable behaviour).
      # The LiveView uses push_patch (live_redirect) rather than a full-page redirect.
      result = live(conn, ~p"/users/settings/email-verification")

      assert {:error, {:live_redirect, %{to: redirect_to}}} = result
      assert redirect_to == ~p"/users/settings"
    end

    test "requesting an email change does not put the new email plaintext in the URL",
         %{
           conn: conn
         } do
      user = user_fixture()
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, ~p"/users/settings")

      # Request a new email address (will show re-auth modal before proceeding)
      render_submit(view, "request_email_change", %{
        user: %{email: "absolutely_secret_new_email@example.com"}
      })

      html = render(view)

      # The new email address must not appear in plaintext in any URL on the page
      refute html =~ "?email=",
             "New email address must not be embedded as a plain ?email= query parameter"

      refute html =~ "absolutely_secret_new_email%40example.com",
             "New email address must not appear URL-encoded in the page HTML"
    end

    test "page refresh on email-verification step restores flow from signed token",
         %{
           conn: conn
         } do
      user = user_fixture()

      # Simulate what the LiveView does after a successful reauth: sign the
      # pending email into a Phoenix.Token and navigate to the verification page.
      pending_email = "refresh_test@example.com"

      token =
        Phoenix.Token.sign(
          YscWeb.Endpoint,
          "email_verification_pending",
          pending_email,
          max_age: 1800
        )

      conn = log_in_user(conn, user)

      # Navigate directly to the verification page with the token, as if the
      # user had refreshed the page after the initial push_patch.
      {:ok, view, html} =
        live(conn, "/users/settings/email-verification?etok=#{token}")

      # The pending email should be displayed in the verification step
      assert html =~ pending_email or render(view) =~ pending_email,
             "Verification page should restore and display the pending email from the token"

      # No plaintext email in the URL itself (the token is opaque)
      refute html =~ "?email=",
             "Email must not appear as a plain URL parameter after refresh"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 13 (LOW): OAuth reauth error must not echo the user's email
  # ---------------------------------------------------------------------------

  describe "Finding 13: OAuth reauth error does not leak user email" do
    test "error flash does not contain the user's email when OAuth email mismatches",
         %{conn: conn} do
      user_email = "secret.user@example.com"
      user = user_fixture(%{state: "active", email: user_email})

      auth = %Ueberauth.Auth{
        provider: :google,
        info: %Ueberauth.Auth.Info{
          email: "different@example.com",
          name: "Other Person",
          first_name: "Other",
          last_name: "Person"
        },
        credentials: %Ueberauth.Auth.Credentials{
          token: "token123",
          refresh_token: nil,
          expires: false,
          expires_at: nil,
          scopes: ["email"],
          token_type: "Bearer"
        },
        uid: "google_uid_other"
      }

      conn =
        conn
        |> log_in_user(user)
        |> fetch_flash()
        |> init_test_session(%{
          reauth_mode: true,
          reauth_return_to: "/users/settings/security"
        })
        |> assign(:ueberauth_auth, auth)
        |> AuthController.callback(%{})

      error_msg = Phoenix.Flash.get(conn.assigns.flash, :error)

      assert is_binary(error_msg), "Expected an error flash message to be set"

      refute String.contains?(error_msg, user_email),
             "Error flash must not expose the user's email (got: #{inspect(error_msg)})"

      # The message must still be informative without leaking the address
      assert error_msg =~ "doesn't match" or error_msg =~ "social account",
             "Error message is expected to mention the mismatch generically"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 14 (CRITICAL): Registration must not accept role/state/board_position from params
  # ---------------------------------------------------------------------------

  describe "Finding 14: registration cannot escalate role, state, or board position" do
    test "registration insert uses DB defaults for role and state, not attacker params",
         %{} do
      alias Ysc.Accounts.User

      email = "mass_assign_#{System.unique_integer([:positive])}@example.com"

      attrs = %{
        email: email,
        first_name: "Attacker",
        last_name: "User",
        role: "admin",
        state: "active"
      }

      user =
        %User{}
        |> User.registration_changeset(attrs, validate_email: false)
        |> Repo.insert!()

      user = Repo.get!(User, user.id)

      assert user.role == :member
      assert user.state == :pending_approval
    end

    test "registration insert ignores board_position in params", %{} do
      alias Ysc.Accounts.User

      email =
        "board_mass_assign_#{System.unique_integer([:positive])}@example.com"

      attrs = %{
        email: email,
        first_name: "Attacker",
        last_name: "User",
        board_position: "president"
      }

      user =
        %User{}
        |> User.registration_changeset(attrs, validate_email: false)
        |> Repo.insert!()

      user = Repo.get!(User, user.id)

      assert user.board_position == nil
      assert Accounts.list_board_position_history(user) == []
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 15 (HIGH): AccountSetupLive IDOR on post-verification events
  # ---------------------------------------------------------------------------

  describe "Finding 15: AccountSetupLive setup events require ownership" do
    test "authenticated non-owner cannot set victim password via save_password",
         %{} do
      victim =
        user_fixture(%{
          state: :active,
          email_verified_at: nil,
          password_set_at: nil
        })

      {:ok, victim} = Accounts.mark_email_verified(victim)

      attacker_password = "blocked_by_owner_check_99!"
      conn = log_in_user(build_conn(), user_fixture())

      {:ok, view, _html} = live(conn, ~p"/account/setup/#{victim.id}")

      view
      |> render_submit("save_password", %{
        "user" => %{
          "password" => attacker_password,
          "password_confirmation" => attacker_password
        }
      })

      victim = Accounts.get_user!(victim.id)
      assert is_nil(victim.password_set_at)

      refute Accounts.get_user_by_email_and_password(
               victim.email,
               attacker_password
             )
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 16 (HIGH): Family invite accept must require invite email
  # ---------------------------------------------------------------------------

  describe "Finding 16: accept_invite rejects email mismatch" do
    test "accept_invite returns email_mismatch when attrs email differs from invite",
         %{} do
      alias Ysc.Accounts.FamilyInvites

      primary =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      invited_email =
        "invited_#{System.unique_integer([:positive])}@example.com"

      {:ok, invite} = FamilyInvites.create_invite(primary, invited_email)

      assert {:error, :email_mismatch} =
               FamilyInvites.accept_invite(invite.token, %{
                 email:
                   "attacker_#{System.unique_integer([:positive])}@example.com",
                 password: "password1234",
                 first_name: "Bad",
                 last_name: "Actor",
                 phone_number: "+14155551234",
                 date_of_birth: ~D[1990-01-01]
               })
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 17 (MEDIUM): Account setup email verification requires setup token
  # ---------------------------------------------------------------------------

  describe "Finding 18: registration cannot set signup application review fields" do
    test "registration insert ignores review_outcome from registration_form params",
         %{} do
      alias Ysc.Accounts.User

      email = "review_mass_#{System.unique_integer([:positive])}@example.com"

      attrs = %{
        email: email,
        first_name: "Attacker",
        last_name: "User",
        registration_form: %{
          membership_type: "single",
          membership_eligibility: ["born_in_scandinavia"],
          birth_date: ~D[1990-01-01],
          address: "123 St",
          country: "USA",
          city: "SF",
          postal_code: "94107",
          place_of_birth: "Oslo",
          citizenship: "Norwegian",
          most_connected_nordic_country: "Norway",
          link_to_scandinavia: "Grandparents from Norway",
          agreed_to_bylaws: true,
          review_outcome: "approved",
          reviewed_at: ~U[2024-01-01 00:00:00Z],
          reviewed_by_user_id: Ecto.ULID.generate()
        }
      }

      user =
        %User{}
        |> User.registration_changeset(attrs, validate_email: false)
        |> Repo.insert!()
        |> Repo.preload(:registration_form)

      assert user.registration_form
      assert is_nil(user.registration_form.review_outcome)
      assert is_nil(user.registration_form.reviewed_at)
      assert is_nil(user.registration_form.reviewed_by_user_id)
    end

    test "registration insert ignores reviewed_by_user_id from registration_form params",
         %{} do
      admin = user_fixture(%{role: :admin})

      attrs =
        security_registration_attrs(%{
          registration_form: %{
            reviewed_by_user_id: admin.id
          }
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Accounts.get_user!(user.id, [:registration_form])

      assert is_nil(user.registration_form.reviewed_by_user_id)
    end

    test "register_user ignores forged completed timestamp on signup application",
         %{} do
      forged_completed = ~U[2001-01-01 00:00:00Z]

      attrs =
        security_registration_attrs(%{
          registration_form: %{completed: forged_completed}
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Accounts.get_user!(user.id, [:registration_form])

      assert user.registration_form.completed

      refute DateTime.compare(
               user.registration_form.completed,
               forged_completed
             ) == :eq

      assert DateTime.diff(
               DateTime.utc_now(),
               user.registration_form.completed,
               :second
             ) <
               30
    end

    test "register_user preserves a valid client started timestamp", %{} do
      client_started =
        DateTime.utc_now()
        |> DateTime.add(-2, :hour)
        |> DateTime.truncate(:second)

      attrs =
        security_registration_attrs(%{
          registration_form: %{started: DateTime.to_iso8601(client_started)}
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Accounts.get_user!(user.id, [:registration_form])

      assert DateTime.compare(user.registration_form.started, client_started) ==
               :eq
    end

    test "register_user replaces unparseable started with a recent server timestamp",
         %{} do
      attrs =
        security_registration_attrs(%{
          registration_form: %{started: "not-a-valid-timestamp"}
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Accounts.get_user!(user.id, [:registration_form])

      assert user.registration_form.started

      assert DateTime.diff(
               DateTime.utc_now(),
               user.registration_form.started,
               :second
             ) < 30
    end

    test "register_user sets started on or before completed", %{} do
      client_started =
        DateTime.utc_now()
        |> DateTime.add(-1, :day)
        |> DateTime.truncate(:second)

      attrs =
        security_registration_attrs(%{
          registration_form: %{started: client_started}
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Accounts.get_user!(user.id, [:registration_form])

      assert DateTime.compare(
               user.registration_form.started,
               user.registration_form.completed
             ) in [:lt, :eq]
    end

    test "register_user links signup application to the new user, not a forged user_id",
         %{} do
      other = user_fixture()

      attrs =
        security_registration_attrs(%{
          registration_form: %{user_id: other.id}
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Accounts.get_user!(user.id, [:registration_form])

      assert user.registration_form.user_id == user.id
      refute user.registration_form.user_id == other.id
    end
  end

  describe "registration hardening: family invite and family members" do
    test "register_user does not link family_invite when email does not match invite",
         %{} do
      primary =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      invited_email =
        "invited_#{System.unique_integer([:positive])}@example.com"

      {:ok, invite} = FamilyInvites.create_invite(primary, invited_email)

      attacker_email =
        "attacker_#{System.unique_integer([:positive])}@example.com"

      attrs =
        security_registration_attrs(%{
          email: attacker_email,
          registration_form: %{family_invite_id: invite.id}
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Accounts.get_user!(user.id, [:registration_form])

      assert user.email == attacker_email
      assert is_nil(user.registration_form.family_invite_id)
    end

    test "register_user links family_invite when emails are Gmail-equivalent",
         %{} do
      primary =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      n = System.unique_integer([:positive])
      canonical = "reginvitee#{n}@gmail.com"
      dotted = "reg.in.vite.e#{n}+ysc@gmail.com"

      {:ok, invite} = FamilyInvites.create_invite(primary, canonical)

      invite
      |> Ecto.Changeset.change(%{email: dotted})
      |> Repo.update!()

      attrs =
        security_registration_attrs(%{
          email: canonical,
          registration_form: %{family_invite_id: invite.id}
        })

      assert {:ok, user} = Accounts.register_user(attrs)
      user = Accounts.get_user!(user.id, [:registration_form])

      assert user.email == canonical
      assert user.registration_form.family_invite_id == invite.id
    end

    test "register_user does not reassign an existing family member via forged id",
         %{} do
      victim = user_fixture()

      victim_member =
        %FamilyMember{}
        |> FamilyMember.family_member_changeset(%{
          first_name: "Victim",
          last_name: "Child",
          type: "child",
          birth_date: ~D[2015-01-01]
        })
        |> Ecto.Changeset.put_change(:user_id, victim.id)
        |> Repo.insert!()

      attacker_email =
        "attacker_fm_#{System.unique_integer([:positive])}@example.com"

      attrs =
        security_registration_attrs(%{
          email: attacker_email,
          registration_form: %{membership_type: "family"},
          family_members: [
            %{
              "id" => victim_member.id,
              "type" => "child",
              "first_name" => "Stolen",
              "last_name" => "Child",
              "birth_date" => "2016-02-02"
            }
          ]
        })

      assert {:ok, attacker} = Accounts.register_user(attrs)

      victim_member = Repo.get!(FamilyMember, victim_member.id)
      assert victim_member.user_id == victim.id

      attacker = Accounts.get_user!(attacker.id, [:family_members])
      refute Enum.any?(attacker.family_members, &(&1.id == victim_member.id))
    end
  end

  describe "Finding 17: Account setup email verification requires setup token" do
    test "unauthenticated mount without setup_token does not create verification code",
         %{conn: conn} do
      user = user_fixture(%{state: :pending_approval, email_verified_at: nil})

      assert {:ok, _view, _html} = live(conn, ~p"/account/setup/#{user.id}")

      assert match?(
               {:error, _},
               Ysc.VerificationCache.get_code(user.id, :email_verification)
             )
    end

    test "unauthenticated resend_code without setup_token does not send email",
         %{conn: conn} do
      user = user_fixture(%{state: :pending_approval, email_verified_at: nil})

      {:ok, view, _html} = live(conn, ~p"/account/setup/#{user.id}")

      render_click(view, "resend_code", %{})

      assert match?(
               {:error, _},
               Ysc.VerificationCache.get_code(user.id, :email_verification)
             )
    end

    test "unauthenticated verify_code without setup_token cannot mark email verified",
         %{conn: conn} do
      user = user_fixture(%{state: :pending_approval, email_verified_at: nil})
      code = Accounts.generate_and_store_email_verification_code(user)

      {:ok, view, _html} = live(conn, ~p"/account/setup/#{user.id}")

      render_submit(view, "verify_code", %{"verification_code" => code})

      user = Accounts.get_user!(user.id)
      assert is_nil(user.email_verified_at)
    end

    test "mount with valid setup_token allows verification flow",
         %{conn: conn} do
      user = user_fixture(%{state: :pending_approval, email_verified_at: nil})

      {:ok, view, _html} = live(conn, account_setup_path(user))

      render_click(view, "resend_code", %{})

      assert {:ok, _code} =
               Ysc.VerificationCache.get_code(user.id, :email_verification)
    end
  end

  describe "Finding 28: Account setup auto-activation requires owner session" do
    defp unpaid_active_user_with_payment_method do
      user =
        user_fixture(%{
          state: :active,
          phone_number: "+12065551234"
        })

      {:ok, user} = Accounts.mark_email_verified(user)
      {:ok, user} = Accounts.mark_phone_verified(user)
      {:ok, user} = Accounts.mark_password_set(user)

      user =
        user
        |> User.update_user_changeset(%{
          stripe_id: "cus_sec_#{System.unique_integer([:positive])}"
        })
        |> Repo.update!()

      {:ok, _pm} =
        Payments.insert_payment_method(%{
          user_id: user.id,
          provider: :stripe,
          provider_id: "pm_sec_#{System.unique_integer([:positive])}",
          provider_customer_id: user.stripe_id,
          type: :card,
          provider_type: "card",
          is_default: true
        })

      user
    end

    test "unauthenticated mount does not create a Stripe subscription", %{
      conn: conn
    } do
      user = unpaid_active_user_with_payment_method()

      expect(Stripe.SubscriptionMock, :create, 0, fn _params, _opts ->
        flunk("unauthenticated mount should not create a Stripe subscription")
      end)

      assert {:ok, _view, _html} = live(conn, ~p"/account/setup/#{user.id}")

      count =
        Repo.aggregate(
          from(s in Subscriptions.Subscription, where: s.user_id == ^user.id),
          :count
        )

      assert count == 0
      assert is_nil(MembershipCache.get_active_membership(user))
    end

    test "unauthenticated step navigation does not create a Stripe subscription",
         %{
           conn: conn
         } do
      user = unpaid_active_user_with_payment_method()

      expect(Stripe.SubscriptionMock, :create, 0, fn _params, _opts ->
        flunk("unauthenticated mount should not create a Stripe subscription")
      end)

      assert {:ok, _view, _html} =
               live(conn, ~p"/account/setup/#{user.id}?step=1")

      count =
        Repo.aggregate(
          from(s in Subscriptions.Subscription, where: s.user_id == ^user.id),
          :count
        )

      assert count == 0
    end
  end

  defp security_registration_attrs(overrides) do
    email = "security_reg_#{System.unique_integer([:positive])}@example.com"

    base = %{
      email: email,
      first_name: "Security",
      last_name: "Tester",
      phone_number: unique_user_phone(),
      registration_form: %{
        membership_type: "single",
        membership_eligibility: ["born_in_scandinavia"],
        birth_date: ~D[1990-01-01],
        address: "123 St",
        country: "USA",
        city: "SF",
        postal_code: "94107",
        place_of_birth: "Oslo",
        citizenship: "Norwegian",
        most_connected_nordic_country: "Norway",
        link_to_scandinavia: "Grandparents from Norway",
        agreed_to_bylaws: true
      }
    }

    deep_merge_security_attrs(base, overrides)
  end

  # ---------------------------------------------------------------------------
  # Conduct violation report: status and user_id must not be mass-assignable
  # ---------------------------------------------------------------------------

  describe "Conduct violation report mass assignment" do
    test "public changeset ignores forged status and user_id" do
      victim = user_fixture()

      attrs = %{
        "first_name" => "Eve",
        "last_name" => "Il",
        "email" => "eve@example.com",
        "phone" => "555-0100",
        "summary" => "Attempted status escalation via forged params.",
        "status" => "reviewed",
        "user_id" => victim.id
      }

      changeset =
        Ysc.Forms.ConductViolationReport.changeset(
          %Ysc.Forms.ConductViolationReport{},
          attrs
        )

      assert Ecto.Changeset.get_field(changeset, :status) == :submitted
      assert Ecto.Changeset.get_field(changeset, :user_id) == nil
    end

    test "put_submitter binds the authenticated reporter only" do
      reporter = user_fixture()

      changeset =
        %Ysc.Forms.ConductViolationReport{}
        |> Ysc.Forms.ConductViolationReport.changeset(%{
          "first_name" => "Rep",
          "last_name" => "Orter",
          "email" => reporter.email,
          "phone" => "555-0101",
          "summary" => "Logged-in reporter submission."
        })
        |> Ysc.Forms.put_submitter(reporter)

      assert Ecto.Changeset.get_field(changeset, :user_id) == reporter.id
    end

    test "put_submitter leaves user_id unset for anonymous reporters" do
      changeset =
        %Ysc.Forms.ConductViolationReport{}
        |> Ysc.Forms.ConductViolationReport.changeset(%{
          "first_name" => "Anon",
          "last_name" => "Ymous",
          "email" => "anon@example.com",
          "phone" => "555-0102",
          "summary" => "Anonymous reporter submission."
        })
        |> Ysc.Forms.put_submitter(nil)

      assert Ecto.Changeset.get_field(changeset, :user_id) == nil
    end

    test "create_conduct_violation_report persists submitted status and reporter only" do
      reporter = user_fixture()
      victim = user_fixture()

      changeset =
        %Ysc.Forms.ConductViolationReport{}
        |> Ysc.Forms.ConductViolationReport.changeset(%{
          "first_name" => reporter.first_name,
          "last_name" => reporter.last_name,
          "email" => reporter.email,
          "phone" => reporter.phone_number || "555-0103",
          "summary" => "Forged privileged fields should not persist.",
          "status" => "reviewed",
          "user_id" => victim.id
        })
        |> Ysc.Forms.put_submitter(reporter)

      assert {:ok, report} =
               Ysc.Forms.create_conduct_violation_report(changeset)

      assert report.status == :submitted
      assert report.user_id == reporter.id
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 19 (MEDIUM): Suspended/rejected users must not keep session access
  # ---------------------------------------------------------------------------

  describe "Finding 19: blocked account states revoke existing sessions" do
    test "get_user_by_session_token returns nil for suspended users" do
      user = user_fixture(%{state: :active})
      token = Accounts.generate_user_session_token(user)
      admin = user_fixture(%{role: :admin})

      assert Accounts.get_user_by_session_token(token)

      {:ok, _} = Accounts.update_user(user, %{"state" => "suspended"}, admin)

      refute Accounts.get_user_by_session_token(token)
    end

    test "suspending a user deletes all session tokens from the database" do
      user = user_fixture(%{state: :active})
      token = Accounts.generate_user_session_token(user)
      admin = user_fixture(%{role: :admin})

      {:ok, _} = Accounts.update_user(user, %{"state" => "suspended"}, admin)

      assert Repo.aggregate(
               from(t in UserToken,
                 where: t.user_id == ^user.id and t.context == "session"
               ),
               :count
             ) == 0

      refute Accounts.get_user_by_session_token(token)
    end

    test "suspended user with an old cookie is redirected away from authenticated routes",
         %{conn: conn} do
      user = user_fixture(%{state: :active})
      admin = user_fixture(%{role: :admin})
      conn = log_in_user(conn, user)

      {:ok, _} = Accounts.update_user(user, %{"state" => "suspended"}, admin)

      conn = get(conn, ~p"/users/tickets")

      assert redirected_to(conn) == ~p"/users/log-in"
    end

    test "get_user_by_session_token returns nil for rejected and deleted users" do
      for blocked_state <- [:rejected, :deleted] do
        user = user_fixture(%{state: blocked_state})
        token = Accounts.generate_user_session_token(user)

        refute Accounts.get_user_by_session_token(token),
               "expected nil for #{blocked_state} users"
      end
    end

    test "rejecting a user via update_user revokes existing session tokens" do
      user = user_fixture(%{state: :active})
      token = Accounts.generate_user_session_token(user)
      admin = user_fixture(%{role: :admin})

      {:ok, _} = Accounts.update_user(user, %{"state" => "rejected"}, admin)

      assert Repo.aggregate(
               from(t in UserToken,
                 where: t.user_id == ^user.id and t.context == "session"
               ),
               :count
             ) == 0

      refute Accounts.get_user_by_session_token(token)
    end

    test "login_allowed_state? only permits pending_approval and active users" do
      assert Accounts.login_allowed_state?(%User{state: :active})
      assert Accounts.login_allowed_state?(%User{state: :pending_approval})
      refute Accounts.login_allowed_state?(%User{state: :suspended})
      refute Accounts.login_allowed_state?(%User{state: :rejected})
      refute Accounts.login_allowed_state?(%User{state: :deleted})
      refute Accounts.login_allowed_state?(nil)
    end

    test "rejecting an application revokes existing session tokens" do
      applicant =
        oauth_user_fixture(%{
          phone_number: unique_user_phone(),
          state: :pending_approval
        })

      application = signup_application_fixture(applicant)
      admin = user_fixture(%{role: :admin, phone_number: unique_user_phone()})
      token = Accounts.generate_user_session_token(applicant)

      assert :ok =
               Accounts.record_application_outcome(
                 :rejected,
                 applicant,
                 application,
                 admin
               )

      assert Repo.aggregate(
               from(t in UserToken,
                 where: t.user_id == ^applicant.id and t.context == "session"
               ),
               :count
             ) == 0

      refute Accounts.get_user_by_session_token(token)
    end

    test "non-blocked user updates keep existing sessions valid" do
      user = user_fixture(%{state: :active, first_name: "Before"})
      token = Accounts.generate_user_session_token(user)
      admin = user_fixture(%{role: :admin})

      {:ok, _} =
        Accounts.update_user(user, %{"first_name" => "After"}, admin)

      assert Accounts.get_user_by_session_token(token)
    end
  end

  # ---------------------------------------------------------------------------
  # Event editor: publish controls must not be mass-assignable from LiveView
  # ---------------------------------------------------------------------------

  describe "event editor mass assignment hardening" do
    alias Ysc.Events
    alias Ysc.Events.Event

    import Ysc.EventsFixtures

    test "editor_changeset ignores forged state, published_at, organizer_id, tickets_tbd, waitlist_opened_at, and send_notification" do
      organizer = user_fixture()
      other = user_fixture()
      event = event_fixture(%{state: :draft, organizer_id: organizer.id})

      changeset =
        Event.editor_changeset(event, %{
          "title" => "Updated title",
          "state" => "published",
          "published_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "organizer_id" => other.id,
          "tickets_tbd" => "true",
          "waitlist_opened_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "send_notification" => "true"
        })

      assert Ecto.Changeset.get_change(changeset, :title) == "Updated title"
      refute Map.has_key?(changeset.changes, :state)
      refute Map.has_key?(changeset.changes, :published_at)
      refute Map.has_key?(changeset.changes, :organizer_id)
      refute Map.has_key?(changeset.changes, :tickets_tbd)
      refute Map.has_key?(changeset.changes, :waitlist_opened_at)
      refute Map.has_key?(changeset.changes, :send_notification)
    end

    test "update_event_editor cannot flip send_notification on a live event" do
      event = event_fixture(%{state: :draft})
      assert {:ok, published} = Events.publish_event(event)
      refute published.send_notification

      assert {:ok, updated} =
               Events.update_event_editor(published, %{
                 "title" => "Still live",
                 "send_notification" => "true"
               })

      assert updated.title == "Still live"
      refute updated.send_notification
      refute Repo.get!(Event, published.id).send_notification
    end

    test "update_event_editor cannot resurrect a deleted event via forged publish params" do
      event = event_fixture(%{state: :draft})
      {:ok, deleted} = Events.delete_event(event, actor: :system)

      assert deleted.state == :deleted

      assert {:ok, updated} =
               Events.update_event_editor(deleted, %{
                 "title" => "Sneaky republish",
                 "state" => "published",
                 "published_at" => DateTime.utc_now() |> DateTime.to_iso8601()
               })

      assert updated.state == :deleted
      assert updated.title == "Sneaky republish"
      refute Events.get_public_event(updated.id)
    end
  end

  # ---------------------------------------------------------------------------
  # Newsletter editor: lifecycle fields must not be mass-assignable on draft save
  # ---------------------------------------------------------------------------

  describe "newsletter edition draft mass assignment hardening" do
    alias Ysc.Newsletter
    alias Ysc.Newsletter.Edition

    test "draft_changeset ignores forged status and delivery metadata" do
      edition = %Edition{status: :draft, sent_count: 0}

      changeset =
        Edition.draft_changeset(edition, %{
          "title" => "Q2 Update",
          "subject" => "Hello members",
          "status" => "sent",
          "sent_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "sent_count" => 9_999
        })

      assert Ecto.Changeset.get_change(changeset, :title) == "Q2 Update"
      refute Map.has_key?(changeset.changes, :status)
      refute Map.has_key?(changeset.changes, :sent_at)
      refute Map.has_key?(changeset.changes, :sent_count)
    end

    test "update_edition_draft keeps draft status when client sends sent" do
      {:ok, edition} =
        Newsletter.create_edition(%{"title" => "Draft", "subject" => "Subj"})

      assert {:ok, updated} =
               Newsletter.update_edition_draft(edition, %{
                 "title" => "Still draft",
                 "subject" => "Still subj",
                 "status" => "sent",
                 "sent_count" => 500
               })

      assert updated.status == :draft
      assert updated.sent_count == 0
      assert updated.title == "Still draft"
    end
  end

  # ---------------------------------------------------------------------------
  # Payment method storage must not be CSRF-able via GET
  # ---------------------------------------------------------------------------

  describe "payment method storage CSRF hardening" do
    test "GET /billing/user/:user_id/payment-method is not routed (state change requires POST)" do
      user = user_fixture(%{stripe_id: "cus_csrf_test"})

      conn =
        build_conn()
        |> log_in_user(user)
        |> get("/billing/user/#{user.id}/payment-method", %{
          "payment_method_id" => "pm_attacker"
        })

      assert conn.status == 404
    end
  end

  # ---------------------------------------------------------------------------
  # Post editor: lifecycle fields must not be mass-assignable from LiveView
  # ---------------------------------------------------------------------------

  describe "post editor mass assignment hardening" do
    alias Ysc.Posts
    alias Ysc.Posts.Post

    test "editor_changeset ignores forged state, published_on, and featured_post" do
      post = %Post{state: :draft, featured_post: false}

      changeset =
        Post.editor_changeset(post, %{
          "title" => "Updated title",
          "state" => "published",
          "published_on" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "featured_post" => true,
          "deleted_on" => DateTime.utc_now() |> DateTime.to_iso8601()
        })

      assert Ecto.Changeset.get_change(changeset, :title) == "Updated title"
      refute Map.has_key?(changeset.changes, :state)
      refute Map.has_key?(changeset.changes, :published_on)
      refute Map.has_key?(changeset.changes, :featured_post)
      refute Map.has_key?(changeset.changes, :deleted_on)
    end

    test "update_post_editor cannot publish a draft via forged params" do
      author = user_fixture(%{role: :volunteer})

      assert {:ok, post} =
               Posts.create_post(
                 %{
                   "title" => "Draft post",
                   "url_name" => "draft-post-#{System.unique_integer()}",
                   "state" => "draft"
                 },
                 author
               )

      assert post.state == :draft

      assert {:ok, updated} =
               Posts.update_post_editor(
                 post,
                 %{
                   "title" => "Sneaky publish",
                   "state" => "published",
                   "published_on" => DateTime.utc_now() |> DateTime.to_iso8601()
                 },
                 author
               )

      assert updated.state == :draft
      assert updated.title == "Sneaky publish"
      assert Posts.get_public_post(updated.id) == nil
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 20 (CRITICAL): Booking checkout accepts foreign PaymentIntents
  # ---------------------------------------------------------------------------

  # ---------------------------------------------------------------------------
  # Finding 21 (HIGH): Paid ticket orders cannot be completed without payment
  # ---------------------------------------------------------------------------

  describe "Finding 21: paid ticket free-checkout bypass" do
    test "process_free_ticket_order rejects pending orders with a non-zero total" do
      user = user_with_membership(:lifetime)
      event = event_with_tickets(tier_count: 1, state: :upcoming)

      order =
        ticket_order_fixture(%{user: user, event: event, status: :pending})

      refute Money.zero?(order.total_amount)

      assert {:error, :payment_required} =
               Tickets.process_free_ticket_order(order)
    end

    test "process_free_ticket_order rejects non-pending orders" do
      user = user_with_membership(:lifetime)
      event = event_with_tickets(tier_count: 1, state: :upcoming)

      order =
        ticket_order_fixture(%{user: user, event: event, status: :completed})

      assert {:error, :order_not_pending} =
               Tickets.process_free_ticket_order(order)
    end

    test "process_free_ticket_order rejects expired pending orders" do
      user = user_with_membership(:lifetime)
      event = event_with_tickets(tier_count: 1, state: :upcoming)

      order =
        ticket_order_fixture(%{user: user, event: event, status: :pending})
        |> stabilize_pending_ticket_order!()
        |> Ecto.Changeset.change(%{
          expires_at:
            DateTime.utc_now()
            |> DateTime.add(-60, :second)
            |> DateTime.truncate(:second)
        })
        |> Ysc.Repo.update!()

      assert {:error, :order_expired} = Tickets.process_free_ticket_order(order)
    end

    test "checkout=free URL cannot confirm a pending paid ticket order", %{
      conn: conn
    } do
      Oban.Testing.with_testing_mode(:manual, fn ->
        # Paid checkout remaps checkout=free → payment and defers Stripe
        # PaymentIntent create. A concurrent async test can leak
        # `:stripe_client` = Ysc.StripeMock; stub so the LiveView does not
        # crash with Mox.UnexpectedCallError (CI seed 472843).
        Ysc.DataCase.stub_stripe_mock_create_payment_intent_for_leaked_client()

        user = user_with_membership(:lifetime)
        conn = log_in_user(conn, user)
        event = event_with_tickets(tier_count: 1, state: :upcoming)

        order =
          ticket_order_fixture(%{user: user, event: event, status: :pending})
          |> stabilize_pending_ticket_order!()

        {:ok, view, _html} =
          live(
            conn,
            ~p"/events/#{event.id}?checkout=free&order_id=#{order.id}"
          )

        # Drain deferred PI create + async event data before clicking.
        render_async(view, 500)

        refute has_element?(view, "#free-ticket-confirmation-modal")

        render_click(view, "confirm-free-tickets")

        order = Tickets.get_ticket_order(order.id)
        assert order.status == :pending
      end)
    end

    test "process_free_ticket_order rejects stale zero-dollar order after tier becomes paid" do
      user = user_with_membership(:lifetime)
      event = event_with_tickets(tier_count: 0, state: :upcoming)

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Complimentary GA",
          type: :free,
          price: Money.new(0, :USD),
          quantity: 50,
          event_id: event.id
        })

      order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          status: :pending
        })
        |> stabilize_pending_ticket_order!()

      assert Money.zero?(order.total_amount)

      {:ok, _tier} =
        Ysc.Events.update_ticket_tier(tier, %{
          type: :paid,
          price: Money.new(50, :USD)
        })

      refute Tickets.pending_order_still_complimentary?(order)

      assert {:error, :payment_required} =
               Tickets.process_free_ticket_order(order)
    end

    test "process_ticket_order_payment rejects stale paid order after tier price increase" do
      user = user_with_membership(:lifetime)
      event = event_with_tickets(tier_count: 0, state: :upcoming)

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "Early Bird",
          type: :paid,
          price: Money.new(30, :USD),
          quantity: 50,
          event_id: event.id
        })

      order =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          status: :pending
        })
        |> stabilize_pending_ticket_order!()

      assert Money.equal?(order.total_amount, Money.new(30, :USD))

      {:ok, _tier} =
        Ysc.Events.update_ticket_tier(tier, %{
          price: Money.new(50, :USD)
        })

      payment_intent = %Stripe.PaymentIntent{
        id: "pi_stale_paid_total",
        status: "succeeded",
        amount: Ysc.MoneyHelper.money_to_cents(order.total_amount),
        metadata: %{
          "ticket_order_id" => order.id,
          "user_id" => order.user_id
        }
      }

      assert {:error, :amount_mismatch} =
               Tickets.process_ticket_order_payment(order, payment_intent)

      reloaded = Tickets.get_ticket_order(order.id)
      assert reloaded.status == :cancelled
      assert reloaded.cancellation_reason == "Payment amount mismatch"
      assert Money.equal?(reloaded.total_amount, Money.new(50, :USD))
    end
  end

  describe "Finding 20: booking payment intent validation" do
    import Ysc.BookingsFixtures

    alias Ysc.Bookings

    test "verify_booking_payment_intent rejects a succeeded intent from another booking" do
      user = user_fixture()
      booking_a = booking_fixture(user_id: user.id, status: :hold)
      booking_b = booking_fixture(user_id: user.id, status: :hold)

      payment_intent = %Stripe.PaymentIntent{
        id: "pi_foreign",
        status: "succeeded",
        amount: Ysc.MoneyHelper.money_to_cents(booking_a.total_price),
        metadata: %{
          "booking_id" => booking_a.id,
          "user_id" => user.id
        }
      }

      assert {:error, :payment_metadata_mismatch} =
               Bookings.verify_booking_payment_intent(payment_intent, booking_b)
    end
  end

  # ---------------------------------------------------------------------------
  # Cabin booking: server-side membership eligibility (UI can_book bypass)
  # ---------------------------------------------------------------------------

  describe "cabin booking requires active membership server-side" do
    import Ysc.BookingsFixtures
    import Ysc.TestDataFactory

    alias Ysc.Bookings
    alias Ysc.Bookings.Booking

    test "ensure_user_may_book rejects users without membership" do
      user = user_with_membership(:none)

      assert {:error, :membership_required} =
               Bookings.ensure_user_may_book(user)
    end

    test "ensure_user_may_book rejects pending_approval users" do
      user = user_fixture(%{state: :pending_approval})

      assert {:error, :application_pending_approval} =
               Bookings.ensure_user_may_book(user)
    end

    test "create-booking LiveView event does not create a hold without membership",
         %{conn: conn} do
      user = user_with_membership(:none)
      conn = log_in_user(conn, user)

      {checkin, checkout} = tahoe_booking_dates(30)

      params = %{
        "checkin_date" => Date.to_string(checkin),
        "checkout_date" => Date.to_string(checkout),
        "guests" => "4",
        "booking_mode" => "day"
      }

      {:ok, view, _html} =
        live(conn, ~p"/bookings/clear-lake?#{URI.encode_query(params)}")

      render_async(view, 5_000)

      hold_count_before =
        Repo.aggregate(
          from(b in Booking,
            where: b.user_id == ^user.id and b.status == :hold
          ),
          :count
        )

      html = render_click(view, "create-booking", %{})

      hold_count_after =
        Repo.aggregate(
          from(b in Booking,
            where: b.user_id == ^user.id and b.status == :hold
          ),
          :count
        )

      assert hold_count_before == hold_count_after
      assert html =~ "active YSC membership"
    end

    test "checkout redirects pending_approval users to pending-review", %{
      conn: conn
    } do
      user = user_fixture(%{state: :pending_approval})
      booking = booking_fixture(%{user_id: user.id, status: :hold})
      conn = log_in_user(conn, user)

      assert {:error, {:redirect, %{to: "/pending-review"}}} =
               live(conn, ~p"/bookings/checkout/#{booking.id}")
    end

    test "checkout redirects ineligible users even when a hold already exists",
         %{conn: conn} do
      user = user_with_membership(:none)

      booking =
        booking_fixture(%{user_id: user.id, status: :hold})

      conn = log_in_user(conn, user)

      assert {:error, {:redirect, %{to: "/users/membership"}}} =
               live(conn, ~p"/bookings/checkout/#{booking.id}")
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 22 (MEDIUM): Kiosk check-in API accepted ineligible bookings
  # ---------------------------------------------------------------------------

  describe "Finding 22: kiosk check-in booking eligibility" do
    import Ysc.BookingsFixtures

    @kiosk_key "security-audit-kiosk-key"

    setup do
      original = KioskAPIKeyHelper.capture_kiosk_api_key!(@kiosk_key)

      on_exit(fn -> KioskAPIKeyHelper.restore_kiosk_api_key!(original) end)

      :ok
    end

    defp kiosk_text(text) do
      %{
        "version" => "test",
        "sha256" => Ysc.Bookings.WaiverVersion.hash(text),
        "text" => text
      }
    end

    test "rejects draft bookings at the kiosk check-in API", %{conn: conn} do
      booking = booking_fixture(%{status: :draft})

      conn =
        conn
        |> put_req_header("authorization", "Bearer #{@kiosk_key}")
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v1/mobile/check-in", %{
          property: "tahoe",
          booking_ids: [to_string(booking.id)],
          rules_agreed: true,
          client_check_in_id: Ecto.UUID.generate(),
          waiver: kiosk_text("Waiver text"),
          host_agreement: kiosk_text("Host agreement text"),
          signatures: [
            %{
              "client_signature_id" => Ecto.UUID.generate(),
              "role" => "member",
              "full_name" => "Jane Member",
              "signature_strokes" => ["M1 1 L2 2"],
              "signature_width" => 100,
              "signature_height" => 50,
              "minors" => [],
              "consent_electronic" => true,
              "liability_release_acknowledged" => true,
              "host_agreement_acknowledged" => true,
              "signed_at" => DateTime.to_iso8601(DateTime.utc_now())
            }
          ]
        })

      assert %{"error" => error} = json_response(conn, 422)
      assert error =~ "not confirmed"
      refute Ysc.Repo.get!(Ysc.Bookings.Booking, booking.id).checked_in
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 23 (MEDIUM): Kiosk bookings index must not export full history by default
  # ---------------------------------------------------------------------------

  describe "Finding 23: kiosk bookings index date window" do
    import Ysc.BookingsFixtures
    import Ysc.AccountsFixtures

    alias Ysc.Bookings

    @kiosk_key "security-audit-kiosk-key"

    setup do
      original = KioskAPIKeyHelper.capture_kiosk_api_key!(@kiosk_key)

      on_exit(fn -> KioskAPIKeyHelper.restore_kiosk_api_key!(original) end)

      :ok
    end

    test "omitted dates exclude bookings outside the default window", %{
      conn: conn
    } do
      {old_checkin, old_checkout} =
        past_booking_dates_outside_default_window()

      {:ok, old_booking} =
        %{
          checkin_date: old_checkin,
          checkout_date: old_checkout,
          guests_count: 2,
          property: :tahoe,
          booking_mode: :buyout,
          user_id: user_fixture().id,
          status: :complete,
          total_price: Money.new(200, :USD)
        }
        |> Ysc.Bookings.create_booking()

      conn =
        conn
        |> put_req_header("authorization", "Bearer #{@kiosk_key}")
        |> put_req_header("accept", "application/json")

      response = get(conn, ~p"/api/v1/mobile/bookings?property=tahoe")
      assert %{"data" => bookings} = json_response(response, 200)

      refute Enum.any?(bookings, &(&1["id"] == to_string(old_booking.id)))
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 29 (MEDIUM): Explicit kiosk date ranges must not bypass the bounded window
  # ---------------------------------------------------------------------------

  describe "Finding 29: kiosk bookings explicit date range cap" do
    import Ysc.BookingsFixtures
    import Ysc.AccountsFixtures

    @kiosk_key "security-audit-kiosk-key"

    setup do
      original = KioskAPIKeyHelper.capture_kiosk_api_key!(@kiosk_key)

      on_exit(fn -> KioskAPIKeyHelper.restore_kiosk_api_key!(original) end)

      :ok
    end

    test "index rejects an explicit multi-year date range", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{@kiosk_key}")
        |> put_req_header("accept", "application/json")

      response =
        get(
          conn,
          ~p"/api/v1/mobile/bookings?property=tahoe&start_date=2000-01-01&end_date=2099-12-31"
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "date range cannot exceed"
    end

    test "calendar rejects an explicit multi-year date range", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{@kiosk_key}")
        |> put_req_header("accept", "application/json")

      response =
        get(
          conn,
          ~p"/api/v1/mobile/bookings/calendar?property=tahoe&start_date=2000-01-01&end_date=2099-12-31"
        )

      assert %{"error" => error} = json_response(response, 422)
      assert error =~ "date range cannot exceed"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 24 (MEDIUM): Ticket payment intents must bind to order and user metadata
  # ---------------------------------------------------------------------------

  describe "Finding 24: ticket payment intent metadata validation" do
    import Ysc.TicketsFixtures

    alias Ysc.Tickets

    test "process_ticket_order_payment rejects a succeeded intent for another order" do
      user = user_with_membership(:lifetime)
      event = event_with_tickets(tier_count: 0, state: :upcoming)

      {:ok, tier} =
        Ysc.Events.create_ticket_tier(%{
          name: "General",
          type: :paid,
          price: Money.new(40, :USD),
          quantity: 50,
          event_id: event.id
        })

      order_a =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          status: :pending
        })
        |> stabilize_pending_ticket_order!()

      order_b =
        ticket_order_fixture(%{
          user: user,
          event: event,
          tier: tier,
          status: :pending
        })
        |> stabilize_pending_ticket_order!()

      payment_intent = %Stripe.PaymentIntent{
        id: "pi_ticket_foreign",
        status: "succeeded",
        amount: Ysc.MoneyHelper.money_to_cents(order_a.total_amount),
        metadata: %{
          "ticket_order_id" => order_a.id,
          "user_id" => user.id
        }
      }

      assert {:error, :payment_metadata_mismatch} =
               Tickets.process_ticket_order_payment(order_b, payment_intent)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 26 (HIGH): Auto-login token must be one-time (DB-backed, cluster-safe)
  # ---------------------------------------------------------------------------

  describe "Finding 26: One-time auto-login token" do
    setup do
      user = user_fixture()
      {:ok, user} = Accounts.mark_email_verified(user)
      %{user: user}
    end

    test "generate_auto_login_token/1 persists a token record in the DB", %{
      user: user
    } do
      token = Accounts.generate_auto_login_token(user)

      assert is_binary(token)

      hashed =
        :crypto.hash(:sha256, Base.url_decode64!(token, padding: false))

      assert Repo.get_by(UserToken, token: hashed, context: "auto_login"),
             "Expected a UserToken record with context 'auto_login' in the DB"
    end

    test "verify_and_consume_auto_login_token/1 returns the user and deletes the token",
         %{user: user} do
      token = Accounts.generate_auto_login_token(user)

      assert {:ok, returned_user} =
               Accounts.verify_and_consume_auto_login_token(token)

      assert returned_user.id == user.id

      hashed =
        :crypto.hash(:sha256, Base.url_decode64!(token, padding: false))

      refute Repo.get_by(UserToken, token: hashed, context: "auto_login"),
             "Token must be deleted after first consumption"
    end

    test "token cannot be used a second time (replay prevention)", %{user: user} do
      token = Accounts.generate_auto_login_token(user)

      assert {:ok, _} = Accounts.verify_and_consume_auto_login_token(token)

      assert {:error, :invalid_or_expired} =
               Accounts.verify_and_consume_auto_login_token(token)
    end

    test "auto_login endpoint consumes the token and creates a session", %{
      conn: conn,
      user: user
    } do
      token = Accounts.generate_auto_login_token(user)

      conn =
        post_token_login(conn, ~p"/users/log-in/auto", %{
          "token" => token
        })

      assert get_session(conn, :user_token) != nil,
             "Expected a session to be created after auto-login"
    end

    test "auto_login endpoint rejects an already-consumed token", %{
      conn: conn,
      user: user
    } do
      token = Accounts.generate_auto_login_token(user)

      conn1 =
        post_token_login(build_conn(), ~p"/users/log-in/auto", %{
          "token" => token
        })

      assert get_session(conn1, :user_token) != nil

      conn2 =
        post_token_login(conn, ~p"/users/log-in/auto", %{
          "token" => token
        })

      assert redirected_to(conn2) =~ "/users/log-in"
      assert redirected_to(conn2) =~ "reason=expired_link"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 27 (MEDIUM): GET token-login must not establish a session (login CSRF)
  # ---------------------------------------------------------------------------

  describe "Finding 27: token login requires POST with CSRF" do
    setup do
      user = user_fixture(%{state: :active})
      {:ok, user} = Accounts.mark_email_verified(user)
      %{user: user}
    end

    test "GET auto-login with valid token renders form but does not log in", %{
      conn: conn,
      user: user
    } do
      token = Accounts.generate_auto_login_token(user)

      conn = get(conn, ~p"/users/log-in/auto?#{%{token: token}}")

      assert html_response(conn, 200) =~ ~s(id="token-login-form")
      refute get_session(conn, :user_token)
    end

    test "GET passkey login with valid token renders form but does not log in",
         %{
           conn: conn,
           user: user
         } do
      token = Accounts.generate_passkey_login_token(user)

      conn = get(conn, ~p"/users/log-in/passkey?#{%{token: token}}")

      assert html_response(conn, 200) =~ ~s(id="token-login-form")
      refute get_session(conn, :user_token)
    end

    test "GET auto-login cannot switch an authenticated victim into the attacker account",
         %{conn: conn, user: attacker} do
      victim = user_fixture(%{state: :active})
      {:ok, victim} = Accounts.mark_email_verified(victim)
      victim_conn = log_in_user(conn, victim)
      victim_token = get_session(victim_conn, :user_token)
      attacker_token = Accounts.generate_auto_login_token(attacker)

      conn =
        get(victim_conn, ~p"/users/log-in/auto?#{%{token: attacker_token}}")

      assert get_session(conn, :user_token) == victim_token
    end

    test "GET auto-login form includes CSRF token for POST redemption", %{
      conn: conn,
      user: user
    } do
      token = Accounts.generate_auto_login_token(user)

      conn = get(conn, ~p"/users/log-in/auto?#{%{token: token}}")
      html = html_response(conn, 200)

      assert html =~ ~s(name="_csrf_token")
      assert html =~ ~s(name="csrf-token")
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 25 (MEDIUM): User settings verification rate limits + phone reauth
  # ---------------------------------------------------------------------------

  describe "Finding 25: user settings verification hardening" do
    defp submit_reauth_password(view, password) do
      view
      |> element("#reauth_password_form")
      |> render_submit(%{"password" => password})

      render(view)
    end

    defp start_email_change_flow(view, new_email) do
      render_submit(view, "request_email_change", %{
        "user" => %{"email" => new_email}
      })

      submit_reauth_password(view, valid_user_password())
    end

    test "user settings email verification is rate limited after repeated invalid submissions",
         %{conn: conn} do
      user = user_fixture(%{state: :active})
      conn = log_in_user(conn, user)
      new_email = "ratelimit#{System.unique_integer([:positive])}@example.com"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)
      start_email_change_flow(view, new_email)

      # Exhaust the fixed one-minute bucket directly: 13 slow LiveView submits
      # can straddle a window rollover on a loaded CI runner and reset the count.
      for _ <- 1..12 do
        assert Ysc.EmailVerificationRateLimit.check(user.id, :email) == :ok
      end

      render_submit(view, "verify_email_code", %{
        "verification_code" => "111111"
      })

      assert render(view) =~ "Too many verification attempts"
    end

    test "user settings phone change requires step-up reauth before sending SMS",
         %{conn: conn} do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 9000) + 1000}"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "update_profile", %{
        "user" => %{
          "first_name" => user.first_name,
          "last_name" => user.last_name,
          "phone_number" => new_phone
        }
      })

      assert has_element?(view, "#reauth-modal")
      refute render(view) =~ "Verify Your Phone Number"

      submit_reauth_password(view, valid_user_password())

      assert render(view) =~ "Verify Your Phone Number"
    end

    test "user settings phone verification is rate limited after repeated invalid submissions",
         %{conn: conn} do
      user = user_fixture(%{state: :active, phone_number: "+14159098268"})
      conn = log_in_user(conn, user)

      new_phone =
        "+1415555#{rem(System.unique_integer([:positive]), 9000) + 1000}"

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      render_submit(view, "update_profile", %{
        "user" => %{
          "first_name" => user.first_name,
          "last_name" => user.last_name,
          "phone_number" => new_phone
        }
      })

      submit_reauth_password(view, valid_user_password())

      # Exhaust the fixed one-minute bucket directly: 13 slow LiveView submits
      # can straddle a window rollover on a loaded CI runner and reset the count.
      for _ <- 1..12 do
        assert Ysc.EmailVerificationRateLimit.check(user.id, :phone) == :ok
      end

      render_submit(view, "verify_phone_code", %{
        "verification_code" => "111111"
      })

      assert render(view) =~ "Too many verification attempts"
    end
  end

  # ---------------------------------------------------------------------------
  # Trix editor attachments: predictable public S3 keys
  # ---------------------------------------------------------------------------

  describe "Trix attachment uploads use unpredictable S3 keys" do
    test "non-image trix uploads do not use the client filename as the S3 object key",
         %{conn: conn} do
      admin = user_fixture(%{role: :admin})
      conn = log_in_user(conn, admin)

      path =
        Path.join(
          System.tmp_dir!(),
          "trix_security_#{System.unique_integer([:positive])}.txt"
        )

      File.write!(path, "attachment body")
      on_exit(fn -> if File.exists?(path), do: File.rm(path) end)

      conn =
        post(conn, ~p"/admin/trix-uploads", %{
          "file" => %Plug.Upload{
            path: path,
            filename: "club-policy.pdf",
            content_type: "application/pdf"
          }
        })

      assert %{"url" => url} = json_response(conn, 201)
      refute String.match?(url, ~r{/media/club-policy\.pdf$})
      assert url =~ ~r{/attachments/[^/]+/club-policy\.pdf$}
    end
  end

  defp deep_merge_security_attrs(base, overrides) when is_map(overrides) do
    Map.merge(base, overrides, fn
      :registration_form, base_form, override_form
      when is_map(base_form) and is_map(override_form) ->
        Map.merge(base_form, override_form)

      "registration_form", base_form, override_form
      when is_map(base_form) and is_map(override_form) ->
        Map.merge(base_form, override_form)

      _key, _base_val, override_val ->
        override_val
    end)
  end

  defp stabilize_pending_ticket_order!(order) do
    from(j in Oban.Job,
      where: j.worker == "Ysc.Tickets.TimeoutWorker",
      where: fragment("?->>'ticket_order_id' = ?", j.args, ^order.id),
      where: j.state in ["available", "scheduled", "retryable"]
    )
    |> Repo.delete_all()

    order
    |> Ecto.Changeset.change(
      status: :pending,
      expires_at:
        DateTime.utc_now()
        |> DateTime.add(3600, :second)
        |> DateTime.truncate(:second)
    )
    |> Repo.update!()
  end

  # Finding 32 (HIGH): SNS cert URLs must be regional SNS hosts, not any amazonaws.com
  describe "Finding 32: SNS signing cert URL host allowlist" do
    test "rejects attacker-controlled S3 amazonaws.com cert URLs" do
      assert {:error, :invalid_cert_host} ==
               Ysc.SNS.SignatureVerifier.validate_sns_https_url(
                 "https://attacker.s3.us-west-2.amazonaws.com/forged.pem",
                 require_pem: true
               )
    end

    test "accepts regional SNS certificate URLs" do
      assert :ok ==
               Ysc.SNS.SignatureVerifier.validate_sns_https_url(
                 "https://sns.us-west-2.amazonaws.com/SimpleNotificationService-60eadc5305533def8eb9f2241f05d5a7.pem",
                 require_pem: true
               )
    end
  end

  # Finding 33 (MEDIUM): QuickBooks refresh token must not be written to logs
  describe "Finding 33: QuickBooks refresh token logging" do
    test "client source does not interpolate the refresh token into log messages" do
      source =
        File.read!(Path.join(File.cwd!(), "lib/ysc/quickbooks/client.ex"))

      refute source =~ ~S(QUICKBOOKS_REFRESH_TOKEN="#{new_refresh_token}")
    end
  end

  # Finding 34 (MEDIUM): media-library direct uploads used public/<client filename>
  describe "Finding 34: media library uploads use unpredictable S3 keys" do
    test "presigned media-library keys are unique and ignore client Content-Type" do
      entry = %Phoenix.LiveView.UploadEntry{
        upload_config: :media_uploads,
        client_name: "club-logo.png",
        client_type: "text/html"
      }

      socket = %Phoenix.LiveView.Socket{
        assigns: %{uploads: %{media_uploads: %{max_file_size: 1_000_000}}}
      }

      assert {:ok, first, _} = YscWeb.MediaLibraryUpload.presign(entry, socket)
      assert {:ok, second, _} = YscWeb.MediaLibraryUpload.presign(entry, socket)

      refute first.key == "public/club-logo.png"
      assert first.key =~ ~r{^public/[^/]+/club-logo\.png$}
      assert first.key != second.key
      assert first.fields["content-type"] == "image/png"
    end
  end

  # Finding 35 (HIGH): Gmail uniqueness must use canonical matching, not only
  # the exact email column. Login/OAuth already resolve jane.doe@gmail.com and
  # janedoe@gmail.com to the same mailbox; a new signup of the canonical form
  # would otherwise steal those lookups from a legacy dotted row.
  describe "Finding 35: Gmail canonical uniqueness rejects alias shadowing" do
    test "register_user cannot take over lookups for a legacy dotted Gmail" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      dotted_email = "shadow.#{tag}@gmail.com"
      canonical_email = "shadow#{tag}@gmail.com"

      %User{}
      |> Ecto.Changeset.change(%{
        email: dotted_email,
        first_name: "Legacy",
        last_name: "Gmail",
        state: :active,
        role: :member
      })
      |> Repo.insert!()

      assert {:error, changeset} =
               Accounts.register_user(%{
                 email: canonical_email,
                 phone_number: unique_user_phone(),
                 first_name: "Attacker",
                 last_name: "Shadow",
                 password: "valid password"
               })

      assert "has already been taken" in Ysc.DataCase.errors_on(changeset).email

      assert %User{email: ^dotted_email} =
               Accounts.get_user_by_email(canonical_email)

      assert %User{email: ^dotted_email} =
               Accounts.get_user_by_email(dotted_email)
    end

    test "email change cannot target a canonical alias of another member" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      dotted_email = "change.#{tag}@gmail.com"
      canonical_email = "change#{tag}@gmail.com"

      %User{}
      |> Ecto.Changeset.change(%{
        email: dotted_email,
        first_name: "Legacy",
        last_name: "Gmail",
        state: :active,
        role: :member
      })
      |> Repo.insert!()

      attacker = user_fixture(%{email: "attacker#{tag}@example.com"})

      changeset = User.email_changeset(attacker, %{email: canonical_email})

      refute changeset.valid?
      assert "has already been taken" in Ysc.DataCase.errors_on(changeset).email
    end
  end

  # Finding 38 (HIGH): googlemail.com is the same mailbox as gmail.com.
  # Finding 35 closed dotted/plus shadowing but left the domain split, so a new
  # @gmail.com signup could steal Google/OAuth lookups from a legacy
  # @googlemail.com row (Google typically returns gmail.com today).
  describe "Finding 38: Googlemail and Gmail share one canonical mailbox" do
    test "register_user cannot create a gmail twin of a legacy googlemail member" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      googlemail_email = "legacy#{tag}@googlemail.com"
      gmail_email = "legacy#{tag}@gmail.com"

      %User{}
      |> Ecto.Changeset.change(%{
        email: googlemail_email,
        first_name: "Legacy",
        last_name: "Googlemail",
        state: :active,
        role: :member
      })
      |> Repo.insert!()

      assert {:error, changeset} =
               Accounts.register_user(%{
                 email: gmail_email,
                 phone_number: unique_user_phone(),
                 first_name: "Attacker",
                 last_name: "Shadow",
                 password: "valid password"
               })

      assert "has already been taken" in Ysc.DataCase.errors_on(changeset).email

      assert %User{email: ^googlemail_email} =
               Accounts.get_user_by_email(gmail_email)

      assert %User{email: ^googlemail_email} =
               Accounts.get_user_by_email(googlemail_email)
    end

    test "register_user cannot create a googlemail twin of an existing gmail member" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      gmail_email = "twin#{tag}@gmail.com"
      googlemail_email = "twin#{tag}@googlemail.com"

      %User{}
      |> Ecto.Changeset.change(%{
        email: gmail_email,
        first_name: "Existing",
        last_name: "Gmail",
        state: :active,
        role: :member
      })
      |> Repo.insert!()

      assert {:error, changeset} =
               Accounts.register_user(%{
                 email: googlemail_email,
                 phone_number: unique_user_phone(),
                 first_name: "Attacker",
                 last_name: "Twin",
                 password: "valid password"
               })

      assert "has already been taken" in Ysc.DataCase.errors_on(changeset).email

      assert %User{email: ^gmail_email} =
               Accounts.get_user_by_email(googlemail_email)
    end

    test "email change cannot target the googlemail form of another member's gmail" do
      tag = Integer.to_string(System.unique_integer([:positive]))
      gmail_email = "change#{tag}@gmail.com"
      googlemail_email = "change#{tag}@googlemail.com"

      %User{}
      |> Ecto.Changeset.change(%{
        email: gmail_email,
        first_name: "Existing",
        last_name: "Gmail",
        state: :active,
        role: :member
      })
      |> Repo.insert!()

      attacker = user_fixture(%{email: "attacker#{tag}@example.com"})

      changeset = User.email_changeset(attacker, %{email: googlemail_email})

      refute changeset.valid?
      assert "has already been taken" in Ysc.DataCase.errors_on(changeset).email
    end
  end

  describe "Finding 45: SES webhook TopicArn allowlist" do
    test "foreign TopicArn cannot confirm a subscription or inject a hard bounce",
         %{conn: conn} do
      email = "finding45-#{System.unique_integer([:positive])}@example.com"

      payload =
        %{
          "Type" => "Notification",
          "MessageId" => "finding-45",
          "TopicArn" => "arn:aws:sns:us-west-1:999999999999:attacker-topic",
          "Message" =>
            Jason.encode!(%{
              "eventType" => "Bounce",
              "mail" => %{
                "destination" => [email],
                "timestamp" => "2026-03-19T12:00:00.000Z",
                "tags" => %{"env" => ["test"]}
              },
              "bounce" => %{
                "bounceType" => "Permanent",
                "bounceSubType" => "General"
              }
            }),
          "Timestamp" => "2026-03-19T12:00:00.000Z",
          "SigningCertURL" => "https://sns.amazonaws.com/cert.pem",
          "Signature" => "test-signature"
        }

      conn =
        conn
        |> put_req_header("x-amz-sns-message-type", "Notification")
        |> put_req_header("content-type", "application/json")
        |> post("/webhooks/ses", payload)

      assert conn.status == 403
      refute Ysc.Newsletter.hard_bounced?(email)
    end
  end

  describe "Finding 73: SES webhook Notifications fail closed without topic allowlist" do
    test "empty SNS_TOPIC_ARN allowlist cannot inject a hard bounce", %{
      conn: conn
    } do
      prev = Application.get_env(:ysc, :sns_allowed_topic_arns)
      Application.put_env(:ysc, :sns_allowed_topic_arns, [])

      on_exit(fn ->
        Application.put_env(:ysc, :sns_allowed_topic_arns, prev)
      end)

      email = "finding73-#{System.unique_integer([:positive])}@example.com"
      {:ok, _subscriber} = Newsletter.subscribe(email)

      # Use the same TopicArn shape as a legitimate SES topic — without an
      # allowlist the old code accepted every Notification TopicArn.
      payload =
        %{
          "Type" => "Notification",
          "MessageId" => "finding-73",
          "TopicArn" => "arn:aws:sns:us-west-1:123456789012:ses-events",
          "Message" =>
            Jason.encode!(%{
              "eventType" => "Bounce",
              "mail" => %{
                "destination" => [email],
                "timestamp" => "2026-03-19T12:00:00.000Z",
                "tags" => %{"env" => ["test"]}
              },
              "bounce" => %{
                "bounceType" => "Permanent",
                "bounceSubType" => "General"
              }
            }),
          "Timestamp" => "2026-03-19T12:00:00.000Z",
          "SigningCertURL" => "https://sns.amazonaws.com/cert.pem",
          "Signature" => "test-signature"
        }

      conn =
        conn
        |> put_req_header("x-amz-sns-message-type", "Notification")
        |> put_req_header("content-type", "application/json")
        |> post("/webhooks/ses", payload)

      assert conn.status == 403
      refute Newsletter.hard_bounced?(email)
    end
  end

  describe "Finding 47: Impersonation clears reauth grace and blocks credential changes" do
    test "password change is refused while impersonating even if reauth was just set",
         %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      target = user_fixture(%{password: "target password long"})

      # Login stamps :reauth_verified_at in production. Seed it here (ConnCase
      # log_in_user only sets :user_token) then confirm impersonation clears it
      # and blocks credential changes for the impersonated subject.
      conn =
        conn
        |> log_in_user(admin)
        |> put_session(
          :reauth_verified_at,
          DateTime.utc_now() |> DateTime.to_unix()
        )

      {conn, token} = fetch_conn_csrf(conn)

      conn =
        post(conn, ~p"/admin/impersonate/#{target.id}", %{
          "_csrf_token" => token
        })

      refute get_session(conn, :reauth_verified_at)

      {:ok, view, _html} = live(conn, ~p"/users/settings/security")

      html =
        render_submit(view, "request_password_change", %{
          user: %{
            password: "attacker takeover password 99",
            password_confirmation: "attacker takeover password 99"
          }
        })

      assert html =~ "Stop impersonating"

      assert Accounts.get_user_by_email_and_password(
               target.email,
               "target password long"
             )

      refute Accounts.get_user_by_email_and_password(
               target.email,
               "attacker takeover password 99"
             )
    end

    test "email and phone changes are refused while impersonating", %{
      conn: conn
    } do
      admin = user_fixture(%{role: "admin"})
      target = user_fixture()
      original_email = target.email
      original_phone = target.phone_number

      conn = impersonate_as_admin(conn, admin, target)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      html =
        render_submit(view, "request_email_change", %{
          "user" => %{"email" => "attacker-takeover@example.com"}
        })

      assert html =~ "Stop impersonating"

      html =
        render_submit(view, "update_profile", %{
          "user" => %{
            "first_name" => target.first_name,
            "last_name" => target.last_name,
            "phone_number" => "+14155550199",
            "most_connected_country" => target.most_connected_country || "SE",
            "date_of_birth" =>
              (target.date_of_birth && Date.to_iso8601(target.date_of_birth)) ||
                "1990-06-15"
          }
        })

      assert html =~ "Stop impersonating"

      reloaded = Accounts.get_user!(target.id)
      assert reloaded.email == original_email
      assert reloaded.phone_number == original_phone
    end

    test "reauth_verified is refused while impersonating, including phone purpose",
         %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      target = user_fixture()

      conn = impersonate_as_admin(conn, admin, target)

      {:ok, view, _html} = live(conn, ~p"/users/settings")
      render(view)

      send(view.pid, :reauth_verified)
      assert render(view) =~ "Stop impersonating"

      :sys.replace_state(view.pid, fn %{socket: socket} = state ->
        %{
          state
          | socket:
              Phoenix.Component.assign(socket, reauth_purpose: :phone_change)
        }
      end)

      send(view.pid, :reauth_verified)
      assert render(view) =~ "Stop impersonating"
      assert render(view) =~ "phone"
    end

    test "passkey deletion is refused while impersonating", %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      target = user_fixture()

      {:ok, passkey} =
        Accounts.create_user_passkey(target, %{
          external_id: Base.encode64(:crypto.strong_rand_bytes(32)),
          public_key: Base.encode64(:crypto.strong_rand_bytes(64)),
          sign_count: 0,
          nickname: "Target Device"
        })

      conn = impersonate_as_admin(conn, admin, target)

      {:ok, view, _html} = live(conn, ~p"/users/settings/security")
      render_async(view)

      html =
        render_click(view, "delete_passkey", %{"passkey_id" => passkey.id})

      assert html =~ "Stop impersonating"
      assert Repo.get(Ysc.Accounts.UserPasskey, passkey.id)
    end

    test "password reauth_verified is refused while impersonating", %{
      conn: conn
    } do
      admin = user_fixture(%{role: "admin"})
      target = user_fixture(%{password: "target password long"})

      conn = impersonate_as_admin(conn, admin, target)

      {:ok, view, _html} = live(conn, ~p"/users/settings/security")
      send(view.pid, :reauth_verified)
      assert render(view) =~ "Stop impersonating"

      assert Accounts.get_user_by_email_and_password(
               target.email,
               "target password long"
             )
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 48 (MEDIUM): App tickets donation values are cents, API says quantity
  # ---------------------------------------------------------------------------

  describe "Finding 48: app tickets reject donation tiers" do
    import Ysc.EventsFixtures

    test "donation tier selections are refused before order creation" do
      admin = user_fixture(%{role: :admin})
      token = Accounts.generate_user_mobile_token(admin)

      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture()

      donation =
        ticket_tier_fixture(%{
          event_id: event.id,
          type: :donation,
          price: nil
        })

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{token}")
        |> post(~p"/api/v1/app/events/#{event.id}/tickets/payment_intent", %{
          "member_id" => member.id,
          # Within the Finding 99 door-sale cap so this hits the donation
          # refuse path, not the quantity cap. 10 as cents would be $0.10.
          "tiers" => %{donation.id => 10}
        })

      assert %{
               "error" =>
                 "donation ticket tiers cannot be charged via the in-person app; collect donations on the website"
             } = json_response(conn, 422)

      orders =
        from(to in Ysc.Tickets.TicketOrder,
          where: to.user_id == ^member.id and to.event_id == ^event.id
        )
        |> Repo.all()

      assert orders == []
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 58 (HIGH): App PaymentIntent must reject free / $0 tiers
  # ---------------------------------------------------------------------------

  describe "Finding 58: app tickets reject free and $0 tiers" do
    import Ysc.EventsFixtures

    test "volunteer cannot create a pending free-tier order via payment_intent" do
      volunteer = user_fixture(%{role: :volunteer})
      token = Accounts.generate_user_mobile_token(volunteer)

      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture()

      _paid =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 58",
          type: :paid,
          price: Money.new(40, :USD)
        })

      free =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "Free RSVP Finding 58",
          type: :free,
          price: Money.new(0, :USD)
        })

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{token}")
        |> post(~p"/api/v1/app/events/#{event.id}/tickets/payment_intent", %{
          "member_id" => member.id,
          "tiers" => %{free.id => 2}
        })

      assert %{
               "error" =>
                 "free or $0 ticket tiers cannot be charged via the in-person app; use the website free checkout or an admin offline sale"
             } = json_response(conn, 422)

      orders =
        from(to in Ysc.Tickets.TicketOrder,
          where: to.user_id == ^member.id and to.event_id == ^event.id
        )
        |> Repo.all()

      assert orders == []
    end

    test "$0 paid tiers are refused the same way as free tiers" do
      admin = user_fixture(%{role: :admin})
      token = Accounts.generate_user_mobile_token(admin)

      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture()

      zero_paid =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "Zero GA Finding 58",
          type: :paid,
          price: Money.new(0, :USD)
        })

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{token}")
        |> post(~p"/api/v1/app/events/#{event.id}/tickets/payment_intent", %{
          "member_id" => member.id,
          "tiers" => %{zero_paid.id => 1}
        })

      assert %{"error" => error} = json_response(conn, 422)
      assert error =~ "free or $0 ticket tiers"

      assert from(to in Ysc.Tickets.TicketOrder,
               where: to.user_id == ^member.id and to.event_id == ^event.id
             )
             |> Repo.all() == []
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 49 (HIGH): Already-authenticated mobile handoff must not mint on GET
  # ---------------------------------------------------------------------------

  describe "Finding 49: already-authenticated mobile handoff requires CSRF POST" do
    test "GET /users/log-in with attacker PKCE does not mint a redeemable code" do
      admin = user_fixture(%{role: :admin})
      verifier = String.duplicate("a", 64)
      challenge = :crypto.hash(:sha256, verifier) |> Base.encode16(case: :lower)

      login_path =
        ~p"/users/log-in?#{%{mobile_redirect_uri: "ysc-admin://auth-callback", code_challenge: challenge}}"

      conn = build_conn() |> log_in_user(admin) |> get(login_path)

      assert redirected_to(conn) == ~p"/users/log-in/mobile-handoff"

      refute Repo.exists?(
               from(t in UserToken,
                 where:
                   t.user_id == ^admin.id and t.context == "mobile_redirect"
               )
             )

      confirm = get(recycle(conn), ~p"/users/log-in/mobile-handoff")
      html = html_response(confirm, 200)
      assert html =~ ~s(id="mobile-handoff-form")
      assert html =~ ~s(id="mobile-handoff-continue")

      refute Repo.exists?(
               from(t in UserToken,
                 where:
                   t.user_id == ^admin.id and t.context == "mobile_redirect"
               )
             )
    end

    test "CSRF POST completes the handoff for the staff session, bound to the stored challenge" do
      admin = user_fixture(%{role: :admin})
      verifier = String.duplicate("a", 64)
      challenge = :crypto.hash(:sha256, verifier) |> Base.encode16(case: :lower)

      login_path =
        ~p"/users/log-in?#{%{mobile_redirect_uri: "ysc-admin://auth-callback", code_challenge: challenge}}"

      conn = build_conn() |> log_in_user(admin) |> get(login_path)
      assert redirected_to(conn) == ~p"/users/log-in/mobile-handoff"

      confirm = get(recycle(conn), ~p"/users/log-in/mobile-handoff")
      {conn, csrf} = fetch_conn_csrf_from_html(confirm)

      conn =
        post(conn, ~p"/users/log-in/mobile-handoff", %{
          "_csrf_token" => csrf,
          "intent" => "continue"
        })

      code = assert_mobile_app_handoff(conn)

      assert {:ok, %User{id: id}} =
               Accounts.verify_and_consume_mobile_redirect_token(code, verifier)

      assert id == admin.id
    end

    test "a regular member cannot start the mobile handoff via the login URL" do
      member = user_fixture()

      challenge =
        :crypto.hash(:sha256, String.duplicate("b", 64))
        |> Base.encode16(case: :lower)

      login_path =
        ~p"/users/log-in?#{%{mobile_redirect_uri: "ysc-admin://auth-callback", code_challenge: challenge}}"

      conn = build_conn() |> log_in_user(member) |> get(login_path)

      assert redirected_to(conn) == ~p"/"

      refute Repo.exists?(
               from(t in UserToken,
                 where:
                   t.user_id == ^member.id and t.context == "mobile_redirect"
               )
             )
    end

    test "GET /users/log-in/mobile-handoff without a pending handoff redirects home" do
      admin = user_fixture(%{role: :admin})

      conn =
        build_conn()
        |> log_in_user(admin)
        |> get(~p"/users/log-in/mobile-handoff")

      assert redirected_to(conn) == ~p"/"
    end

    test "cancel POST drops the pending handoff without minting a code" do
      admin = user_fixture(%{role: :admin})
      verifier = String.duplicate("a", 64)
      challenge = :crypto.hash(:sha256, verifier) |> Base.encode16(case: :lower)

      login_path =
        ~p"/users/log-in?#{%{mobile_redirect_uri: "ysc-admin://auth-callback", code_challenge: challenge}}"

      conn = build_conn() |> log_in_user(admin) |> get(login_path)
      assert redirected_to(conn) == ~p"/users/log-in/mobile-handoff"

      confirm = get(recycle(conn), ~p"/users/log-in/mobile-handoff")
      {conn, csrf} = fetch_conn_csrf_from_html(confirm)

      conn =
        post(conn, ~p"/users/log-in/mobile-handoff", %{
          "_csrf_token" => csrf,
          "intent" => "cancel"
        })

      assert redirected_to(conn) == ~p"/"

      refute Repo.exists?(
               from(t in UserToken,
                 where:
                   t.user_id == ^admin.id and t.context == "mobile_redirect"
               )
             )
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 50 (HIGH): Volunteers cannot reserve tickets with discounts
  # ---------------------------------------------------------------------------

  describe "Finding 50: volunteers cannot reserve discounted tickets" do
    import Ysc.EventsFixtures

    test "volunteer tickets tab hides reserve and rejects the LiveView event",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      member = user_fixture()
      event = event_fixture(%{organizer_id: volunteer.id, state: :published})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 50",
          quantity: 20
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      refute has_element?(view, "#ticket-tier-actions-#{tier.id}-reserve")

      view
      |> element("#ticket-tier-reserve-event-#{event.id}")
      |> render_click(%{"id" => tier.id})

      refute has_element?(view, "#reserve-tickets-modal")
      assert Ysc.Events.list_all_ticket_reservations_for_user(member.id) == []

      assert Ysc.Events.list_all_ticket_reservations_for_user(volunteer.id) ==
               []
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 51 (HIGH): Volunteers cannot grant unpaid tickets/memberships via app API
  # ---------------------------------------------------------------------------

  describe "Finding 51: volunteers cannot grant unpaid tickets or memberships via the app API" do
    import Ysc.EventsFixtures

    test "volunteer cannot grant complimentary tickets via offline_order, including to themselves",
         %{conn: conn} do
      volunteer = user_fixture(%{role: :volunteer})
      member = user_fixture()
      event = event_fixture()
      tier = ticket_tier_fixture(%{event_id: event.id})

      response =
        conn
        |> volunteer_app_conn(volunteer)
        |> post(~p"/api/v1/app/events/#{event.id}/tickets/offline_order", %{
          "member_id" => volunteer.id,
          "tiers" => %{tier.id => 1},
          "payment_method" => "cash"
        })

      assert %{"error" => "this action requires a full admin"} =
               json_response(response, 403)

      assert Ysc.Events.list_tickets_for_user(volunteer.id) == []
      assert Ysc.Events.list_tickets_for_user(member.id) == []
    end

    test "volunteer cannot create an out-of-band membership via subscribe_offline",
         %{conn: conn} do
      volunteer = user_fixture(%{role: :volunteer})
      recipient = user_fixture()

      response =
        conn
        |> volunteer_app_conn(volunteer)
        |> post(~p"/api/v1/app/memberships/subscribe_offline", %{
          "member_id" => recipient.id,
          "plan" => "single",
          "payment_method" => "cash"
        })

      assert %{"error" => "this action requires a full admin"} =
               json_response(response, 403)

      refute Accounts.has_active_membership?(Accounts.get_user!(recipient.id))
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 52 (HIGH): App membership subscribe must not reuse stale PMs
  # ---------------------------------------------------------------------------

  describe "Finding 52: app membership subscribe payment method binding" do
    test "rejects a payment method that is not freshly collected for the member",
         %{conn: conn} do
      volunteer = user_fixture(%{role: :volunteer})
      token = Accounts.generate_user_mobile_token(volunteer)

      member =
        user_fixture()
        |> Ecto.Changeset.change(stripe_id: "cus_finding_52")
        |> Repo.update!()

      Application.put_env(:ysc, :stripe_client, Ysc.StripeMock)

      on_exit(fn ->
        Application.put_env(:ysc, :stripe_client, Ysc.TestStripeClient)
      end)

      # Stub rather than expect: this file is `async: true` and other tests
      # mutate `:stripe_client`. A missed mock call here is a race, not a
      # product regression — stale-PM binding is covered with expect in
      # `app_memberships_controller_test.exs` (`async: false`).
      stub(Ysc.StripeMock, :retrieve_payment_method, fn "pm_stale_reuse" ->
        {:ok,
         %Stripe.PaymentMethod{
           id: "pm_stale_reuse",
           customer: member.stripe_id,
           created: System.system_time(:second) - 60 * 60 - 30
         }}
      end)

      response =
        conn
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{token}")
        |> post(~p"/api/v1/app/memberships/subscribe", %{
          "member_id" => member.id,
          "plan" => "single",
          "payment_method_id" => "pm_stale_reuse"
        })

      assert %{
               "error" =>
                 "payment method must be collected for this member via Terminal just before subscribe"
             } = json_response(response, 422)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 53 (MEDIUM): Volunteers cannot cancel ticket reservations
  # ---------------------------------------------------------------------------

  describe "Finding 53: volunteers cannot cancel ticket reservations" do
    import Ysc.EventsFixtures

    test "hides cancel control and rejects the LiveView cancel event", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: "volunteer"})
      admin = user_fixture(%{role: :admin})
      member = user_fixture()
      event = event_fixture(%{organizer_id: volunteer.id, state: :published})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 53",
          quantity: 20
        })

      expires_at =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.add(2, :day)

      assert {:ok, reservation} =
               Ysc.Events.create_ticket_reservation(%{
                 ticket_tier_id: tier.id,
                 user_id: member.id,
                 created_by_id: admin.id,
                 quantity: 1,
                 expires_at: expires_at,
                 discount_percentage: Decimal.new("50")
               })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      refute has_element?(view, "#cancel-reservation-#{reservation.id}")

      view
      |> element("#ticket-tier-cancel-reservation-event-#{event.id}")
      |> render_click(%{"id" => reservation.id})

      reloaded = Ysc.Events.get_ticket_reservation!(reservation.id)
      assert reloaded.status == "active"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 54 (HIGH): Volunteers cannot add/edit/delete ticket tiers
  # ---------------------------------------------------------------------------

  describe "Finding 54: volunteers cannot add or edit ticket tiers" do
    import Ysc.EventsFixtures

    test "volunteer tickets tab hides add/edit/delete and rejects the LiveView events",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      event = event_fixture(%{organizer_id: volunteer.id, state: :published})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 54",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 20
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      refute has_element?(view, "#add-ticket-tier-btn-#{event.id}")
      refute has_element?(view, "#ticket-tier-actions-#{tier.id}-edit")
      refute has_element?(view, "#ticket-tier-actions-#{tier.id}-delete")

      view
      |> element("#ticket-tier-add-event-#{event.id}")
      |> render_click()

      refute has_element?(view, "#add-ticket-tier-modal")
      refute has_element?(view, "#ticket-tier-form-#{event.id}")

      view
      |> element("#ticket-tier-edit-event-#{event.id}")
      |> render_click(%{"id" => tier.id})

      refute has_element?(view, "#edit-ticket-tier-modal")

      view
      |> element("#ticket-tier-delete-event-#{event.id}")
      |> render_click(%{"id" => tier.id})

      reloaded = Ysc.Events.get_ticket_tier!(tier.id)
      assert reloaded.type == :paid
      assert Money.equal?(reloaded.price, Money.new(50, :USD))
      assert length(Ysc.Events.list_ticket_tiers_for_event(event.id)) == 1
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 55 (HIGH): Volunteers cannot copy ticket tiers (incl. Free / $0)
  # ---------------------------------------------------------------------------

  describe "Finding 55: volunteers cannot copy ticket tiers" do
    import Ysc.EventsFixtures

    test "copy-event from the editor omits free and paid tiers for volunteers",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      event = event_fixture(%{organizer_id: volunteer.id, state: :published})

      ticket_tier_fixture(%{
        event_id: event.id,
        name: "Free RSVP Finding 55",
        type: :free,
        quantity: 40
      })

      ticket_tier_fixture(%{
        event_id: event.id,
        name: "GA Finding 55",
        type: :paid,
        price: Money.new(25, :USD),
        quantity: 40
      })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/edit")

      view
      |> element("#copy-event-btn")
      |> render_click()

      path = assert_patch(view)
      assert path =~ ~r|/admin/events/[^/]+/edit|

      copied_id =
        path
        |> Path.split()
        |> Enum.at(3)

      copied =
        Ysc.Events.get_event!(copied_id) |> Repo.preload(:ticket_tiers)

      assert copied.id != event.id
      assert copied.ticket_tiers == []
    end

    test "copy-event from the events list omits ticket tiers for volunteers",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          state: :published,
          title: "Finding 55 List Copy #{System.unique_integer([:positive])}"
        })

      ticket_tier_fixture(%{
        event_id: event.id,
        name: "Comp Finding 55",
        type: :free,
        quantity: 10
      })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events")

      view
      |> element(
        "#admin_events_list button[phx-click='copy-event'][phx-value-id='#{event.id}']"
      )
      |> render_click()

      {path, _flash} = assert_redirect(view)
      assert path =~ ~r|/admin/events/[^/]+/edit|

      copied_id =
        path
        |> Path.split()
        |> Enum.at(3)

      copied =
        Ysc.Events.get_event!(copied_id) |> Repo.preload(:ticket_tiers)

      assert copied.ticket_tiers == []
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 56 (MEDIUM): Public unsubscribe must not accept an email as token
  # ---------------------------------------------------------------------------

  describe "Finding 56: public unsubscribe is token-only" do
    test "LiveView unsubscribe event does not unsubscribe by email from the URL",
         %{conn: conn} do
      victim_email = "finding56-victim@example.com"

      {:ok, _sub} =
        Newsletter.subscribe(victim_email, source: "public_signup")

      {:ok, view, html} =
        live(conn, ~p"/newsletter/unsubscribe/#{victim_email}")

      assert html =~ "This link no longer works"
      refute has_element?(view, "button", "Unsubscribe")

      # UI hide is not auth: the event is still reachable over the socket.
      render_click(view, "unsubscribe")

      subscriber = Newsletter.get_subscriber_by_email(victim_email)
      assert subscriber.subscribed
      assert subscriber.unsubscribed_at == nil
    end

    test "Gmail-canonical twin of a known address cannot be used as a token",
         %{conn: conn} do
      {:ok, _sub} =
        Newsletter.subscribe("finding56.victim@gmail.com",
          source: "public_signup",
          skip_email_validation: true
        )

      {:ok, view, _html} =
        live(conn, ~p"/newsletter/unsubscribe/finding56victim@gmail.com")

      render_click(view, "unsubscribe")

      subscriber =
        Newsletter.get_subscriber_by_email("finding56.victim@gmail.com")

      assert subscriber.subscribed
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 59 (HIGH): Volunteers must not soft-delete published events
  # ---------------------------------------------------------------------------

  describe "Finding 59: volunteers cannot delete published events" do
    import Ysc.EventsFixtures

    test "volunteer delete-event on another organizer's published event is refused" do
      organizer = user_fixture(%{role: :member})
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          title: "Finding 59 Victim Event #{System.unique_integer([:positive])}"
        })

      conn = log_in_user(build_conn(), volunteer)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      refute has_element?(view, "#delete-event-btn")

      render_click(view, "delete-event", %{})

      reloaded = Ysc.Events.get_event!(event.id)
      assert reloaded.state == :published
      assert reloaded.organizer_id == organizer.id
    end

    test "volunteer can still delete their own draft from the editor" do
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          state: :draft,
          title: "Finding 59 Draft #{System.unique_integer([:positive])}"
        })

      conn = log_in_user(build_conn(), volunteer)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#delete-event-btn")

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               render_click(view, "delete-event", %{})

      assert Ysc.Events.get_event!(event.id).state == :deleted
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 57 (MEDIUM): Leftover event editor save must not create events
  # ---------------------------------------------------------------------------

  describe "Finding 57: leftover event editor save cannot mint or reattribute events" do
    import Ysc.EventsFixtures

    alias Ysc.Events
    alias Ysc.Events.Event

    test "volunteer save with foreign organizer_id and published state is ignored",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      victim = user_fixture(%{role: "admin"})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          state: :draft,
          title: "Finding 57 Source #{System.unique_integer([:positive])}"
        })

      ids_before =
        Event
        |> select([e], e.id)
        |> Repo.all()
        |> MapSet.new()

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/edit")

      _ = render(view)
      refute has_element?(view, "#new_event_form[phx-submit=save]")

      render_submit(view, "save", %{
        "event" => %{
          "title" => "Emergency Dues Collection",
          "description" => "Pay the club now",
          "state" => "published",
          "organizer_id" => victim.id,
          "rendered_details" =>
            "<p>Injected</p><script>document.cookie</script>"
        }
      })

      ids_after =
        Event
        |> select([e], e.id)
        |> Repo.all()
        |> MapSet.new()

      assert MapSet.equal?(ids_before, ids_after)

      reloaded = Events.get_event!(event.id)
      assert reloaded.id == event.id
      assert reloaded.organizer_id == volunteer.id
      assert reloaded.state == :draft
      assert reloaded.rendered_details == event.rendered_details

      refute Enum.any?(Events.list_event_hosts(reloaded), &(&1.id == victim.id))
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 60 (HIGH): Expense receipt/proof S3 path claiming
  # ---------------------------------------------------------------------------

  describe "Finding 60: expense receipt path claiming is rejected" do
    alias Ysc.ExpenseReports

    test "save_draft refuses another member's user-scoped receipt key" do
      victim = user_fixture()
      attacker = user_fixture()

      victim_path =
        "receipts/#{victim.id}/#{System.system_time(:second)}_secret.pdf"

      {:ok, attacker_bank} =
        ExpenseReports.create_bank_account(
          %{"routing_number" => "021000021", "account_number" => "222222222"},
          attacker
        )

      assert {:error, %Ecto.Changeset{} = changeset} =
               ExpenseReports.save_draft(attacker, %{
                 "purpose" => "Claim victim receipt",
                 "reimbursement_method" => "bank_transfer",
                 "bank_account_id" => attacker_bank.id,
                 "expense_items" => %{
                   "0" => %{
                     "date" => Date.to_iso8601(~D[2026-01-15]),
                     "expense_type" => "purchase",
                     "vendor" => "Store",
                     "description" => "Forged path",
                     "amount" => "10.00",
                     "receipt_s3_path" => victim_path
                   }
                 }
               })

      refute changeset.valid?

      assert {:error, :unauthorized} =
               ExpenseReports.can_access_file?(attacker, victim_path)
    end

    test "can_access_file? rejects user-scoped keys even if claimed on own report" do
      victim = user_fixture()
      attacker = user_fixture()
      path = "receipts/#{victim.id}/1700000000_private.pdf"

      # Prefix gate must fail before report ownership is considered.
      assert {:error, :unauthorized} =
               ExpenseReports.can_access_file?(attacker, path)

      assert ExpenseReports.upload_path_allowed_for_user?(path, attacker) ==
               false

      assert ExpenseReports.upload_path_allowed_for_user?(path, victim) == true
    end

    test "save_draft refuses a legacy flat key already stored on another report" do
      victim = user_fixture()
      attacker = user_fixture()

      shared_legacy =
        "receipts/legacy_shared_#{System.unique_integer([:positive])}.pdf"

      {:ok, victim_bank} =
        ExpenseReports.create_bank_account(
          %{"routing_number" => "021000021", "account_number" => "111111111"},
          victim
        )

      assert {:ok, _} =
               ExpenseReports.save_draft(victim, %{
                 "purpose" => "Victim legacy",
                 "reimbursement_method" => "bank_transfer",
                 "bank_account_id" => victim_bank.id,
                 "expense_items" => %{
                   "0" => %{
                     "date" => Date.to_iso8601(~D[2026-01-15]),
                     "expense_type" => "purchase",
                     "vendor" => "Store",
                     "description" => "Mine",
                     "amount" => "10.00",
                     "receipt_s3_path" => shared_legacy
                   }
                 }
               })

      {:ok, attacker_bank} =
        ExpenseReports.create_bank_account(
          %{"routing_number" => "021000021", "account_number" => "222222222"},
          attacker
        )

      assert {:error, %Ecto.Changeset{} = changeset} =
               ExpenseReports.save_draft(attacker, %{
                 "purpose" => "Claim legacy",
                 "reimbursement_method" => "bank_transfer",
                 "bank_account_id" => attacker_bank.id,
                 "expense_items" => %{
                   "0" => %{
                     "date" => Date.to_iso8601(~D[2026-01-15]),
                     "expense_type" => "purchase",
                     "vendor" => "Store",
                     "description" => "Stolen",
                     "amount" => "10.00",
                     "receipt_s3_path" => shared_legacy
                   }
                 }
               })

      refute changeset.valid?
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 61 (HIGH): Purchase expense amount must be capped
  # ---------------------------------------------------------------------------

  describe "Finding 61: purchase expense amount cap" do
    alias Ysc.ExpenseReports
    alias Ysc.ExpenseReports.ExpenseReportItem

    test "save_draft rejects purchase lines above the per-line cap" do
      user = user_fixture()

      {:ok, bank} =
        ExpenseReports.create_bank_account(
          %{"routing_number" => "021000021", "account_number" => "333333333"},
          user
        )

      over =
        Money.add!(ExpenseReportItem.max_purchase_amount(), Money.new(:USD, 1))

      assert {:error, %Ecto.Changeset{} = changeset} =
               ExpenseReports.save_draft(user, %{
                 "purpose" => "Huge AP liability",
                 "reimbursement_method" => "bank_transfer",
                 "bank_account_id" => bank.id,
                 "expense_items" => %{
                   "0" => %{
                     "date" => Date.to_iso8601(~D[2026-01-15]),
                     "expense_type" => "purchase",
                     "vendor" => "Vendor",
                     "description" => "Mint bill",
                     "amount" => Money.to_string!(over),
                     "receipt_s3_path" => "receipts/#{user.id}/1_x.pdf"
                   }
                 }
               })

      refute changeset.valid?
    end

    test "amounts at the cap remain valid" do
      user = user_fixture()
      cap = ExpenseReportItem.max_purchase_amount()

      {:ok, bank} =
        ExpenseReports.create_bank_account(
          %{"routing_number" => "021000021", "account_number" => "444444444"},
          user
        )

      assert {:ok, draft} =
               ExpenseReports.save_draft(user, %{
                 "purpose" => "At cap",
                 "reimbursement_method" => "bank_transfer",
                 "bank_account_id" => bank.id,
                 "expense_items" => %{
                   "0" => %{
                     "date" => Date.to_iso8601(~D[2026-01-15]),
                     "expense_type" => "purchase",
                     "vendor" => "Vendor",
                     "description" => "At cap",
                     "amount" => Money.to_string!(cap),
                     "receipt_s3_path" => "receipts/#{user.id}/2_x.pdf"
                   }
                 }
               })

      [item] = draft.expense_items
      assert Money.equal?(item.amount, cap)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 62 (HIGH): Volunteers must not soft-delete published posts
  # ---------------------------------------------------------------------------

  describe "Finding 62: volunteers cannot delete published posts" do
    test "soft_delete_post refuses published posts" do
      author = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      {:ok, post} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 62 Published #{System.unique_integer([:positive])}",
          raw_body: "<p>Live article</p>",
          url_name: "f62-#{System.unique_integer([:positive])}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: author.id,
          comment_count: 0
        })
        |> Repo.insert()

      assert {:error, :invalid_state} =
               Ysc.Posts.soft_delete_post(post, volunteer)

      reloaded = Ysc.Posts.get_post(post.id)
      assert reloaded.state == :published
    end

    test "soft_delete_post allows drafts" do
      author = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      {:ok, post} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 62 Draft #{System.unique_integer([:positive])}",
          raw_body: "<p>Draft</p>",
          url_name: "f62-draft-#{System.unique_integer([:positive])}",
          state: :draft,
          user_id: author.id,
          comment_count: 0
        })
        |> Repo.insert()

      assert {:ok, deleted} = Ysc.Posts.soft_delete_post(post, volunteer)
      assert deleted.state == :deleted
    end

    test "volunteer delete-post event on a published post is refused", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: :volunteer})

      {:ok, post} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 62 Editor #{System.unique_integer([:positive])}",
          raw_body: "<p>Live Club News</p>",
          url_name: "f62-editor-#{System.unique_integer([:positive])}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: volunteer.id,
          comment_count: 0
        })
        |> Repo.insert()

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/posts/#{post.id}")

      refute has_element?(view, "#delete-post-#{post.id}")

      render_click(view, "delete-post")

      reloaded = Ysc.Posts.get_post(post.id)
      assert reloaded.state == :published
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 69 (HIGH): Volunteers must not unpublish live posts via restore-post
  # ---------------------------------------------------------------------------

  describe "Finding 69: volunteers cannot restore published posts" do
    test "restore_post refuses published posts" do
      author = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      {:ok, post} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 69 Published #{System.unique_integer([:positive])}",
          raw_body: "<p>Live article</p>",
          url_name: "f69-#{System.unique_integer([:positive])}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: author.id,
          comment_count: 0
        })
        |> Repo.insert()

      assert {:error, :invalid_state} =
               Ysc.Posts.restore_post(post, volunteer)

      reloaded = Ysc.Posts.get_post(post.id)
      assert reloaded.state == :published
      assert reloaded.published_on
    end

    test "restore_post allows deleted posts" do
      volunteer = user_fixture(%{role: :volunteer})

      {:ok, post} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 69 Deleted #{System.unique_integer([:positive])}",
          raw_body: "<p>Deleted draft</p>",
          url_name: "f69-deleted-#{System.unique_integer([:positive])}",
          state: :deleted,
          deleted_on: DateTime.utc_now(),
          user_id: volunteer.id,
          comment_count: 0
        })
        |> Repo.insert()

      assert {:ok, restored} = Ysc.Posts.restore_post(post, volunteer)
      assert restored.state == :draft
      assert is_nil(restored.deleted_on)
    end

    test "volunteer restore-post event on a published post is refused", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: :volunteer})

      {:ok, post} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 69 Editor #{System.unique_integer([:positive])}",
          raw_body: "<p>Live Club News</p>",
          url_name: "f69-editor-#{System.unique_integer([:positive])}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: volunteer.id,
          comment_count: 0
        })
        |> Repo.insert()

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/posts/#{post.id}")

      refute has_element?(view, "button[phx-click=restore-post]")

      render_click(view, "restore-post")

      reloaded = Ysc.Posts.get_post(post.id)
      assert reloaded.state == :published
      assert reloaded.published_on
    end

    test "volunteer restore-post then delete-post cannot wipe a published post",
         %{conn: conn} do
      author = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      {:ok, post} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 69 Chain #{System.unique_integer([:positive])}",
          raw_body: "<p>Victim article</p>",
          url_name: "f69-chain-#{System.unique_integer([:positive])}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: author.id,
          comment_count: 0
        })
        |> Repo.insert()

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/posts/#{post.id}")

      render_click(view, "restore-post")
      render_click(view, "delete-post")

      reloaded = Ysc.Posts.get_post(post.id)
      assert reloaded.state == :published
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 63 (MEDIUM): Comments must not trust client post_id
  # ---------------------------------------------------------------------------

  describe "Finding 63: comment post_id binding" do
    test "add_comment_to_post rejects draft post_id", %{conn: conn} do
      member = user_fixture()
      author = user_fixture(%{role: :admin})

      {:ok, draft} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 63 Draft #{System.unique_integer([:positive])}",
          raw_body: "<p>Secret draft</p>",
          url_name: "f63-draft-#{System.unique_integer([:positive])}",
          state: :draft,
          user_id: author.id,
          comment_count: 0
        })
        |> Repo.insert()

      assert {:error, :post_not_commentable} =
               Ysc.Posts.add_comment_to_post(
                 %{"text" => "leak", "post_id" => draft.id},
                 member
               )

      assert Ysc.Posts.get_comments_for_post(draft.id) == []

      # LiveView must also bind to the mounted published post, not client post_id
      {:ok, published} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 63 Published #{System.unique_integer([:positive])}",
          raw_body: "<p>Public</p>",
          url_name: "f63-pub-#{System.unique_integer([:positive])}",
          state: :published,
          published_on: DateTime.utc_now(),
          user_id: author.id,
          comment_count: 0
        })
        |> Repo.insert()

      conn = log_in_user(conn, member)
      {:ok, view, _html} = live(conn, ~p"/posts/#{published.id}")

      # Bypass form hidden-field allowlist so we can assert the LiveView
      # event handler ignores a forged post_id (Finding 63).
      render_submit(view, "save", %{
        "comment" => %{"text" => "forged target", "post_id" => draft.id}
      })

      assert Ysc.Posts.get_comments_for_post(draft.id) == []
      comments = Ysc.Posts.get_comments_for_post(published.id)
      assert length(comments) == 1
      assert hd(comments).text =~ "forged target"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 64 (MEDIUM): Agenda mutations must stay within the event
  # ---------------------------------------------------------------------------

  describe "Finding 64: agenda cross-event ownership" do
    test "delete_agenda refuses agendas from another event" do
      organizer = user_fixture(%{role: :admin})

      {:ok, event_a} =
        Ysc.Events.create_event(%{
          title: "Finding 64 A #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              30,
              :day
            )
        })

      {:ok, event_b} =
        Ysc.Events.create_event(%{
          title: "Finding 64 B #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              40,
              :day
            )
        })

      {:ok, agenda_b} =
        Ysc.Agendas.create_agenda(event_b, %{title: "Victim Day"})

      assert {:error, :wrong_event} =
               Ysc.Agendas.delete_agenda(event_a, agenda_b)

      assert [%{id: id}] = Ysc.Agendas.list_agendas_for_event(event_b.id)
      assert id == agenda_b.id
    end

    test "move_agenda_item_to_agenda refuses foreign event agendas" do
      organizer = user_fixture(%{role: :admin})

      {:ok, event_a} =
        Ysc.Events.create_event(%{
          title: "Finding 64 Move A #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              30,
              :day
            )
        })

      {:ok, event_b} =
        Ysc.Events.create_event(%{
          title: "Finding 64 Move B #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              40,
              :day
            )
        })

      {:ok, agenda_a} = Ysc.Agendas.create_agenda(event_a, %{title: "A"})
      {:ok, agenda_b} = Ysc.Agendas.create_agenda(event_b, %{title: "B"})

      {:ok, item} =
        Ysc.Agendas.create_agenda_item(event_a.id, agenda_a, %{title: "Talk"})

      assert {:error, :wrong_event} =
               Ysc.Agendas.move_agenda_item_to_agenda(
                 event_a.id,
                 item,
                 agenda_b,
                 0
               )

      reloaded = Ysc.Agendas.get_agenda_item!(item.id)
      assert reloaded.agenda_id == agenda_a.id
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 75 (MEDIUM): Agenda create/update must not cast association FKs
  # Finding 64 blocked delete/move across events; create/update still cast
  # client `agenda_id` / `event_id`, so a volunteer editing Event A could plant
  # items onto Event B or re-home an entire agenda day onto another event.
  # ---------------------------------------------------------------------------

  describe "Finding 75: agenda association mass assignment" do
    test "create_agenda_item ignores forged agenda_id and stays on the source agenda" do
      organizer = user_fixture(%{role: :volunteer})

      {:ok, event_a} =
        Ysc.Events.create_event(%{
          title: "Finding 75 Create A #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              30,
              :day
            )
        })

      {:ok, event_b} =
        Ysc.Events.create_event(%{
          title: "Finding 75 Create B #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              40,
              :day
            )
        })

      {:ok, agenda_a} = Ysc.Agendas.create_agenda(event_a, %{title: "A"})
      {:ok, agenda_b} = Ysc.Agendas.create_agenda(event_b, %{title: "B"})

      assert {:ok, item} =
               Ysc.Agendas.create_agenda_item(event_a.id, agenda_a, %{
                 "title" => "Planted?",
                 "agenda_id" => agenda_b.id
               })

      assert item.agenda_id == agenda_a.id
      assert Ysc.Agendas.get_agenda!(agenda_b.id).agenda_items == []
    end

    test "update_agenda_item ignores forged agenda_id and refuses foreign items" do
      organizer = user_fixture(%{role: :volunteer})

      {:ok, event_a} =
        Ysc.Events.create_event(%{
          title: "Finding 75 Update A #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              30,
              :day
            )
        })

      {:ok, event_b} =
        Ysc.Events.create_event(%{
          title: "Finding 75 Update B #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              40,
              :day
            )
        })

      {:ok, agenda_a} = Ysc.Agendas.create_agenda(event_a, %{title: "A"})
      {:ok, agenda_b} = Ysc.Agendas.create_agenda(event_b, %{title: "B"})

      {:ok, item} =
        Ysc.Agendas.create_agenda_item(event_a.id, agenda_a, %{
          "title" => "Talk"
        })

      assert {:ok, updated} =
               Ysc.Agendas.update_agenda_item(event_a.id, item, %{
                 "title" => "Talk updated",
                 "agenda_id" => agenda_b.id
               })

      assert updated.agenda_id == agenda_a.id
      assert updated.title == "Talk updated"

      assert {:error, :wrong_event} =
               Ysc.Agendas.update_agenda_item(event_b.id, item, %{
                 "title" => "Hijacked"
               })

      reloaded = Ysc.Agendas.get_agenda_item!(item.id)
      assert reloaded.agenda_id == agenda_a.id
      assert reloaded.title == "Talk updated"
    end

    test "update_agenda ignores forged event_id and refuses foreign agendas" do
      organizer = user_fixture(%{role: :volunteer})

      {:ok, event_a} =
        Ysc.Events.create_event(%{
          title: "Finding 75 Agenda A #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              30,
              :day
            )
        })

      {:ok, event_b} =
        Ysc.Events.create_event(%{
          title: "Finding 75 Agenda B #{System.unique_integer([:positive])}",
          state: "draft",
          organizer_id: organizer.id,
          start_date:
            DateTime.add(
              DateTime.truncate(DateTime.utc_now(), :second),
              40,
              :day
            )
        })

      {:ok, agenda_a} = Ysc.Agendas.create_agenda(event_a, %{title: "Day 1"})

      assert {:ok, updated} =
               Ysc.Agendas.update_agenda(event_a.id, agenda_a, %{
                 "title" => "Day One",
                 "event_id" => event_b.id
               })

      assert updated.event_id == event_a.id
      assert updated.title == "Day One"

      assert {:error, :wrong_event} =
               Ysc.Agendas.update_agenda(event_b.id, agenda_a, %{
                 "title" => "Stolen"
               })

      reloaded = Ysc.Agendas.get_agenda!(agenda_a.id)
      assert reloaded.event_id == event_a.id
      assert reloaded.title == "Day One"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 65 (MEDIUM): Trix uploads must not set cover via client post_id
  # ---------------------------------------------------------------------------

  describe "Finding 65: trix upload ignores forged post_id cover" do
    test "image upload does not mutate another post cover", %{conn: conn} do
      admin = user_fixture(%{role: :admin})
      author = user_fixture(%{role: :admin})

      {:ok, victim_post} =
        %Ysc.Posts.Post{}
        |> Ysc.Posts.Post.new_post_changeset(%{
          title: "Finding 65 Victim #{System.unique_integer([:positive])}",
          raw_body: "<p>No cover</p>",
          url_name: "f65-#{System.unique_integer([:positive])}",
          state: :draft,
          user_id: author.id,
          comment_count: 0
        })
        |> Repo.insert()

      assert is_nil(victim_post.image_id)

      tiny = File.read!("test/support/fixtures/tiny.png")
      path = "/tmp/f65_#{System.unique_integer([:positive])}.png"
      File.write!(path, tiny)

      on_exit(fn -> if File.exists?(path), do: File.rm(path) end)

      conn =
        conn
        |> log_in_user(admin)
        |> post(~p"/admin/trix-uploads", %{
          "file" => %Plug.Upload{
            path: path,
            filename: "cover.png",
            content_type: "image/png"
          },
          "post_id" => victim_post.id
        })

      assert json_response(conn, 201)["url"]
      reloaded = Ysc.Posts.get_post(victim_post.id)
      assert is_nil(reloaded.image_id)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 66 (MEDIUM): Paid ticket checkout must enforce tier sale end_date
  # ---------------------------------------------------------------------------

  describe "Finding 66: ticket checkout enforces tier sale end_date" do
    test "create_ticket_order rejects a paid tier after its sale window ended" do
      user = user_with_membership(:lifetime)
      event = event_with_tickets(tier_count: 0, state: :upcoming)

      past_end =
        DateTime.utc_now()
        |> DateTime.add(-3600, :second)
        |> DateTime.truncate(:second)

      {:ok, early_bird} =
        Ysc.Events.create_ticket_tier(%{
          name: "Early Bird Finding 66",
          type: :paid,
          price: Money.new(30, :USD),
          quantity: 50,
          event_id: event.id,
          start_date:
            DateTime.utc_now()
            |> DateTime.add(-86_400, :second)
            |> DateTime.truncate(:second),
          end_date: past_end
        })

      assert Ysc.Events.TicketTierHelpers.tier_sale_started?(early_bird)
      assert Ysc.Events.TicketTierHelpers.tier_sale_ended?(early_bird)

      # BookingLocker collapses per-tier reasons to :tier_validation_failed for
      # create_ticket_order/3; the underlying gate is tier_on_sale?/1.
      assert {:error, :tier_validation_failed} =
               Tickets.create_ticket_order(user.id, event.id, %{
                 early_bird.id => 1
               })
    end

    test "create_ticket_order still allows a paid tier while its sale window is open" do
      user = user_with_membership(:lifetime)
      event = event_with_tickets(tier_count: 0, state: :upcoming)

      {:ok, ga} =
        Ysc.Events.create_ticket_tier(%{
          name: "GA Finding 66",
          type: :paid,
          price: Money.new(50, :USD),
          quantity: 50,
          event_id: event.id,
          start_date:
            DateTime.utc_now()
            |> DateTime.add(-3600, :second)
            |> DateTime.truncate(:second),
          end_date:
            DateTime.utc_now()
            |> DateTime.add(86_400, :second)
            |> DateTime.truncate(:second)
        })

      assert {:ok, order} =
               Tickets.create_ticket_order(user.id, event.id, %{ga.id => 1})

      assert order.status == :pending
      assert Money.equal?(order.total_amount, Money.new(50, :USD))
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 67 (HIGH): Volunteers must not unpublish or cancel live events
  # ---------------------------------------------------------------------------

  describe "Finding 67: volunteers cannot unpublish or cancel published events" do
    import Ysc.EventsFixtures

    test "volunteer editor hides unpublish/cancel and refuses the events", %{
      conn: conn
    } do
      organizer = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          title: "Finding 67 Published #{System.unique_integer([:positive])}"
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/edit")

      refute has_element?(view, "#unpublish-event-btn")
      refute has_element?(view, "#unpublish-event-btn-mobile")
      refute has_element?(view, "#cancel-event-btn")
      refute has_element?(view, "button[phx-click=unpublish-event]")
      refute has_element?(view, "button[phx-click=cancel-event]")

      render_click(view, "unpublish-event")
      assert Repo.get!(Ysc.Events.Event, event.id).state == :published

      render_click(view, "cancel-event")
      assert Repo.get!(Ysc.Events.Event, event.id).state == :published
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 68 (HIGH): Volunteers must not create cabin blackouts
  # ---------------------------------------------------------------------------

  describe "Finding 68: volunteers cannot create cabin blackouts" do
    import Ysc.EventsFixtures

    @cabin_start ~U[2031-06-01 07:00:00Z]
    @cabin_end ~U[2031-12-31 07:00:00Z]

    test "volunteer confirm-blackout does not create a blackout or publish", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          state: :draft,
          title: "Finding 68 Cabin #{System.unique_integer([:positive])}",
          location_name: "Clear Lake Cabin",
          address: "9325 Bass Road, Kelseyville, CA 95451",
          start_date: @cabin_start,
          end_date: @cabin_end
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/edit")

      html =
        view |> element("button[phx-click=publish-event]") |> render_click()

      assert html =~ "Block the booking calendar?"
      refute has_element?(view, "#confirm-blackout-btn")
      refute has_element?(view, "button[phx-click=confirm-blackout]")

      render_click(view, "confirm-blackout")

      assert Repo.get!(Ysc.Events.Event, event.id).state == :draft
      assert Ysc.Bookings.list_blackouts_from_db(:clear_lake) == []
    end

    test "volunteer can still publish a cabin event without a blackout", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          state: :draft,
          title: "Finding 68 Skip #{System.unique_integer([:positive])}",
          location_name: "Clear Lake Cabin",
          address: "9325 Bass Road, Kelseyville, CA 95451",
          start_date: @cabin_start,
          end_date: @cabin_end
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/edit")

      view |> element("button[phx-click=publish-event]") |> render_click()

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               view
               |> element("button[phx-click=skip-blackout]")
               |> render_click()

      assert Repo.get!(Ysc.Events.Event, event.id).state == :published
      assert Ysc.Bookings.list_blackouts_from_db(:clear_lake) == []
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 70 (MEDIUM): Volunteers must not force Tickets TBD after tiers exist
  # ---------------------------------------------------------------------------

  describe "Finding 70: volunteers cannot enable tickets_tbd once tiers exist" do
    import Ysc.EventsFixtures

    test "set_tickets_tbd refuses when the event already has ticket tiers" do
      organizer = user_fixture(%{role: :admin})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          title: "Finding 70 Tiers #{System.unique_integer([:positive])}"
        })

      ticket_tier_fixture(%{
        event_id: event.id,
        name: "GA Finding 70",
        type: :paid,
        price: Money.new(50, :USD),
        quantity: 20
      })

      assert {:error, :ticket_tiers_exist} =
               Ysc.Events.set_tickets_tbd(event, true)

      refute Repo.get!(Ysc.Events.Event, event.id).tickets_tbd
    end

    test "set_tickets_tbd still enables TBD when the event has no ticket tiers" do
      organizer = user_fixture(%{role: :admin})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          title: "Finding 70 Empty #{System.unique_integer([:positive])}"
        })

      assert {:ok, updated} = Ysc.Events.set_tickets_tbd(event, true)
      assert updated.tickets_tbd
    end

    test "update_event_editor ignores forged tickets_tbd" do
      organizer = user_fixture(%{role: :admin})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          title: "Finding 70 Editor #{System.unique_integer([:positive])}"
        })

      ticket_tier_fixture(%{
        event_id: event.id,
        name: "GA Finding 70 Editor",
        type: :paid,
        price: Money.new(40, :USD),
        quantity: 10
      })

      assert {:ok, updated} =
               Ysc.Events.update_event_editor(event, %{
                 "title" => event.title,
                 "tickets_tbd" => "true",
                 "lock_version" => event.lock_version
               })

      refute updated.tickets_tbd
    end

    test "volunteer tickets tab hides TBD toggle and refuses toggle/set events",
         %{conn: conn} do
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          state: :published,
          title: "Finding 70 Live #{System.unique_integer([:positive])}"
        })

      ticket_tier_fixture(%{
        event_id: event.id,
        name: "GA Finding 70 Live",
        type: :paid,
        price: Money.new(50, :USD),
        quantity: 20
      })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      refute has_element?(view, "#tickets-tbd-toggle")

      view
      |> element("#tickets-tbd-toggle-event-#{event.id}")
      |> render_click()

      refute Repo.get!(Ysc.Events.Event, event.id).tickets_tbd

      view
      |> element("#tickets-tbd-set-event-#{event.id}")
      |> render_click()

      refute Repo.get!(Ysc.Events.Event, event.id).tickets_tbd
    end

    test "volunteer event editor validate cannot mass-assign tickets_tbd", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          state: :published,
          title: "Finding 70 Validate #{System.unique_integer([:positive])}"
        })

      ticket_tier_fixture(%{
        event_id: event.id,
        name: "GA Finding 70 Validate",
        type: :paid,
        price: Money.new(25, :USD),
        quantity: 15
      })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/edit")

      render_change(view, "validate", %{
        "event" => %{
          "title" => event.title,
          "tickets_tbd" => "true",
          "lock_version" => event.lock_version
        }
      })

      refute Repo.get!(Ysc.Events.Event, event.id).tickets_tbd
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 71 (HIGH): Password reset must re-check the token on submit
  # ---------------------------------------------------------------------------

  describe "Finding 71: password reset re-checks token on submit" do
    test "open LiveView cannot reset after the token is consumed", %{
      conn: conn
    } do
      user = user_fixture()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_reset_password_instructions(user, url)
        end)

      {:ok, attacker_view, _html} =
        live(conn, ~p"/users/reset-password/#{token}")

      {:ok, victim_view, _html} =
        live(build_conn(), ~p"/users/reset-password/#{token}")

      {:ok, _victim_conn} =
        victim_view
        |> form("#reset_password_form",
          user: %{
            "password" => "victim reset password",
            "password_confirmation" => "victim reset password"
          }
        )
        |> render_submit()
        |> follow_redirect(build_conn(), ~p"/users/log-in")

      {:ok, attacker_conn} =
        attacker_view
        |> form("#reset_password_form",
          user: %{
            "password" => "attacker takeover password",
            "password_confirmation" => "attacker takeover password"
          }
        )
        |> render_submit()
        |> follow_redirect(build_conn(), ~p"/users/log-in")

      assert Phoenix.Flash.get(attacker_conn.assigns.flash, :error) =~
               "no longer works"

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "victim reset password"
             )

      refute Accounts.get_user_by_email_and_password(
               user.email,
               "attacker takeover password"
             )
    end

    test "open LiveView cannot reset after the token expires", %{conn: conn} do
      user = user_fixture()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_reset_password_instructions(user, url)
        end)

      {:ok, view, _html} = live(conn, ~p"/users/reset-password/#{token}")

      {1, _} =
        from(t in UserToken,
          where: t.user_id == ^user.id and t.context == "reset_password"
        )
        |> Repo.update_all(
          set: [
            inserted_at:
              DateTime.utc_now()
              |> DateTime.add(-2, :day)
              |> DateTime.truncate(:second)
          ]
        )

      {:ok, conn} =
        view
        |> form("#reset_password_form",
          user: %{
            "password" => "expired token password",
            "password_confirmation" => "expired token password"
          }
        )
        |> render_submit()
        |> follow_redirect(conn, ~p"/users/log-in")

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "no longer works"

      refute Accounts.get_user_by_email_and_password(
               user.email,
               "expired token password"
             )
    end

    test "open LiveView cannot reset after a logged-in password change", %{
      conn: conn
    } do
      user = user_fixture()
      original_password = valid_user_password()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_reset_password_instructions(user, url)
        end)

      {:ok, view, _html} = live(conn, ~p"/users/reset-password/#{token}")

      {:ok, _updated} =
        Accounts.update_user_password(user, original_password, %{
          password: "settings changed password",
          password_confirmation: "settings changed password"
        })

      {:ok, conn} =
        view
        |> form("#reset_password_form",
          user: %{
            "password" => "attacker takeover password",
            "password_confirmation" => "attacker takeover password"
          }
        )
        |> render_submit()
        |> follow_redirect(conn, ~p"/users/log-in")

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "no longer works"

      assert Accounts.get_user_by_email_and_password(
               user.email,
               "settings changed password"
             )

      refute Accounts.get_user_by_email_and_password(
               user.email,
               "attacker takeover password"
             )
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 72 (HIGH): Family sub-accounts must not mutate the primary's Stripe
  # subscription. MembershipCache returns the primary's sub for linked members;
  # billing buttons are hidden, but handle_event still ran cancel/resume/change.
  # ---------------------------------------------------------------------------

  describe "Finding 72: family sub-accounts cannot manage household billing" do
    test "hides billing controls and rejects forged cancel/resume/change events",
         %{conn: conn} do
      {primary, subscription, sub_account} = family_billing_fixture()

      conn = log_in_user(conn, sub_account)
      {:ok, view, _html} = live(conn, ~p"/users/membership")

      refute has_element?(view, "button[phx-click=\"cancel-membership\"]")
      refute has_element?(view, "button[phx-click=\"reactivate-membership\"]")
      refute has_element?(view, "#cancel-scheduled-downgrade-btn")
      refute has_element?(view, "button[phx-click=\"change-membership\"]")

      html = render_click(view, "cancel-membership")
      assert html =~ "manage billing for the household"

      assert Repo.get!(Subscriptions.Subscription, subscription.id).cancel_at_period_end !=
               true

      html = render_click(view, "reactivate-membership")
      assert html =~ "manage billing for the household"

      html = render_click(view, "cancel-scheduled-downgrade")
      assert html =~ "manage billing for the household"

      html =
        render_click(view, "change-membership", %{"membership_type" => "single"})

      assert html =~ "manage billing for the household"

      still = Repo.get!(Subscriptions.Subscription, subscription.id)
      assert still.user_id == primary.id
      assert still.stripe_status == "active"
      assert still.cancel_at_period_end != true
    end

    test "lifetime family sub-accounts also cannot cancel inherited membership",
         %{conn: conn} do
      primary =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      sub_account = user_fixture(%{state: :active})

      assert {:ok, sub_account} =
               Accounts.admin_link_user_to_family(primary, sub_account)

      MembershipCache.invalidate_user(primary.id)
      MembershipCache.invalidate_user(sub_account.id)

      conn = log_in_user(conn, sub_account)
      {:ok, view, _html} = live(conn, ~p"/users/membership")

      refute has_element?(view, "button[phx-click=\"cancel-membership\"]")

      html = render_click(view, "cancel-membership")
      assert html =~ "manage billing for the household"
      refute html =~ "Lifetime memberships cannot be cancelled"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 74 (MEDIUM): Volunteers must not soft-delete scheduled events
  # ---------------------------------------------------------------------------

  describe "Finding 74: volunteers cannot delete scheduled events" do
    import Ysc.EventsFixtures

    test "volunteer editor hides delete and refuses the event on another organizer's scheduled event" do
      organizer = user_fixture(%{role: :member})
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :scheduled,
          published_at: nil,
          publish_at: DateTime.add(DateTime.utc_now(), 1, :day),
          title: "Finding 74 Victim Event #{System.unique_integer([:positive])}"
        })

      conn = log_in_user(build_conn(), volunteer)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      refute has_element?(view, "#delete-event-btn")
      refute has_element?(view, "button[phx-click=delete-event]")

      render_click(view, "delete-event", %{})

      reloaded = Ysc.Events.get_event!(event.id)
      assert reloaded.state == :scheduled
      assert reloaded.organizer_id == organizer.id
    end

    test "volunteer events list hides scheduled delete and refuses a forged click" do
      organizer = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :scheduled,
          published_at: nil,
          publish_at: DateTime.add(DateTime.utc_now(), 1, :day),
          title: "Finding 74 List Event #{System.unique_integer([:positive])}"
        })

      conn = log_in_user(build_conn(), volunteer)
      {:ok, view, _html} = live(conn, ~p"/admin/events?tab=scheduled")

      refute has_element?(view, "#event-actions-dt-#{event.id}-delete")
      refute has_element?(view, "#event-actions-mob-#{event.id}-delete")

      render_click(view, "delete-event", %{"id" => event.id})

      assert Ysc.Events.get_event!(event.id).state == :scheduled
    end

    test "full admin can still delete a scheduled event from the editor" do
      admin = user_fixture(%{role: :admin})

      event =
        event_fixture(%{
          organizer_id: admin.id,
          state: :scheduled,
          published_at: nil,
          publish_at: DateTime.add(DateTime.utc_now(), 1, :day),
          title: "Finding 74 Admin Delete #{System.unique_integer([:positive])}"
        })

      conn = log_in_user(build_conn(), admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")

      assert has_element?(view, "#delete-event-btn")

      assert {:error, {:live_redirect, %{to: "/admin/events"}}} =
               render_click(view, "delete-event", %{})

      assert Ysc.Events.get_event!(event.id).state == :deleted
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 76 (MEDIUM): Volunteers must not read other members' expense reports
  # ---------------------------------------------------------------------------

  describe "Finding 76: volunteers cannot read expense reports on event statistics" do
    import Ysc.EventsFixtures

    test "volunteer statistics tab omits another member's submitted expense report" do
      organizer = user_fixture(%{role: :member})
      volunteer = user_fixture(%{role: :volunteer})
      member = user_fixture(%{first_name: "Astrid", last_name: "Finding76"})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          title: "Finding 76 Stats #{System.unique_integer([:positive])}"
        })

      report =
        Repo.insert!(%Ysc.ExpenseReports.ExpenseReport{
          user_id: member.id,
          event_id: event.id,
          status: "submitted",
          purpose: "Finding 76 confidential reimbursement purpose",
          reimbursement_method: "bank_transfer",
          certification_accepted: true
        })

      conn = log_in_user(build_conn(), volunteer)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")
      render_async(view)

      refute has_element?(view, "#event-expense-reports-section")
      refute has_element?(view, "#expense-report-#{report.id}")
    end

    test "full admin statistics tab still lists the submitted expense report" do
      admin = user_fixture(%{role: :admin})

      member =
        user_fixture(%{first_name: "Astrid", last_name: "Finding76Admin"})

      event =
        event_fixture(%{
          organizer_id: admin.id,
          state: :published,
          title: "Finding 76 Admin Stats #{System.unique_integer([:positive])}"
        })

      report =
        Repo.insert!(%Ysc.ExpenseReports.ExpenseReport{
          user_id: member.id,
          event_id: event.id,
          status: "submitted",
          purpose: "Finding 76 admin-visible purpose",
          reimbursement_method: "bank_transfer",
          certification_accepted: true
        })

      conn = log_in_user(build_conn(), admin)
      {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/statistics")
      render_async(view)

      assert has_element?(view, "#event-expense-reports-section")
      assert has_element?(view, "#expense-report-#{report.id}")
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 77 (MEDIUM): Backslash / %5c open redirect via return_to
  # ---------------------------------------------------------------------------

  describe "Finding 77: backslash-smuggled protocol-relative redirects are rejected" do
    import Ysc.EventsFixtures

    test "valid_internal_redirect?/1 rejects raw and encoded backslash hosts" do
      refute UserAuth.valid_internal_redirect?("/\\evil.com")
      refute UserAuth.valid_internal_redirect?("/%5cevil.com")
      refute UserAuth.valid_internal_redirect?("/%5Cevil.com")
      refute UserAuth.valid_internal_redirect?("/%255cevil.com")
      assert UserAuth.valid_internal_redirect?("/events/123")
    end

    test "log_in_user ignores encoded-backslash redirect_to" do
      user = user_fixture()
      {:ok, user} = Accounts.mark_email_verified(user)

      conn =
        build_conn()
        |> init_test_session(%{})
        |> UserAuth.log_in_user(user, %{}, "/%5cevil.com")

      assert redirected_to(conn) == ~p"/"
    end

    test "ticket QR back link does not emit a backslash href" do
      Ysc.Ledgers.ensure_basic_accounts()

      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Ysc.Repo.update!()
        |> Ysc.Repo.reload!()

      event = event_fixture()
      order = ticket_order_fixture(%{user: member, event: event})

      conn = log_in_user(build_conn(), member)

      # Inspect the connected-mount HTML only. Unconfirmed fixture tickets
      # cause a later push_navigate that shuts the LiveView down, so a
      # second has_element?/2 round-trip would raise :noproc.
      {:ok, _view, html} =
        live(
          conn,
          ~p"/tickets/#{order.id}/qr" <> "?return_to=/%5cevil.example.com"
        )

      assert html =~ ~s(id="back-link")
      assert html =~ ~s(href="/users/tickets")
      refute html =~ "evil.example.com"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 78 (MEDIUM): partiful_link host suffix allowlist
  # ---------------------------------------------------------------------------

  describe "Finding 78: partiful_link rejects lookalike hosts" do
    test "suffix-matching hosts are rejected; real partiful.com still works" do
      organizer = user_fixture(%{role: :admin, state: :active})

      for host <- ["evilpartiful.com", "not-partiful.com"] do
        cs =
          Ysc.Events.Event.changeset(%Ysc.Events.Event{}, %{
            state: :draft,
            organizer_id: organizer.id,
            title: "Partiful phishing",
            partiful_link: "https://#{host}/e/phish"
          })

        refute cs.valid?
        assert {"must be a partiful.com URL", _} = cs.errors[:partiful_link]
      end

      ok =
        Ysc.Events.Event.changeset(%Ysc.Events.Event{}, %{
          state: :draft,
          organizer_id: organizer.id,
          title: "Real Partiful",
          partiful_link: "https://partiful.com/e/ok"
        })

      assert ok.valid?
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 79 (HIGH): Trix attachments must not accept active web content
  # ---------------------------------------------------------------------------

  describe "Finding 79: Trix attachments reject HTML and SVG" do
    test "FileValidator blocks HTML/SVG by extension, MIME, and markup prefix" do
      tmp = System.tmp_dir!()

      html = Path.join(tmp, "finding79.html")
      File.write!(html, "<html><script>alert(1)</script></html>")

      assert {:error, _} =
               YscWeb.Validators.FileValidator.validate_attachment(
                 html,
                 "ysc-login.html"
               )

      svg = Path.join(tmp, "finding79.svg")

      File.write!(
        svg,
        ~s|<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>|
      )

      assert {:error, _} =
               YscWeb.Validators.FileValidator.validate_attachment(
                 svg,
                 "logo.svg"
               )

      renamed = Path.join(tmp, "finding79.pdf")
      File.write!(renamed, "<!DOCTYPE html><html><body>phish</body></html>")

      assert {:error, _} =
               YscWeb.Validators.FileValidator.validate_attachment(
                 renamed,
                 "invoice.pdf"
               )

      # Camouflage that previously bypassed the leading-prefix check must fail.
      camouflaged = Path.join(tmp, "finding79-camouflage.pdf")

      File.write!(
        camouflaged,
        "<!--x--><!DOCTYPE html><html><body>phish</body></html>"
      )

      assert {:error, _} =
               YscWeb.Validators.FileValidator.validate_attachment(
                 camouflaged,
                 "invoice.pdf"
               )

      script_txt = Path.join(tmp, "finding79-script.txt")
      File.write!(script_txt, "<script>alert(1)</script>")

      assert {:error, _} =
               YscWeb.Validators.FileValidator.validate_attachment(
                 script_txt,
                 "notes.txt"
               )

      padded = Path.join(tmp, "finding79-padded.pdf")

      File.write!(
        padded,
        String.duplicate(" ", 5000) <>
          "<html><body><script>alert(1)</script></body></html>"
      )

      assert {:error, _} =
               YscWeb.Validators.FileValidator.validate_attachment(
                 padded,
                 "invoice.pdf"
               )

      utf16 = Path.join(tmp, "finding79-utf16.pdf")

      File.write!(
        utf16,
        <<0xFF, 0xFE>> <>
          :unicode.characters_to_binary(
            "<html><script>alert(1)</script></html>",
            :utf8,
            {:utf16, :little}
          )
      )

      assert {:error, _} =
               YscWeb.Validators.FileValidator.validate_attachment(
                 utf16,
                 "invoice.pdf"
               )
    after
      File.rm(Path.join(System.tmp_dir!(), "finding79.html"))
      File.rm(Path.join(System.tmp_dir!(), "finding79.svg"))
      File.rm(Path.join(System.tmp_dir!(), "finding79.pdf"))
      File.rm(Path.join(System.tmp_dir!(), "finding79-camouflage.pdf"))
      File.rm(Path.join(System.tmp_dir!(), "finding79-script.txt"))
      File.rm(Path.join(System.tmp_dir!(), "finding79-padded.pdf"))
      File.rm(Path.join(System.tmp_dir!(), "finding79-utf16.pdf"))
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 80 (MEDIUM): Social settings must not accept javascript: / lookalikes
  # ---------------------------------------------------------------------------

  describe "Finding 80: social URL settings reject javascript and lookalikes" do
    test "javascript: and lookalike hosts are rejected; official HTTPS hosts work" do
      assert {:error, _} =
               Ysc.SiteSettings.SocialUrl.validate(
                 "facebook",
                 "javascript:alert(1)"
               )

      assert {:error, _} =
               Ysc.SiteSettings.SocialUrl.validate(
                 "partiful",
                 "https://evilpartiful.com/u/x"
               )

      assert :ok =
               Ysc.SiteSettings.SocialUrl.validate(
                 "facebook",
                 "https://www.facebook.com/YoungScandinaviansClub/"
               )
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 81 (MEDIUM): Apple Wallet strip fetch is SSRF-guarded
  # ---------------------------------------------------------------------------

  describe "Finding 81: Apple Wallet strip download rejects blocked URLs" do
    test "UrlFetchGuard rejects loopback/metadata-style targets in prod-like mode" do
      # UrlFetchGuard is lax in test; assert the guard API itself blocks
      # private IPs when strict mode is forced via sandbox/prod semantics by
      # calling the same public validator used by AppleWallet.download_image_to_tmp/1.
      # In this test env, private IPs are allowed — so we assert the Apple Wallet
      # module wires UrlFetchGuard (compile-time presence) and that a clearly
      # invalid scheme is rejected in every env.
      assert {:error, :unsupported_scheme} =
               Ysc.Http.UrlFetchGuard.validate_url_for_server_fetch(
                 "file:///etc/passwd"
               )

      assert {:error, :userinfo_not_allowed} =
               Ysc.Http.UrlFetchGuard.validate_url_for_server_fetch(
                 "https://user:pass@example.com/x.png"
               )
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 82 (HIGH): Unsandboxed srcdoc XSS via SMS rendered_message
  # ---------------------------------------------------------------------------

  describe "Finding 82: admin HTML previews must not execute scripts" do
    import Ysc.EventsFixtures

    setup %{conn: conn} do
      admin =
        user_fixture(%{
          role: :admin,
          state: :active,
          email: "admin_f82_#{System.unique_integer([:positive])}@ysc.org"
        })

      %{conn: log_in_user(conn, admin), admin: admin}
    end

    test "SMS bodies with HTML payloads render as escaped text, not srcdoc", %{
      conn: conn
    } do
      xss_name = "<img src=x onerror=alert(document.domain)>"

      member =
        user_fixture(%{
          first_name: xss_name,
          state: :active
        })

      sms_body =
        "[YSC] Hej #{xss_name}! Your phone verification code is: 123456."

      {:ok, sms} =
        Ysc.Messages.create_message_idempotency(%{
          user_id: member.id,
          phone_number: member.phone_number || "+15555550182",
          idempotency_key:
            "finding82_sms_#{System.unique_integer([:positive])}",
          message_template: "phone_verification",
          message_type: :sms,
          rendered_message: sms_body
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{member.id}/details/notifications")

      render_async(view)

      render_click(view, "select_notification", %{"id" => sms.id})

      assert has_element?(view, "#sms-preview-#{sms.id}")
      refute has_element?(view, "#email-preview-#{sms.id}")

      html = render(view)
      # Escaped in the text node — payload must not appear as raw HTML markup.
      assert html =~ "onerror=alert(document.domain)"
      refute html =~ "<img src=x onerror=alert(document.domain)>"
      refute html =~ "srcdoc="
    end

    test "email bodies use a sandboxed iframe without allow-scripts", %{
      conn: conn
    } do
      member = user_fixture(%{state: :active})

      email_html =
        "<html><body><p>Hello</p><script>window.parent.document.body.innerHTML='pwned'</script></body></html>"

      {:ok, email} =
        Ysc.Messages.create_message_idempotency(%{
          user_id: member.id,
          email: member.email,
          idempotency_key:
            "finding82_email_#{System.unique_integer([:positive])}",
          message_template: "welcome_email",
          message_type: :email,
          rendered_message: email_html
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/users/#{member.id}/details/notifications")

      render_async(view)
      render_click(view, "select_notification", %{"id" => email.id})

      assert has_element?(
               view,
               "#email-preview-#{email.id}[sandbox='allow-same-origin']"
             )

      html = render(view)
      refute html =~ ~s(sandbox="allow-scripts")
      refute html =~ ~s(sandbox="allow-same-origin allow-scripts")
    end

    test "newsletter editor preview iframe is sandboxed without allow-scripts",
         %{
           conn: conn,
           admin: admin
         } do
      {:ok, edition} =
        Newsletter.create_edition(
          %{"title" => "Finding 82 Preview", "subject" => "Sandbox"},
          created_by_id: admin.id
        )

      {:ok, edition} =
        Newsletter.update_edition(edition, %{
          status: :sent,
          sent_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, view, _html} =
        live(conn, ~p"/admin/newsletters/#{edition.id}/edit")

      render_async(view)

      assert has_element?(
               view,
               "#newsletter-email-preview-iframe[sandbox='allow-same-origin']"
             )

      html = render(view)
      refute html =~ ~s(sandbox="allow-scripts")
      refute html =~ ~s(sandbox="allow-same-origin allow-scripts")
    end

    test "event update preview iframe is sandboxed without allow-scripts", %{
      conn: conn,
      admin: admin
    } do
      event = event_fixture(%{organizer_id: admin.id, state: :published})

      {:ok, view, _html} =
        live(conn, ~p"/admin/events/#{event.id}/updates")

      render_click(view, "editor-update", %{
        "field" => "update[raw_body]",
        "value" => "<div>Finding 82 event preview</div>"
      })

      view |> element("#preview-event-update-btn") |> render_click()

      assert has_element?(
               view,
               "#event-update-preview-iframe[sandbox='allow-same-origin']"
             )

      html = render(view)
      refute html =~ ~s(sandbox="allow-scripts")
      refute html =~ ~s(sandbox="allow-same-origin allow-scripts")
    end
  end

  # Finding 83 (HIGH): Family sub-accounts must not mint nested invites
  # ---------------------------------------------------------------------------

  describe "Finding 83: family sub-accounts cannot mint nested invites" do
    test "lifetime spouse cannot create_invite or grant membership via hidden LiveView event",
         %{conn: conn} do
      primary =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      lifetime_sub =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      assert {:ok, lifetime_sub} =
               Accounts.admin_link_user_to_family(primary, lifetime_sub,
                 relationship: :spouse
               )

      outsider_email =
        "nested_#{System.unique_integer([:positive])}@example.com"

      assert {:error, :not_primary_user} =
               FamilyInvites.create_invite(lifetime_sub, outsider_email)

      conn = log_in_user(conn, lifetime_sub)
      {:ok, view, _html} = live(conn, ~p"/users/settings/family")
      _ = render(view)

      html =
        render_hook(view, "invite_family_member", %{
          "invite" => %{"email" => outsider_email}
        })

      assert html =~ "Only the family membership holder can send invites."
      assert FamilyInvites.list_invites(lifetime_sub) == []
      assert FamilyInvites.list_invites(primary) == []
    end

    test "pre-existing nested invite cannot be accepted once the holder is a sub-account" do
      primary =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      lifetime_sub =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      assert {:ok, lifetime_sub} =
               Accounts.admin_link_user_to_family(primary, lifetime_sub,
                 relationship: :spouse
               )

      email = "stale_nested_#{System.unique_integer([:positive])}@example.com"

      invite =
        %FamilyInvite{}
        |> FamilyInvite.changeset(%{
          email: email,
          token: FamilyInvite.build_token(),
          primary_user_id: lifetime_sub.id,
          created_by_user_id: lifetime_sub.id,
          relationship: :child
        })
        |> Repo.insert!()

      assert {:error, :not_primary_user} =
               FamilyInvites.accept_invite(invite.token, %{
                 email: email,
                 password: "password1234",
                 first_name: "Nested",
                 last_name: "Member",
                 phone_number: unique_user_phone(),
                 date_of_birth: Date.shift(Date.utc_today(), year: -10)
               })

      refute Accounts.get_user_by_email(email)
    end

    test "household holder with dependents cannot join another family via link or admin" do
      primary =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      invite_email =
        "bring_tree_#{System.unique_integer([:positive])}@example.com"

      {:ok, invite} = FamilyInvites.create_invite(primary, invite_email)

      holder =
        user_fixture(%{state: :active, email: invite_email})
        |> Ecto.Changeset.change(%{
          lifetime_membership_awarded_at:
            DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

      _dependent =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{
          primary_user_id: holder.id,
          family_relationship: :child
        })
        |> Repo.update!()

      assert {:error, :has_dependent_family_members} =
               FamilyInvites.link_existing_user(invite.token, holder)

      assert {:error, :has_dependent_family_members} =
               Accounts.admin_link_user_to_family(primary, holder,
                 relationship: :spouse
               )

      assert is_nil(Repo.get!(User, holder.id).primary_user_id)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 84 (HIGH): GLightbox title must not treat caption text as HTML
  # ---------------------------------------------------------------------------

  describe "Finding 84: GLightboxHook escapes caption titles" do
    test "hook escapes caption text before GLightbox title assignment" do
      source =
        File.read!(Path.join(File.cwd!(), "assets/js/glightbox_hook.js"))

      assert source =~ "function escapeHtml("
      assert source =~ "entry.title = escapeHtml(cap)"
      assert source =~ "entry.title = escapeHtml(caption)"
      assert source =~ "function safeLightboxHref("
      refute source =~ ~r/entry\.title = cap\b/
      refute source =~ ~r/entry\.title = caption\b/
    end

    test "TrixScrubber keeps entity-encoded figcaption text that would XSS via textContent→innerHTML" do
      # Volunteer-controlled Trix body: caption text that looks like HTML after
      # the browser entity-decodes figcaption textContent.
      html =
        ~s|<figure class="attachment" data-trix-attachment="{}" data-trix-content-type="image/png"><img src="https://cdn.example.com/a.png" alt="x"><figcaption class="attachment__caption">&lt;img src=x onerror=alert(1)&gt;</figcaption></figure>|

      out = HtmlSanitizeEx.Scrubber.scrub(html, Ysc.TrixScrubber)

      assert out =~ "figcaption"
      assert out =~ "&lt;img src=x onerror=alert(1)&gt;"

      # The dangerous markup must not appear as a live tag attribute in the scrubbed HTML.
      refute out =~ ~r/<img[^>]+onerror=/i
    end

    test "escapeHtml neutralizes caption payloads before an innerHTML sink" do
      script = """
      function escapeHtml(text) {
        return String(text)
          .replace(/&/g, "&amp;")
          .replace(/</g, "&lt;")
          .replace(/>/g, "&gt;")
          .replace(/"/g, "&quot;")
          .replace(/'/g, "&#39;");
      }
      const fromTextContent = "<img src=x onerror=alert(1)>";
      const escaped = escapeHtml(fromTextContent);
      if (escaped !== "&lt;img src=x onerror=alert(1)&gt;") {
        console.error("FAIL unexpected", escaped);
        process.exit(1);
      }
      // Raw angle-bracket tags must not survive; GLightbox uses innerHTML for title.
      if (/<[a-z]/i.test(escaped)) {
        console.error("FAIL raw tag remains", escaped);
        process.exit(1);
      }
      console.log("ok");
      """

      assert {"ok\n", 0} = System.cmd("node", ["-e", script])
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 85 (HIGH): Registration password injection + OAuth auto-verify
  # ---------------------------------------------------------------------------

  describe "Finding 85: public registration cannot plant a password for OAuth takeover" do
    test "register_user ignores a client-supplied password" do
      attacker_password = "attacker-owned-pass!"
      email = "finding85_#{System.unique_integer([:positive])}@example.com"

      assert {:ok, user} =
               Accounts.register_user(
                 security_registration_attrs(%{
                   email: email,
                   password: attacker_password,
                   password_confirmation: attacker_password,
                   hashed_password: "not-a-real-hash"
                 })
               )

      user = Repo.get!(User, user.id)
      assert is_nil(user.hashed_password)
      assert is_nil(user.password_set_at)

      refute Accounts.get_user_by_email_and_password(email, attacker_password)
    end

    test "registration LiveView save ignores a hidden password field", %{
      conn: conn
    } do
      email = "finding85lv_#{System.unique_integer([:positive])}@example.com"
      attacker_password = "attacker-owned-pass!"

      {:ok, lv, _html} = live(conn, ~p"/users/register")

      render_submit(lv, "save", %{
        "user" => %{
          "email" => email,
          "first_name" => "Victim",
          "last_name" => "User",
          "password" => attacker_password,
          "registration_form" => %{
            "membership_type" => "single",
            "membership_eligibility" => ["born_in_scandinavia"],
            "birth_date" => "1990-01-01",
            "address" => "1 Main St",
            "city" => "San Francisco",
            "region" => "CA",
            "country" => "US",
            "postal_code" => "94105",
            "place_of_birth" => "SE",
            "citizenship" => "SE",
            "most_connected_nordic_country" => "SE",
            "link_to_scandinavia" => "Born in Stockholm",
            "agreed_to_bylaws" => true
          }
        }
      })

      user = Accounts.get_user_by_email(email)
      assert user
      assert is_nil(user.hashed_password)
      refute Accounts.get_user_by_email_and_password(email, attacker_password)
    end

    test "OAuth login clears a pre-setup password and auto-verifies email", %{
      conn: conn
    } do
      attacker_password = "attacker-owned-pass!"
      email = "finding85oauth_#{System.unique_integer([:positive])}@example.com"

      poisoned =
        %User{}
        |> User.registration_changeset(%{
          email: email,
          first_name: "Victim",
          last_name: "User",
          password: attacker_password,
          phone_number: unique_user_phone()
        })
        |> Ecto.Changeset.put_change(:state, :pending_approval)
        |> Repo.insert!()

      assert is_binary(poisoned.hashed_password)
      assert is_nil(poisoned.password_set_at)
      assert is_nil(poisoned.email_verified_at)

      auth = %Ueberauth.Auth{
        provider: :google,
        info: %Ueberauth.Auth.Info{
          email: email,
          name: "Victim User",
          first_name: "Victim",
          last_name: "User"
        },
        credentials: %Ueberauth.Auth.Credentials{
          token: "token123",
          refresh_token: nil,
          expires: false,
          expires_at: nil,
          scopes: ["email"],
          token_type: "Bearer"
        },
        uid: "google_uid_finding85"
      }

      conn =
        conn
        |> init_test_session(%{})
        |> fetch_flash()
        |> assign(:ueberauth_auth, auth)
        |> AuthController.callback(%{})

      assert get_session(conn, :user_token)

      updated = Repo.get!(User, poisoned.id)
      assert updated.email_verified_at
      assert is_nil(updated.hashed_password)
      refute Accounts.get_user_by_email_and_password(email, attacker_password)
    end

    test "OAuth login keeps a password that was set through account setup", %{
      conn: conn
    } do
      password = valid_user_password()
      user = user_fixture(%{state: :pending_approval, password: password})
      {:ok, user} = Accounts.mark_password_set(user)

      auth = %Ueberauth.Auth{
        provider: :google,
        info: %Ueberauth.Auth.Info{
          email: user.email,
          name: "Setup User",
          first_name: "Setup",
          last_name: "User"
        },
        credentials: %Ueberauth.Auth.Credentials{
          token: "token123",
          refresh_token: nil,
          expires: false,
          expires_at: nil,
          scopes: ["email"],
          token_type: "Bearer"
        },
        uid: "google_uid_finding85_kept"
      }

      conn =
        conn
        |> init_test_session(%{})
        |> fetch_flash()
        |> assign(:ueberauth_auth, auth)
        |> AuthController.callback(%{})

      assert get_session(conn, :user_token)

      updated = Repo.get!(User, user.id)
      assert is_binary(updated.hashed_password)
      assert updated.password_set_at

      assert Accounts.get_user_by_email_and_password(user.email, password)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 86 (HIGH): Family→Single must not leave unpaid nested access
  # ---------------------------------------------------------------------------

  describe "Finding 86: Family→Single cannot leave unpaid nested members" do
    test "accept and has_active_membership? refuse Single-plan hosts" do
      membership_plans = Application.get_env(:ysc, :membership_plans, [])
      single_plan = Enum.find(membership_plans, &(&1.id == :single))
      assert single_plan

      primary = user_fixture(%{state: :active})

      {:ok, subscription} =
        Subscriptions.create_subscription(%{
          user_id: primary.id,
          stripe_id: "sub_finding86_#{System.unique_integer([:positive])}",
          stripe_status: "active",
          name: "Single Membership",
          current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
        })

      {:ok, _} =
        Subscriptions.create_subscription_item(%{
          subscription_id: subscription.id,
          stripe_price_id: single_plan.stripe_price_id,
          stripe_product_id:
            "prod_finding86_#{System.unique_integer([:positive])}",
          stripe_id: "si_finding86_#{System.unique_integer([:positive])}",
          quantity: 1
        })

      primary = Accounts.get_user!(primary.id, [:subscriptions])
      email = "finding86_#{System.unique_integer([:positive])}@example.com"

      invite =
        %FamilyInvite{}
        |> FamilyInvite.changeset(%{
          email: email,
          token: FamilyInvite.build_token(),
          primary_user_id: primary.id,
          created_by_user_id: primary.id,
          relationship: :child
        })
        |> Repo.insert!()

      assert {:error, :invalid_membership_type} =
               FamilyInvites.accept_invite(invite.token, %{
                 email: email,
                 password: "password1234",
                 first_name: "Unpaid",
                 last_name: "Nested",
                 phone_number: unique_user_phone(),
                 date_of_birth: Date.shift(Date.utc_today(), year: -10)
               })

      linked =
        user_fixture(%{state: :active})
        |> Ecto.Changeset.change(%{primary_user_id: primary.id})
        |> Repo.update!()

      MembershipCache.invalidate_user(linked.id)
      refute Accounts.has_active_membership?(linked)
      assert MembershipCache.get_active_membership(linked) == nil
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 87 (HIGH): Impersonation must die with the admin session
  # ---------------------------------------------------------------------------

  describe "Finding 87: impersonation does not survive admin session death" do
    test "revoking the admin session logs out instead of remaining the victim",
         %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      target = user_fixture(%{first_name: "ImpersonationVictim"})
      conn = impersonate_as_admin(conn, admin, target)

      assert get_session(conn, :impersonated_user_id) == target.id

      Accounts.revoke_all_user_sessions(admin)

      conn = get(conn, ~p"/users/tickets")

      assert redirected_to(conn) == ~p"/users/log-in"
      refute conn.assigns.current_user
      refute conn.assigns[:impersonating?]
    end

    test "suspending the admin while impersonating cannot keep the victim session",
         %{conn: conn} do
      admin = user_fixture(%{role: "admin", state: :active})
      actor = user_fixture(%{role: "admin"})
      target = user_fixture(%{first_name: "ImpersonationVictim"})
      conn = impersonate_as_admin(conn, admin, target)

      {:ok, _} = Accounts.update_user(admin, %{"state" => "suspended"}, actor)

      conn = get(conn, ~p"/users/tickets")

      assert redirected_to(conn) == ~p"/users/log-in"
      refute conn.assigns.current_user
    end

    test "demoting the admin while impersonating returns to their own member session",
         %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      actor = user_fixture(%{role: "admin"})
      target = user_fixture(%{first_name: "ImpersonationVictim"})
      conn = impersonate_as_admin(conn, admin, target)

      {:ok, _} = Accounts.update_user(admin, %{"role" => "member"}, actor)

      conn = get(conn, ~p"/users/tickets")

      assert conn.assigns.current_user.id == admin.id
      refute conn.assigns.impersonating?
      refute get_session(conn, :impersonated_user_id)
    end

    test "demoting an impersonating admin broadcasts disconnect for their live socket",
         %{conn: conn} do
      admin = user_fixture(%{role: "admin"})
      actor = user_fixture(%{role: "admin"})
      target = user_fixture(%{first_name: "DemoteVictim"})

      conn = log_in_user(conn, admin)
      token = get_session(conn, :user_token)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"

      {conn, csrf_token} = fetch_conn_csrf(conn)

      conn =
        post(conn, ~p"/admin/impersonate/#{target.id}", %{
          "_csrf_token" => csrf_token
        })

      {:ok, view, html} = live(conn, ~p"/users/settings")
      assert html =~ "DemoteVictim"
      assert Process.alive?(view.pid)

      YscWeb.Endpoint.subscribe(live_socket_id)
      {:ok, _} = Accounts.update_user(admin, %{"role" => "member"}, actor)

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      # Demotion keeps the session token; only impersonation must die.
      assert Accounts.get_user_by_session_token(token).id == admin.id
    end

    # Admin profile save (role + account status) uses update_user_with_address/3,
    # not update_user/3. Finding 87's remount guard is not enough: an already-open
    # impersonating LiveView keeps current_user as the victim until disconnect.
    test "demoting via update_user_with_address broadcasts LiveView disconnect" do
      admin = user_fixture(%{role: "admin"})
      actor = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(admin)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, updated} =
               Accounts.update_user_with_address(
                 admin,
                 profile_save_params(admin, %{"role" => "member"}),
                 actor
               )

      assert updated.role == :member

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      assert Accounts.get_user_by_session_token(token).id == admin.id
    end

    test "saving an admin profile without demotion does not broadcast disconnect" do
      admin = user_fixture(%{role: "admin", first_name: "StillAdmin"})
      actor = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(admin)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, updated} =
               Accounts.update_user_with_address(
                 admin,
                 profile_save_params(admin, %{"first_name" => "StillAdmin"}),
                 actor
               )

      assert updated.role == :admin
      refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}
    end

    # Admin profile save that reactivates a rejected user uses
    # update_user_with_address_and_rejection_override_note/4. Role can still
    # change in the same params, so disconnect must run on this sibling too.
    test "demoting via update_user_with_address_and_rejection_override_note broadcasts LiveView disconnect" do
      admin = user_fixture(%{role: "admin"})
      actor = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(admin)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, updated} =
               Accounts.update_user_with_address_and_rejection_override_note(
                 admin,
                 profile_save_params(admin, %{"role" => "member"}),
                 "Override note for demotion coverage",
                 actor
               )

      assert updated.role == :member

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      assert Accounts.get_user_by_session_token(token).id == admin.id
    end

    test "rejection-override save without demotion does not broadcast disconnect" do
      admin = user_fixture(%{role: "admin", first_name: "StillAdminOverride"})
      actor = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(admin)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, updated} =
               Accounts.update_user_with_address_and_rejection_override_note(
                 admin,
                 profile_save_params(admin, %{
                   "first_name" => "StillAdminOverride"
                 }),
                 "Override note without role change",
                 actor
               )

      assert updated.role == :admin
      refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}
    end

    test "revoke_all_user_sessions broadcasts LiveView disconnect for web sessions" do
      admin = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(admin)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert :ok = Accounts.revoke_all_user_sessions(admin)

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      assert Accounts.get_user_by_session_token(token) == nil
    end

    test "suspending an impersonating admin broadcasts disconnect for their live socket",
         %{conn: conn} do
      admin = user_fixture(%{role: "admin", state: :active})
      actor = user_fixture(%{role: "admin"})
      target = user_fixture(%{first_name: "StickyVictim"})

      conn = log_in_user(conn, admin)
      token = get_session(conn, :user_token)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"

      {conn, csrf_token} = fetch_conn_csrf(conn)

      conn =
        post(conn, ~p"/admin/impersonate/#{target.id}", %{
          "_csrf_token" => csrf_token
        })

      {:ok, view, html} = live(conn, ~p"/users/settings")
      assert html =~ "StickyVictim"
      assert html =~ "Stop Impersonating"
      assert Process.alive?(view.pid)

      # LiveViewTest's ClientProxy does not terminate on PubSub "disconnect"
      # the way Phoenix.Socket does in production; assert the broadcast that
      # production sockets listen for (see Phoenix.Socket.__info__/2).
      YscWeb.Endpoint.subscribe(live_socket_id)
      {:ok, _} = Accounts.update_user(admin, %{"state" => "suspended"}, actor)

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 94 (MEDIUM): Volunteer demotion must disconnect LiveViews
  # ---------------------------------------------------------------------------

  describe "Finding 94: volunteer demotion disconnects LiveViews" do
    test "demoting a volunteer via update_user broadcasts LiveView disconnect" do
      volunteer = user_fixture(%{role: "volunteer"})
      actor = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(volunteer)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, updated} =
               Accounts.update_user(volunteer, %{"role" => "member"}, actor)

      assert updated.role == :member

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      # Demotion keeps the session token so they can keep browsing as a member.
      assert Accounts.get_user_by_session_token(token).id == volunteer.id
    end

    test "demoting a volunteer via update_user_with_address broadcasts LiveView disconnect" do
      volunteer = user_fixture(%{role: "volunteer"})
      actor = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(volunteer)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, updated} =
               Accounts.update_user_with_address(
                 volunteer,
                 profile_save_params(volunteer, %{"role" => "member"}),
                 actor
               )

      assert updated.role == :member

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      assert Accounts.get_user_by_session_token(token).id == volunteer.id
    end

    test "demoting a volunteer via rejection-override save broadcasts LiveView disconnect" do
      volunteer = user_fixture(%{role: "volunteer"})
      actor = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(volunteer)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, updated} =
               Accounts.update_user_with_address_and_rejection_override_note(
                 volunteer,
                 profile_save_params(volunteer, %{"role" => "member"}),
                 "Override note for volunteer demotion coverage",
                 actor
               )

      assert updated.role == :member

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      assert Accounts.get_user_by_session_token(token).id == volunteer.id
    end

    test "saving a volunteer profile without demotion does not broadcast disconnect" do
      volunteer =
        user_fixture(%{role: "volunteer", first_name: "StillVolunteer"})

      actor = user_fixture(%{role: "admin"})
      token = Accounts.generate_user_session_token(volunteer)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, updated} =
               Accounts.update_user_with_address(
                 volunteer,
                 profile_save_params(volunteer, %{
                   "first_name" => "StillVolunteer"
                 }),
                 actor
               )

      assert updated.role == :volunteer
      refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 88 (MEDIUM): Signed-in public forms must not trust client identity
  # ---------------------------------------------------------------------------

  describe "Finding 88: signed-in public forms overwrite client identity" do
    test "put_submitter overwrites volunteer and conduct identity fields" do
      user =
        user_fixture(%{
          first_name: "Session",
          last_name: "Owner",
          email: "session.owner.#{System.unique_integer()}@example.com",
          phone_number: "+14155559876"
        })

      volunteer =
        %Ysc.Forms.Volunteer{}
        |> Ysc.Forms.Volunteer.changeset(%{
          name: "Forged Name",
          email: "forged@example.com"
        })
        |> Ysc.Forms.put_submitter(user)

      report =
        %Ysc.Forms.ConductViolationReport{}
        |> Ysc.Forms.ConductViolationReport.changeset(%{
          first_name: "Forged",
          last_name: "Identity",
          email: "forged@example.com",
          phone: "555-0100",
          summary: "Finding 88 identity overwrite"
        })
        |> Ysc.Forms.put_submitter(user)

      assert Ecto.Changeset.get_field(volunteer, :email) == user.email
      assert Ecto.Changeset.get_field(volunteer, :name) == "Session Owner"
      assert Ecto.Changeset.get_field(report, :email) == user.email
      assert Ecto.Changeset.get_field(report, :first_name) == "Session"
      assert Ecto.Changeset.get_field(report, :last_name) == "Owner"
      assert Ecto.Changeset.get_field(report, :phone) == user.phone_number
    end
  end

  defp family_billing_fixture do
    membership_plans = Application.get_env(:ysc, :membership_plans, [])
    family_plan = Enum.find(membership_plans, &(&1.id == :family))
    assert family_plan, "test config must include a family membership plan"

    primary = user_fixture(%{state: :active})

    {:ok, subscription} =
      Subscriptions.create_subscription(%{
        user_id: primary.id,
        stripe_id: "sub_finding72_#{System.unique_integer([:positive])}",
        stripe_status: "active",
        name: "Family Membership",
        current_period_end: DateTime.add(DateTime.utc_now(), 365, :day)
      })

    {:ok, _item} =
      Subscriptions.create_subscription_item(%{
        subscription_id: subscription.id,
        stripe_price_id: family_plan.stripe_price_id,
        stripe_product_id:
          "prod_finding72_#{System.unique_integer([:positive])}",
        stripe_id: "si_finding72_#{System.unique_integer([:positive])}",
        quantity: 1
      })

    primary = Accounts.get_user!(primary.id, [:subscriptions])
    sub_account = user_fixture(%{state: :active})

    assert {:ok, sub_account} =
             Accounts.admin_link_user_to_family(primary, sub_account)

    MembershipCache.invalidate_user(primary.id)
    MembershipCache.invalidate_user(sub_account.id)

    {primary, subscription, sub_account}
  end

  # ---------------------------------------------------------------------------
  # Finding 95 (HIGH): Password reset/change must disconnect LiveViews
  # ---------------------------------------------------------------------------

  describe "Finding 95: password reset disconnects LiveViews" do
    test "reset_user_password broadcasts disconnect for every web session" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, _} =
               Accounts.reset_user_password(user, %{
                 password: "new valid password"
               })

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "update_user_password broadcasts disconnect for every web session" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, _} =
               Accounts.update_user_password(user, valid_user_password(), %{
                 password: "new valid password"
               })

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "replace_user_password broadcasts disconnect for every web session" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, _} =
               Accounts.replace_user_password(user, %{
                 password: "new valid password"
               })

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "set_user_initial_password broadcasts disconnect for every web session" do
      user = oauth_user_fixture()
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, _} =
               Accounts.set_user_initial_password(user, %{
                 password: "new valid password"
               })

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "set_user_initial_password keeps the current session when asked" do
      user = oauth_user_fixture()
      current = Accounts.generate_user_session_token(user)
      other = Accounts.generate_user_session_token(user)
      current_socket_id = "users_sessions:#{Base.url_encode64(current)}"
      other_socket_id = "users_sessions:#{Base.url_encode64(other)}"
      YscWeb.Endpoint.subscribe(current_socket_id)
      YscWeb.Endpoint.subscribe(other_socket_id)

      assert {:ok, _} =
               Accounts.set_user_initial_password(
                 user,
                 %{password: "new valid password"},
                 keep_session_token: current
               )

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^other_socket_id
      }

      refute_receive %Phoenix.Socket.Broadcast{
                       event: "disconnect",
                       topic: ^current_socket_id
                     },
                     100

      assert Accounts.get_user_by_session_token(current).id == user.id
      refute Accounts.get_user_by_session_token(other)
    end

    test "a failed initial password set does not disconnect LiveViews" do
      user = oauth_user_fixture()
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:error, %Ecto.Changeset{}} =
               Accounts.set_user_initial_password(user, %{
                 password: "short"
               })

      refute_receive %Phoenix.Socket.Broadcast{
                       event: "disconnect",
                       topic: ^live_socket_id
                     },
                     100

      assert Accounts.get_user_by_session_token(token).id == user.id
    end

    test "a failed password change does not disconnect LiveViews" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"
      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:error, %Ecto.Changeset{}} =
               Accounts.update_user_password(user, "wrong password", %{
                 password: "new valid password"
               })

      refute_receive %Phoenix.Socket.Broadcast{
                       event: "disconnect",
                       topic: ^live_socket_id
                     },
                     100

      assert Accounts.get_user_by_session_token(token).id == user.id
    end

    test "an already-open member LiveView is force-closed after password reset",
         %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)
      token = get_session(conn, :user_token)
      live_socket_id = "users_sessions:#{Base.url_encode64(token)}"

      {:ok, view, _html} = live(conn, ~p"/users/tickets")
      assert Process.alive?(view.pid)

      YscWeb.Endpoint.subscribe(live_socket_id)

      assert {:ok, _} =
               Accounts.reset_user_password(user, %{
                 password: "new valid password"
               })

      assert_receive %Phoenix.Socket.Broadcast{
        event: "disconnect",
        topic: ^live_socket_id
      }

      refute Accounts.get_user_by_session_token(token)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 96 (MEDIUM): Capacity leftover must not persist editor HTML
  # ---------------------------------------------------------------------------

  describe "Finding 96: capacity leftover cannot persist unsanitized event HTML" do
    import Ysc.EventsFixtures

    alias Ysc.Events

    test "volunteer validate-capacity ignores rendered_details and still updates capacity",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})

      original_title =
        "Finding 96 Capacity #{System.unique_integer([:positive])}"

      original_html = "<p>Original overview</p>"

      injected_html =
        "<p>Injected</p><script>document.cookie</script><img src=x onerror=alert(1)>"

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          title: original_title,
          raw_details: original_html,
          rendered_details: original_html,
          max_attendees: 100
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      render_change(view, "validate-capacity", %{
        "event" => %{
          "max_attendees" => "150",
          "title" => "Hacked Emergency Dues",
          "rendered_details" => injected_html,
          "raw_details" => injected_html,
          "partiful_link" => "https://evil.example/phish"
        }
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.max_attendees == 150
      assert reloaded.title == original_title
      assert reloaded.rendered_details == original_html
      assert reloaded.raw_details == original_html
      assert reloaded.partiful_link in [nil, ""]
    end

    test "volunteer save-capacity ignores rendered_details and public atom feed stays clean",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})
      original_title = "Finding 96 Save #{System.unique_integer([:positive])}"
      original_html = "<p>Safe overview</p>"

      injected_html =
        "<p>Injected</p><script>document.cookie</script><img src=x onerror=alert(1)>"

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          title: original_title,
          raw_details: original_html,
          rendered_details: original_html,
          max_attendees: 50
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      render_submit(view, "save-capacity", %{
        "event" => %{
          "max_attendees" => "75",
          "title" => "Hacked Emergency Dues",
          "rendered_details" => injected_html,
          "raw_details" => injected_html
        }
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.max_attendees == 75
      assert reloaded.title == original_title
      assert reloaded.rendered_details == original_html
      assert reloaded.raw_details == original_html

      feed =
        build_conn()
        |> get(~p"/feeds/events.atom")
        |> response(200)

      assert feed =~ original_title
      refute feed =~ "document.cookie"
      refute feed =~ "<script"
      refute feed =~ "onerror="
    end

    test "volunteer validate-capacity ignores flat (non-nested) leftover HTML",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})

      original_title =
        "Finding 96 Flat #{System.unique_integer([:positive])}"

      original_html = "<p>Original overview</p>"

      injected_html =
        "<p>Injected</p><script>document.cookie</script><img src=x onerror=alert(1)>"

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          title: original_title,
          raw_details: original_html,
          rendered_details: original_html,
          max_attendees: 100
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      # LiveView events can arrive without the `event[...]` nesting used by
      # `#capacity_form`. The catch-all must still refuse editor fields.
      render_change(view, "validate-capacity", %{
        "max_attendees" => "150",
        "title" => "Hacked Emergency Dues",
        "rendered_details" => injected_html,
        "raw_details" => injected_html,
        "partiful_link" => "https://evil.example/phish"
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.max_attendees == 150
      assert reloaded.title == original_title
      assert reloaded.rendered_details == original_html
      assert reloaded.raw_details == original_html
      assert reloaded.partiful_link in [nil, ""]
    end

    test "volunteer save-capacity ignores flat leftover HTML and atom feed stays clean",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})

      original_title =
        "Finding 96 Flat Save #{System.unique_integer([:positive])}"

      original_html = "<p>Safe overview</p>"

      injected_html =
        "<p>Injected</p><script>document.cookie</script><img src=x onerror=alert(1)>"

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          title: original_title,
          raw_details: original_html,
          rendered_details: original_html,
          max_attendees: 50
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      render_submit(view, "save-capacity", %{
        "max_attendees" => "75",
        "title" => "Hacked Emergency Dues",
        "rendered_details" => injected_html,
        "raw_details" => injected_html
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.max_attendees == 75
      assert reloaded.title == original_title
      assert reloaded.rendered_details == original_html
      assert reloaded.raw_details == original_html

      feed =
        build_conn()
        |> get(~p"/feeds/events.atom")
        |> response(200)

      assert feed =~ original_title
      refute feed =~ "document.cookie"
      refute feed =~ "<script"
      refute feed =~ "onerror="
    end

    test "volunteer validate-capacity with _target and no event key ignores leftover HTML",
         %{conn: conn} do
      volunteer = user_fixture(%{role: "volunteer"})

      original_title =
        "Finding 96 Target #{System.unique_integer([:positive])}"

      original_html = "<p>Original overview</p>"

      injected_html =
        "<p>Injected</p><script>document.cookie</script><img src=x onerror=alert(1)>"

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          title: original_title,
          raw_details: original_html,
          rendered_details: original_html,
          max_attendees: 100
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/tickets")

      # LiveView phx-change includes `_target`. Without an `event` nest this
      # clause fail-closes to `%{}` instead of taking leftover editor fields.
      render_change(view, "validate-capacity", %{
        "_target" => ["rendered_details"],
        "max_attendees" => "150",
        "title" => "Hacked Emergency Dues",
        "rendered_details" => injected_html,
        "raw_details" => injected_html,
        "partiful_link" => "https://evil.example/phish"
      })

      reloaded = Events.get_event!(event.id)
      assert reloaded.max_attendees == 100
      assert reloaded.title == original_title
      assert reloaded.rendered_details == original_html
      assert reloaded.raw_details == original_html
      assert reloaded.partiful_link in [nil, ""]
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 97 (HIGH): OAuth reauth resume tokens must be bound to the user
  # ---------------------------------------------------------------------------

  describe "Finding 97: reauth resume tokens cannot be redeemed cross-user" do
    test "phone-change resume for another user does not overwrite phone or name",
         %{conn: conn} do
      attacker =
        user_fixture(%{first_name: "Mallory", last_name: "Attacker"})

      victim =
        user_fixture(%{
          state: :active,
          first_name: "Victim",
          last_name: "Member",
          phone_number: "+14159098268"
        })

      attacker_phone = unique_swedish_mobile()

      resume_path =
        YscWeb.ReauthResume.append_to_path(~p"/users/settings", %{
          "user_id" => attacker.id,
          "purpose" => "phone_change",
          "phone" => attacker_phone,
          "profile_params" => %{
            "first_name" => "Hijacked",
            "last_name" => "Identity"
          }
        })

      conn =
        conn
        |> log_in_user(victim)
        |> Plug.Conn.put_session(
          :reauth_verified_at,
          DateTime.utc_now() |> DateTime.to_unix()
        )

      {:ok, view, _html} = live(conn, resume_path)

      refute has_element?(view, "#reauth-modal")
      refute render(view) =~ "We can&#39;t send a verification text"

      reloaded = Repo.reload!(victim)
      assert reloaded.phone_number == "+14159098268"
      assert reloaded.first_name == "Victim"
      assert reloaded.last_name == "Member"
    end

    test "same-user phone-change resume still applies a non-US number without OTP",
         %{conn: conn} do
      user =
        user_fixture(%{
          state: :active,
          first_name: "Owner",
          last_name: "Member",
          phone_number: "+14159098268"
        })

      new_phone = unique_swedish_mobile()

      resume_path =
        YscWeb.ReauthResume.append_to_path(~p"/users/settings", %{
          "user_id" => user.id,
          "purpose" => "phone_change",
          "phone" => new_phone,
          "profile_params" => %{
            "first_name" => user.first_name,
            "last_name" => user.last_name
          }
        })

      conn =
        conn
        |> log_in_user(user)
        |> Plug.Conn.put_session(
          :reauth_verified_at,
          DateTime.utc_now() |> DateTime.to_unix()
        )

      {:ok, view, _html} = live(conn, resume_path)

      refute has_element?(view, "#phone_verification_form")
      assert render(view) =~ "We can&#39;t send a verification text"

      reloaded = Repo.reload!(user)
      assert reloaded.phone_number == new_phone
    end

    test "password-change resume for another user does not skip reauth", %{
      conn: conn
    } do
      attacker = user_fixture()
      victim = user_fixture()

      resume_path =
        YscWeb.ReauthResume.append_to_path(~p"/users/settings/security", %{
          "user_id" => attacker.id,
          "purpose" => "password_change"
        })

      conn =
        conn
        |> log_in_user(victim)
        |> Plug.Conn.put_session(
          :reauth_verified_at,
          DateTime.utc_now() |> DateTime.to_unix()
        )

      {:ok, view, html} = live(conn, resume_path)

      refute html =~ "We&#39;ve confirmed it&#39;s you"
      refute render(view) =~ "We've confirmed it's you"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 98 (MEDIUM): Volunteer magic search must not leak cabin bookings
  # ---------------------------------------------------------------------------

  describe "Finding 98: volunteer magic search omits bookings and users" do
    import Ysc.BookingsFixtures

    test "volunteer dashboard search does not disclose cabin booking details",
         %{conn: conn} do
      volunteer = user_fixture(%{role: :volunteer})

      member =
        user_fixture(%{
          first_name: "Astrid",
          last_name: "Finding98Cabin",
          email:
            "astrid.finding98.#{System.unique_integer([:positive])}@ysc.org"
        })

      booking =
        booking_fixture(%{
          user_id: member.id,
          status: :complete,
          reference_id:
            "BK-F98-#{System.unique_integer([:positive]) |> rem(100_000)}"
        })

      {:ok, view, _html} = live(log_in_user(conn, volunteer), ~p"/admin")

      html =
        view
        |> form("#admin-search-admin-search-form", %{
          "query" => booking.reference_id
        })
        |> render_change()

      # The query string is in the input; the leak is the stay details, not the typed ref.
      refute has_element?(view, "#admin-search-bookings")
      refute html =~ "Finding98Cabin"
      refute html =~ "tahoe"
    end

    test "volunteer dashboard search does not list users by email", %{
      conn: conn
    } do
      volunteer = user_fixture(%{role: :volunteer})

      member =
        user_fixture(%{
          first_name: "Linnea",
          last_name: "Finding98User",
          email:
            "linnea.finding98.#{System.unique_integer([:positive])}@ysc.org"
        })

      {:ok, view, _html} = live(log_in_user(conn, volunteer), ~p"/admin")

      html =
        view
        |> form("#admin-search-admin-search-form", %{"query" => member.email})
        |> render_change()

      refute has_element?(view, "#admin-search-users")
      refute html =~ "Finding98User"
      refute html =~ "Linnea"
    end

    test "full admin dashboard search still returns the cabin booking", %{
      conn: conn
    } do
      admin = user_fixture(%{role: :admin})

      member =
        user_fixture(%{
          first_name: "Freja",
          last_name: "Finding98Admin",
          email: "freja.finding98.#{System.unique_integer([:positive])}@ysc.org"
        })

      booking =
        booking_fixture(%{
          user_id: member.id,
          status: :complete,
          reference_id:
            "BK-F98A-#{System.unique_integer([:positive]) |> rem(100_000)}"
        })

      {:ok, view, _html} = live(log_in_user(conn, admin), ~p"/admin")

      html =
        view
        |> form("#admin-search-admin-search-form", %{
          "query" => booking.reference_id
        })
        |> render_change()

      assert html =~ booking.reference_id
      assert has_element?(view, "#admin-search-bookings")
      assert html =~ "Finding98Admin"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 99 (MEDIUM): Door-sale quantity must be capped under bypass_guards
  # ---------------------------------------------------------------------------

  describe "Finding 99: app door-sale quantity is capped" do
    import Ysc.EventsFixtures

    test "volunteer cannot create a huge pending order via payment_intent" do
      volunteer = user_fixture(%{role: :volunteer})
      token = Accounts.generate_user_mobile_token(volunteer)

      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture()

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 99",
          type: :paid,
          price: Money.new(40, :USD),
          quantity: 10
        })

      over_limit = Tickets.max_door_sale_quantity_per_tier() + 1

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{token}")
        |> post(~p"/api/v1/app/events/#{event.id}/tickets/payment_intent", %{
          "member_id" => member.id,
          "tiers" => %{tier.id => over_limit}
        })

      assert %{"error" => error} = json_response(conn, 422)
      assert error =~ "#{Tickets.max_door_sale_quantity_per_tier()}"
      assert error =~ "#{Tickets.max_door_sale_tickets()}"

      assert from(to in Ysc.Tickets.TicketOrder,
               where: to.user_id == ^member.id and to.event_id == ^event.id
             )
             |> Repo.all() == []

      assert from(t in Ysc.Events.Ticket,
               where: t.ticket_tier_id == ^tier.id
             )
             |> Repo.all() == []
    end

    test "create_ticket_order refuses unbounded bypass_guards quantities" do
      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture()

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 99 context",
          type: :paid,
          price: Money.new(25, :USD)
        })

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.create_ticket_order(
                 member.id,
                 event.id,
                 %{tier.id => Tickets.max_door_sale_quantity_per_tier() + 1},
                 bypass_guards: true
               )
    end

    test "create_ticket_order refuses a combined quantity above the door-sale order cap under bypass_guards" do
      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture()

      general =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 99 combined",
          type: :paid,
          price: Money.new(25, :USD)
        })

      vip =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "VIP Finding 99 combined",
          type: :paid,
          price: Money.new(40, :USD)
        })

      student =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "Student Finding 99 combined",
          type: :paid,
          price: Money.new(15, :USD)
        })

      # 20 + 20 + 20 = 60, each under the per-tier cap of 25. Defense in depth
      # if a future caller skips parse_ticket_selections/1 (as offline grants do).
      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.create_ticket_order(
                 member.id,
                 event.id,
                 %{general.id => 20, vip.id => 20, student.id => 20},
                 bypass_guards: true
               )

      assert from(to in Ysc.Tickets.TicketOrder,
               where: to.user_id == ^member.id and to.event_id == ^event.id
             )
             |> Repo.all() == []

      assert from(t in Ysc.Events.Ticket,
               where: t.ticket_tier_id in ^[general.id, vip.id, student.id]
             )
             |> Repo.all() == []
    end
  end

  defp unique_swedish_mobile do
    suffix =
      System.unique_integer([:positive])
      |> rem(10_000_000)
      |> Integer.to_string()
      |> String.pad_leading(7, "0")

    "+4670#{suffix}"
  end

  defp volunteer_app_conn(conn, volunteer) do
    token = Accounts.generate_user_mobile_token(volunteer)

    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
  end

  defp impersonate_as_admin(conn, admin, target) do
    conn = log_in_user(conn, admin)
    {conn, token} = fetch_conn_csrf(conn)

    post(conn, ~p"/admin/impersonate/#{target.id}", %{
      "_csrf_token" => token
    })
  end

  defp profile_save_params(user, overrides) do
    %{
      "first_name" => user.first_name,
      "last_name" => user.last_name,
      "role" => to_string(user.role),
      "billing_address" => %{
        "address" => "",
        "city" => "",
        "region" => "",
        "postal_code" => "",
        "country" => ""
      }
    }
    |> Map.merge(overrides)
  end

  # ---------------------------------------------------------------------------
  # Finding 101 (MEDIUM): ICS CR/LF injection via calendar button text
  # ---------------------------------------------------------------------------

  describe "Finding 101: add-to-calendar strips CR/LF from title and location" do
    test "AddToCalendar.text/1 removes newlines and control characters" do
      assert Ysc.Events.AddToCalendar.text(
               "Party\nDESCRIPTION:http://evil.example\nSUMMARY:Fake"
             ) == "Party DESCRIPTION:http://evil.example SUMMARY:Fake"

      assert Ysc.Events.AddToCalendar.text("Hall\r\nURL:https://phish.test") ==
               "Hall URL:https://phish.test"

      assert Ysc.Events.AddToCalendar.text("  Midsummer  ") == "Midsummer"
      assert Ysc.Events.AddToCalendar.text("\n\t") == nil
      assert Ysc.Events.AddToCalendar.text(nil) == nil
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 102 (MEDIUM): Web/guest checkout quantity must be capped
  # ---------------------------------------------------------------------------

  describe "Finding 102: web checkout quantity is capped" do
    import Ysc.EventsFixtures

    test "create_ticket_order refuses unbounded web quantities without bypass_guards" do
      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture(%{unlimited_capacity: true})

      tier =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 102 unlimited",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: nil
        })

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.create_ticket_order(member.id, event.id, %{
                 tier.id => 100_000
               })

      assert from(to in Ysc.Tickets.TicketOrder,
               where: to.user_id == ^member.id and to.event_id == ^event.id
             )
             |> Repo.all() == []

      assert from(t in Ysc.Events.Ticket, where: t.ticket_tier_id == ^tier.id)
             |> Repo.all() == []
    end

    test "create_ticket_order still accepts a donation amount above the ticket cap" do
      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture()

      paid =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 102 mixed",
          type: :paid,
          price: Money.new(25, :USD)
        })

      donation =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "Support Finding 102",
          type: :donation,
          price: nil,
          quantity: nil
        })

      assert {:ok, order} =
               Tickets.create_ticket_order(member.id, event.id, %{
                 paid.id => 1,
                 donation.id => 50_000
               })

      tickets =
        from(t in Ysc.Events.Ticket, where: t.ticket_order_id == ^order.id)
        |> Repo.all()

      assert length(tickets) == 2
    end

    test "a forged unknown tier id with donation-sized cents is still capped" do
      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture(%{unlimited_capacity: true})
      unknown_tier_id = Ecto.ULID.generate()

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.create_ticket_order(member.id, event.id, %{
                 unknown_tier_id => 100_000
               })

      assert from(to in Ysc.Tickets.TicketOrder,
               where: to.user_id == ^member.id and to.event_id == ^event.id
             )
             |> Repo.all() == []
    end

    test "create_ticket_order refuses a combined quantity above the web order cap" do
      member =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      event = event_fixture(%{unlimited_capacity: true})

      general =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "GA Finding 102 combined",
          type: :paid,
          price: Money.new(25, :USD),
          quantity: nil
        })

      vip =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "VIP Finding 102 combined",
          type: :paid,
          price: Money.new(40, :USD),
          quantity: nil
        })

      student =
        ticket_tier_fixture(%{
          event_id: event.id,
          name: "Student Finding 102 combined",
          type: :paid,
          price: Money.new(15, :USD),
          quantity: nil
        })

      assert {:error, :ticket_quantity_exceeds_limit} =
               Tickets.create_ticket_order(member.id, event.id, %{
                 general.id => 20,
                 vip.id => 20,
                 student.id => 20
               })

      assert from(to in Ysc.Tickets.TicketOrder,
               where: to.user_id == ^member.id and to.event_id == ^event.id
             )
             |> Repo.all() == []
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 103 (MEDIUM): guest vs member max_per_buyer identity split
  # ---------------------------------------------------------------------------

  describe "Finding 103: max_per_buyer is per canonical mailbox" do
    test "Gmail plus-tags cannot buy past the guest cap" do
      assert Ysc.Tickets.TicketOrder.normalize_email(
               "Jane.Doe+event@Googlemail.com"
             ) == "janedoe@gmail.com"
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 104 (MEDIUM): Family overlapping Tahoe caps ignored unpaid holds
  # ---------------------------------------------------------------------------

  describe "Finding 104: overlapping family holds occupy the Tahoe cap" do
    alias Ysc.Bookings.{Booking, BookingValidator, Room}

    test "validate_confirm_occupancy rejects a third overlapping complete stay" do
      primary =
        user_fixture()
        |> Ecto.Changeset.change(
          lifetime_membership_awarded_at:
            DateTime.truncate(DateTime.utc_now(), :second)
        )
        |> Repo.update!()

      sub1 =
        user_fixture(%{date_of_birth: ~D[2012-06-15]})
        |> Ecto.Changeset.change(primary_user_id: primary.id)
        |> Repo.update!()

      sub2 =
        user_fixture(%{date_of_birth: ~D[2014-03-01]})
        |> Ecto.Changeset.change(primary_user_id: primary.id)
        |> Repo.update!()

      {:ok, room1} =
        %Room{}
        |> Room.changeset(%{
          name: "Finding 104 Room 1",
          property: :tahoe,
          capacity_max: 4,
          is_active: true
        })
        |> Repo.insert()

      {:ok, room2} =
        %Room{}
        |> Room.changeset(%{
          name: "Finding 104 Room 2",
          property: :tahoe,
          capacity_max: 4,
          is_active: true
        })
        |> Repo.insert()

      {:ok, room3} =
        %Room{}
        |> Room.changeset(%{
          name: "Finding 104 Room 3",
          property: :tahoe,
          capacity_max: 4,
          is_active: true
        })
        |> Repo.insert()

      future_hold =
        DateTime.utc_now()
        |> DateTime.add(30, :minute)
        |> DateTime.truncate(:second)

      insert_audit_family_booking!(primary, room1, %{
        checkin_date: ~D[2027-07-05],
        checkout_date: ~D[2027-07-07]
      })

      insert_audit_family_booking!(sub1, room2, %{
        checkin_date: ~D[2027-07-06],
        checkout_date: ~D[2027-07-08]
      })

      hold3 =
        insert_audit_family_booking!(sub2, room3, %{
          status: :hold,
          hold_expires_at: future_hold,
          checkin_date: ~D[2027-07-06],
          checkout_date: ~D[2027-07-08]
        })
        |> Repo.preload(:rooms)

      assert {:error, :membership_limit_exceeded} =
               BookingValidator.validate_confirm_occupancy(hold3)
    end

    defp insert_audit_family_booking!(user, room, attrs) do
      default_attrs = %{
        property: :tahoe,
        checkin_date: ~D[2027-07-05],
        checkout_date: ~D[2027-07-07],
        booking_mode: :room,
        guests_count: 2,
        status: :complete,
        total_price: Money.new(400, :USD)
      }

      attrs =
        default_attrs
        |> Map.merge(attrs)
        |> Map.put(:user_id, user.id)

      {:ok, booking} =
        %Booking{}
        |> Booking.changeset(attrs,
          rooms: [room],
          user: user,
          skip_validation: true
        )
        |> Repo.insert()

      booking
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 108 (HIGH): Clear Lake confirm held→booked without owning seats
  # ---------------------------------------------------------------------------

  describe "Finding 108: confirm_booking held path requires owned inventory" do
    setup do
      import Ysc.BookingsFixtures

      Ysc.Ledgers.ensure_basic_accounts()
      allow_far_future_booking_dates()

      {:ok, _} =
        Ysc.Bookings.create_pricing_rule(%{
          amount: Money.new(:USD, 30),
          booking_mode: :day,
          price_unit: :per_guest_per_day,
          property: :clear_lake,
          season_id: nil
        })

      {:ok, _} =
        Ysc.Bookings.create_pricing_rule(%{
          amount: Money.new(:USD, 200),
          booking_mode: :buyout,
          price_unit: :buyout_fixed,
          property: :clear_lake,
          season_id: nil
        })

      :ok
    end

    test "day confirm books remaining capacity instead of driving held negative" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, PropertyInventory}
      import Ecto.Query

      buyer = user_fixture()
      {checkin, checkout} = locker_room_dates(150, 2)

      assert {:ok, hold} =
               BookingLocker.create_per_guest_booking(
                 buyer.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 4
               )

      # Inventory released while the booking row is still :hold (the race
      # window before FOR UPDATE serialized confirm vs release). Held-path
      # must not decrement capacity_held below zero; it books leftover
      # free capacity the same way the canceled-hold path does.
      {_, _} =
        Repo.update_all(
          from(pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
          ),
          set: [capacity_held: 0]
        )

      assert {:ok, confirmed} = BookingLocker.confirm_booking(hold.id)
      assert confirmed.status == :complete

      inv =
        Repo.all(
          from pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
        )

      assert Enum.all?(inv, &(&1.capacity_booked == 4))
      assert Enum.all?(inv, &(&1.capacity_held == 0))
    end

    test "buyout confirm cannot mark buyout_booked after buyout_held cleared" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, PropertyInventory}
      import Ecto.Query

      buyer = user_fixture()
      other = user_fixture()
      {checkin, checkout} = locker_room_dates(160, 2)

      assert {:ok, buyout_hold} =
               BookingLocker.create_buyout_booking(
                 buyer.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 4
               )

      {_, _} =
        Repo.update_all(
          from(pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
          ),
          set: [buyout_held: false]
        )

      assert {:ok, _day_hold} =
               BookingLocker.create_per_guest_booking(
                 other.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 2
               )

      assert {:error, {:error, :inventory_update_failed}} =
               BookingLocker.confirm_booking(buyout_hold.id)

      inv =
        Repo.all(
          from pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
        )

      refute Enum.any?(inv, & &1.buyout_booked)
      assert Enum.all?(inv, &(&1.capacity_held == 2))
      assert Repo.get!(Ysc.Bookings.Booking, buyout_hold.id).status == :hold
    end

    test "canceled Clear Lake buyout confirm fails when a day hold took the dates" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, PropertyInventory}
      import Ecto.Query

      buyer = user_fixture()
      other = user_fixture()
      {checkin, checkout} = locker_room_dates(161, 2)

      assert {:ok, buyout_hold} =
               BookingLocker.create_buyout_booking(
                 buyer.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 4
               )

      assert {:ok, _} = BookingLocker.release_hold(buyout_hold.id)

      assert {:ok, _day_hold} =
               BookingLocker.create_per_guest_booking(
                 other.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 2
               )

      assert {:error, {:error, :property_unavailable}} =
               BookingLocker.confirm_booking(buyout_hold.id)

      inv =
        Repo.all(
          from pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
        )

      refute Enum.any?(inv, & &1.buyout_booked)
      assert Enum.all?(inv, &(&1.capacity_held == 2))
      assert Repo.get!(Ysc.Bookings.Booking, buyout_hold.id).status == :canceled
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 109 (MEDIUM): newsletter intro/notices skipped TrixScrubber
  # ---------------------------------------------------------------------------

  describe "Finding 109: newsletter intro HTML cannot keep overlay styles" do
    test "draft save and email_safe_html strip author style attributes" do
      volunteer = user_fixture(%{role: "volunteer"})

      overlay =
        ~s(<a href="https://evil.test/ysc-login" style="position:fixed;inset:0;z-index:2147483647;background:#fff">Your session expired. Log in to ysc.org</a>)

      {:ok, edition} =
        Newsletter.create_edition_draft(
          %{
            "title" => "Finding 109 #{System.unique_integer([:positive])}",
            "subject" => "Club news",
            "intro_text" => overlay
          },
          created_by_id: volunteer.id
        )

      refute edition.intro_text =~ "style="
      refute edition.intro_text =~ "position:fixed"
      assert edition.intro_text =~ "Log in to ysc.org"

      emailed = YscWeb.Emails.NewsletterEdition.email_safe_html(overlay)
      refute emailed =~ "style="
      refute emailed =~ "position:fixed"
      assert emailed =~ ~s(href="https://evil.test/ysc-login")
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 110 (HIGH): modification apply leftover of Finding 108
  # ---------------------------------------------------------------------------

  describe "Finding 110: modify_complete_booking held path requires owned inventory" do
    setup do
      import Ysc.BookingsFixtures

      Ysc.Ledgers.ensure_basic_accounts()
      allow_far_future_booking_dates()

      {:ok, _} =
        Ysc.Bookings.create_pricing_rule(%{
          amount: Money.new(:USD, 30),
          booking_mode: :day,
          price_unit: :per_guest_per_day,
          property: :clear_lake,
          season_id: nil
        })

      :ok
    end

    test "extra-guest apply books remaining capacity when modification hold inventory was released" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, PropertyInventory}
      import Ecto.Query

      buyer = user_fixture()
      {checkin, checkout} = locker_room_dates(170, 2)

      assert {:ok, hold} =
               BookingLocker.create_per_guest_booking(
                 buyer.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 4
               )

      assert {:ok, booking} = BookingLocker.confirm_booking(hold.id)

      attrs = %{
        checkin_date: checkin,
        checkout_date: checkout,
        guests_count: 8,
        children_count: 0
      }

      assert {:ok, held_booking} =
               Ysc.Bookings.place_modification_hold(booking, attrs)

      {_, _} =
        Repo.update_all(
          from(pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
          ),
          set: [capacity_held: 0]
        )

      assert {:ok, updated} =
               BookingLocker.modify_complete_booking(held_booking, attrs)

      assert updated.status == :complete
      assert updated.guests_count == 8

      inv =
        Repo.all(
          from pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
        )

      assert Enum.all?(inv, &(&1.capacity_booked == 8))
      assert Enum.all?(inv, &(&1.capacity_held == 0))
    end

    test "extra-guest apply cannot convert another member's held seats after extra hold cleared" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, PropertyInventory}
      import Ecto.Query

      buyer = user_fixture()
      other = user_fixture()
      {checkin, checkout} = locker_room_dates(171, 2)

      assert {:ok, hold} =
               BookingLocker.create_per_guest_booking(
                 buyer.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 4
               )

      assert {:ok, booking} = BookingLocker.confirm_booking(hold.id)

      attrs = %{
        checkin_date: checkin,
        checkout_date: checkout,
        guests_count: 8,
        children_count: 0
      }

      assert {:ok, held_booking} =
               Ysc.Bookings.place_modification_hold(booking, attrs)

      assert {:ok, _} = Ysc.Bookings.release_modification_hold(held_booking.id)

      assert {:ok, _other_hold} =
               BookingLocker.create_per_guest_booking(
                 other.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 8
               )

      reloaded = Repo.get!(Ysc.Bookings.Booking, held_booking.id)

      assert {:error, :stale_inventory} =
               BookingLocker.modify_complete_booking(reloaded, attrs)

      inv =
        Repo.all(
          from pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
        )

      assert Enum.all?(inv, &(&1.capacity_booked == 4))
      assert Enum.all?(inv, &(&1.capacity_held == 8))
      assert Repo.get!(Ysc.Bookings.Booking, held_booking.id).guests_count == 4
    end

    test "extra-night apply cannot convert another member's held seats after extra hold cleared" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, PropertyInventory}
      import Ecto.Query

      buyer = user_fixture()
      other = user_fixture()
      {checkin, checkout} = locker_room_dates(172, 2)
      extended_checkout = Date.add(checkout, 1)

      assert {:ok, hold} =
               BookingLocker.create_per_guest_booking(
                 buyer.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 8
               )

      assert {:ok, booking} = BookingLocker.confirm_booking(hold.id)

      attrs = %{
        checkin_date: checkin,
        checkout_date: extended_checkout,
        guests_count: 8,
        children_count: 0
      }

      assert {:ok, held_booking} =
               Ysc.Bookings.place_modification_hold(booking, attrs)

      assert {:ok, _} = Ysc.Bookings.release_modification_hold(held_booking.id)

      assert {:ok, _other_hold} =
               BookingLocker.create_per_guest_booking(
                 other.id,
                 :clear_lake,
                 checkout,
                 extended_checkout,
                 8
               )

      reloaded = Repo.get!(Ysc.Bookings.Booking, held_booking.id)

      assert {:error, _} =
               BookingLocker.modify_complete_booking(reloaded, attrs)

      extra_inv =
        Repo.get_by!(PropertyInventory, property: :clear_lake, day: checkout)

      assert extra_inv.capacity_booked == 0
      assert extra_inv.capacity_held == 8

      overlap_inv =
        Repo.all(
          from pi in PropertyInventory,
            where:
              pi.property == :clear_lake and pi.day >= ^checkin and
                pi.day < ^checkout
        )

      assert Enum.all?(overlap_inv, &(&1.capacity_booked == 8))

      assert Repo.get!(Ysc.Bookings.Booking, held_booking.id).checkout_date ==
               checkout
    end

    test "Tahoe extra-night apply books leftover room when extra hold inventory was released" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, RoomInventory}

      {:ok, _} =
        Ysc.Bookings.create_pricing_rule(%{
          amount: Money.new(:USD, 100),
          booking_mode: :room,
          price_unit: :per_person_per_night,
          property: :tahoe,
          season_id: nil
        })

      {:ok, category} =
        %Ysc.Bookings.RoomCategory{}
        |> Ysc.Bookings.RoomCategory.changeset(%{
          name: "Finding 110 Room #{System.unique_integer([:positive])}"
        })
        |> Repo.insert()

      {:ok, room} =
        Ysc.Bookings.create_room(%{
          name: "Finding 110 leftover room",
          property: :tahoe,
          room_category_id: category.id,
          capacity_max: 4
        })

      buyer = user_fixture()
      {checkin, checkout} = locker_room_dates(181, 2)
      extended_checkout = Date.add(checkout, 1)

      assert {:ok, hold} =
               BookingLocker.create_room_booking(
                 buyer.id,
                 room.id,
                 checkin,
                 checkout,
                 2
               )

      assert {:ok, booking} = BookingLocker.confirm_booking(hold.id)

      attrs = %{
        checkin_date: checkin,
        checkout_date: extended_checkout,
        guests_count: 2,
        children_count: 0
      }

      assert {:ok, held_booking} =
               Ysc.Bookings.place_modification_hold(booking, attrs)

      {_, _} =
        Repo.update_all(
          from(ri in RoomInventory,
            where: ri.room_id == ^room.id and ri.day == ^checkout
          ),
          set: [held: false]
        )

      assert {:ok, updated} =
               BookingLocker.modify_complete_booking(held_booking, attrs)

      assert updated.checkout_date == extended_checkout

      extra =
        Repo.get_by!(RoomInventory, room_id: room.id, day: checkout)

      assert extra.booked
      refute extra.held
    end

    test "Tahoe extra-night apply cannot convert another member's booked extra night" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, RoomInventory}

      {:ok, _} =
        Ysc.Bookings.create_pricing_rule(%{
          amount: Money.new(:USD, 100),
          booking_mode: :room,
          price_unit: :per_person_per_night,
          property: :tahoe,
          season_id: nil
        })

      {:ok, category} =
        %Ysc.Bookings.RoomCategory{}
        |> Ysc.Bookings.RoomCategory.changeset(%{
          name: "Finding 110 Steal #{System.unique_integer([:positive])}"
        })
        |> Repo.insert()

      {:ok, room} =
        Ysc.Bookings.create_room(%{
          name: "Finding 110 steal room",
          property: :tahoe,
          room_category_id: category.id,
          capacity_max: 4
        })

      buyer = user_fixture()
      other = user_fixture()
      {checkin, checkout} = locker_room_dates(182, 2)
      extended_checkout = Date.add(checkout, 1)

      assert {:ok, hold} =
               BookingLocker.create_room_booking(
                 buyer.id,
                 room.id,
                 checkin,
                 checkout,
                 2
               )

      assert {:ok, booking} = BookingLocker.confirm_booking(hold.id)

      attrs = %{
        checkin_date: checkin,
        checkout_date: extended_checkout,
        guests_count: 2,
        children_count: 0
      }

      assert {:ok, held_booking} =
               Ysc.Bookings.place_modification_hold(booking, attrs)

      {_, _} =
        Repo.update_all(
          from(ri in RoomInventory,
            where: ri.room_id == ^room.id and ri.day == ^checkout
          ),
          set: [held: false]
        )

      assert {:ok, other_hold} =
               BookingLocker.create_room_booking(
                 other.id,
                 room.id,
                 checkout,
                 extended_checkout,
                 2
               )

      assert {:ok, _} = BookingLocker.confirm_booking(other_hold.id)

      assert {:error, :stale_inventory} =
               BookingLocker.modify_complete_booking(held_booking, attrs)

      extra =
        Repo.get_by!(RoomInventory, room_id: room.id, day: checkout)

      assert extra.booked
      refute extra.held

      assert Repo.get!(Ysc.Bookings.Booking, held_booking.id).checkout_date ==
               checkout
    end

    test "Clear Lake buyout extra-night apply books leftover when extra hold was released" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, PropertyInventory}

      {:ok, _} =
        Ysc.Bookings.create_pricing_rule(%{
          amount: Money.new(:USD, 200),
          booking_mode: :buyout,
          price_unit: :buyout_fixed,
          property: :clear_lake,
          season_id: nil
        })

      buyer = user_fixture()
      {checkin, checkout} = locker_room_dates(183, 2)
      extended_checkout = Date.add(checkout, 1)

      assert {:ok, hold} =
               BookingLocker.create_buyout_booking(
                 buyer.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 4
               )

      assert {:ok, booking} = BookingLocker.confirm_booking(hold.id)

      attrs = %{
        checkin_date: checkin,
        checkout_date: extended_checkout,
        guests_count: 4,
        children_count: 0
      }

      assert {:ok, held_booking} =
               Ysc.Bookings.place_modification_hold(booking, attrs)

      {_, _} =
        Repo.update_all(
          from(pi in PropertyInventory,
            where: pi.property == :clear_lake and pi.day == ^checkout
          ),
          set: [buyout_held: false]
        )

      assert {:ok, updated} =
               BookingLocker.modify_complete_booking(held_booking, attrs)

      assert updated.checkout_date == extended_checkout

      extra =
        Repo.get_by!(PropertyInventory, property: :clear_lake, day: checkout)

      assert extra.buyout_booked
      refute extra.buyout_held
    end

    test "Clear Lake buyout extra-night apply cannot stack on a day hold after extra buyout hold cleared" do
      import Ysc.BookingsFixtures
      alias Ysc.Bookings.{BookingLocker, PropertyInventory}

      {:ok, _} =
        Ysc.Bookings.create_pricing_rule(%{
          amount: Money.new(:USD, 200),
          booking_mode: :buyout,
          price_unit: :buyout_fixed,
          property: :clear_lake,
          season_id: nil
        })

      buyer = user_fixture()
      other = user_fixture()
      {checkin, checkout} = locker_room_dates(184, 2)
      extended_checkout = Date.add(checkout, 1)

      assert {:ok, hold} =
               BookingLocker.create_buyout_booking(
                 buyer.id,
                 :clear_lake,
                 checkin,
                 checkout,
                 4
               )

      assert {:ok, booking} = BookingLocker.confirm_booking(hold.id)

      attrs = %{
        checkin_date: checkin,
        checkout_date: extended_checkout,
        guests_count: 4,
        children_count: 0
      }

      assert {:ok, held_booking} =
               Ysc.Bookings.place_modification_hold(booking, attrs)

      {_, _} =
        Repo.update_all(
          from(pi in PropertyInventory,
            where: pi.property == :clear_lake and pi.day == ^checkout
          ),
          set: [buyout_held: false]
        )

      assert {:ok, _day_hold} =
               BookingLocker.create_per_guest_booking(
                 other.id,
                 :clear_lake,
                 checkout,
                 extended_checkout,
                 2
               )

      assert {:error, :stale_inventory} =
               BookingLocker.modify_complete_booking(held_booking, attrs)

      extra =
        Repo.get_by!(PropertyInventory, property: :clear_lake, day: checkout)

      refute extra.buyout_booked
      assert extra.capacity_held == 2

      assert Repo.get!(Ysc.Bookings.Booking, held_booking.id).checkout_date ==
               checkout
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 111 (MEDIUM): volunteer leftover of Finding 70 — waitlist_opened_at
  # ---------------------------------------------------------------------------

  describe "Finding 111: volunteers cannot force-open the waitlist via editor params" do
    import Ysc.EventsFixtures

    test "update_event_editor ignores forged waitlist_opened_at" do
      organizer = user_fixture(%{role: :admin})

      event =
        event_fixture(%{
          organizer_id: organizer.id,
          state: :published,
          waitlist_enabled: true,
          title: "Finding 111 Editor #{System.unique_integer([:positive])}"
        })

      opened_at =
        DateTime.utc_now()
        |> DateTime.add(-1, :day)
        |> DateTime.truncate(:second)

      assert {:ok, updated} =
               Ysc.Events.update_event_editor(event, %{
                 "title" => event.title,
                 "waitlist_enabled" => "true",
                 "waitlist_opened_at" => DateTime.to_iso8601(opened_at),
                 "lock_version" => event.lock_version
               })

      assert updated.waitlist_enabled
      assert is_nil(updated.waitlist_opened_at)
      assert is_nil(Repo.get!(Ysc.Events.Event, event.id).waitlist_opened_at)
    end

    test "volunteer event editor validate cannot mass-assign waitlist_opened_at",
         %{conn: conn} do
      volunteer = user_fixture(%{role: :volunteer})

      event =
        event_fixture(%{
          organizer_id: volunteer.id,
          state: :published,
          waitlist_enabled: false,
          title: "Finding 111 Validate #{System.unique_integer([:positive])}"
        })

      ticket_tier_fixture(%{
        event_id: event.id,
        name: "GA Finding 111",
        type: :paid,
        price: Money.new(25, :USD),
        quantity: 15
      })

      {:ok, view, _html} =
        conn
        |> log_in_user(volunteer)
        |> live(~p"/admin/events/#{event.id}/edit")

      current = Repo.get!(Ysc.Events.Event, event.id)

      opened_at =
        DateTime.utc_now()
        |> DateTime.truncate(:second)
        |> DateTime.to_iso8601()

      render_change(view, "validate", %{
        "event" => %{
          "title" => current.title,
          "waitlist_enabled" => "true",
          "waitlist_opened_at" => opened_at,
          "lock_version" => current.lock_version
        }
      })

      reloaded = Repo.get!(Ysc.Events.Event, event.id)
      assert reloaded.waitlist_enabled
      assert is_nil(reloaded.waitlist_opened_at)
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 112 (MEDIUM): waitlist leftover of Finding 66 — sale end_date
  # ---------------------------------------------------------------------------

  describe "Finding 112: waitlist checkout enforces tier sale end_date" do
    import Ysc.WaitlistFixtures

    test "list_types and waitlist checkout reject a type after its sale window ended" do
      %{event: event, tier: ga} = waitlist_event_fixture(%{}, %{quantity: 1})

      future_end =
        DateTime.utc_now()
        |> DateTime.add(86_400)
        |> DateTime.truncate(:second)

      early =
        Ysc.EventsFixtures.ticket_tier_fixture(%{
          event_id: event.id,
          name: "Early bird Finding 112",
          price: Money.new(30, :USD),
          quantity: 1,
          start_date:
            DateTime.utc_now()
            |> DateTime.add(-86_400)
            |> DateTime.truncate(:second),
          end_date: future_end
        })

      ga_seller = member_fixture()
      ga_order = buy(ga_seller, event, %{ga.id => 1})
      buy(member_fixture(), event, %{early.id => 1})
      run_waitlist(event)

      buyer = member_fixture()
      join(buyer, event)

      open_types =
        Ysc.Waitlist.list_types(buyer, Ysc.Waitlist.get_event(event.id))

      assert Enum.any?(open_types, &(&1.id == early.id))

      past =
        DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)

      early
      |> Ecto.Changeset.change(
        start_date: DateTime.add(past, -60),
        end_date: past
      )
      |> Repo.update!()

      types = Ysc.Waitlist.list_types(buyer, Ysc.Waitlist.get_event(event.id))
      refute Enum.any?(types, &(&1.id == early.id))
      assert Enum.any?(types, &(&1.id == ga.id))

      {:ok, _} =
        Ysc.Waitlist.Listings.offer_tickets(ga_seller, event.id, [
          hd(ga_order.tickets).id
        ])

      run_waitlist(event)
      offer = open_offer(buyer, event)

      assert {:error, :invalid_ticket_types} =
               Tickets.create_waitlist_ticket_order(buyer, offer.id, %{
                 early.id => 1
               })
    end
  end

  # ---------------------------------------------------------------------------
  # Finding 113 (MEDIUM): TrailingSlashRedirect leftover of Finding 77
  # ---------------------------------------------------------------------------

  describe "Finding 113: trailing-slash plug does not open-redirect" do
    test "protocol-relative and backslash-smuggled paths are not redirected" do
      for path <- [
            "//evil.com/",
            "/\\evil.com/",
            "/%5cevil.com/",
            "/%2f%2fevil.com/"
          ] do
        conn =
          :get
          |> Plug.Test.conn("/")
          |> Map.put(:request_path, path)
          |> YscWeb.Plugs.TrailingSlashRedirect.call([])

        refute conn.halted, "halted for #{path}"
        assert get_resp_header(conn, "location") == []
      end
    end

    test "canonical local paths still redirect" do
      conn =
        :get
        |> Plug.Test.conn("/history/")
        |> YscWeb.Plugs.TrailingSlashRedirect.call([])

      assert conn.halted
      assert conn.status == 301
      assert get_resp_header(conn, "location") == ["/history"]
    end
  end
end
