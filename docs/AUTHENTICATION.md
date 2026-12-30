# Authentication: Sign-In, Step-Up Re-Auth and Passkeys

Members can sign in with an emailed code, a password, a passkey (WebAuthn) or OAuth (Google / Facebook). Many accounts have no password (code-only, passkey-only, OAuth-only, or family sub-accounts), so sensitive changes cannot depend on "current password".

## Signing in with an emailed code

`/users/log-in` asks for an email first and sends a 6-digit code by default. **Use password instead** is on both the email step and the code step.

**How it works**

1. The step lives in the URL (`?step=code|password`), so Back, a refresh or a socket reconnect lands on the same one. `?attempt=` is an encrypted token (30-minute max age) with the typed email and a random attempt id. It is not a credential.
2. `Ysc.Accounts.LoginCodes` stores the code in `verification_codes` under that attempt id. Codes last 10 minutes, work once, and only while the account still has the address they were sent to.
3. A right code is traded for a one-time `email_code_login` token, which the page posts to `/users/log-in/code` so the controller can write the session.
4. On their first emailed-code sign-in, a member without a passkey is asked to add one at `/users/add-passkey`, then a member without a password is asked to add one at `/users/set-password`. Both can be skipped, and then they continue to where they were headed. After that, only the regular passkey banner on the home page asks.
   - The passkey comes first because an account with a password must confirm with it before adding a passkey. Members who already have a password do confirm.
   - A member who dismissed the banner in the last 30 days is not asked for a passkey, and a device without passkey support skips the page.
   - A member who still has the post-migration onboarding to do goes straight there. They are asked on their next emailed-code sign-in instead.

The email and code forms are marked `data-keep-early-input` (`assets/js/early_form_input.js`), which holds a submit made before the page is connected and keeps autofilled values. A held submit sends what the member typed, even if the page comes back with an older value.

**Security rules to preserve**

- Every response must be the same for unknown emails. They get a stored code that is never sent and never matches.
- A code is cancelled after 5 wrong guesses, and `Ysc.LoginCodeRateLimit` allows 10 code emails per account per hour (counted per node). Past that, nothing is sent and the stored code cannot match.
- Codes are only sent from form events, never while loading a page.
- An emailed code is **not** step-up re-authentication. It sets `email_code_verified_at` in the session, not `reauth_verified_at`. For five minutes it allows two things only: adding a first password to an account without one, and adding a first passkey to an account with neither. Both are checked again under a lock on the user row when saving, so a second tab cannot add another. Whoever controls the inbox could already do the former through a password reset.
- Using a code proves the member owns the address, so it verifies an unverified email. Doing so drops a password that was never confirmed, since someone else may have set it at registration. Accounts that were already verified keep their password.

**Auth events**: sign-ins are logged with `auth_method` `email_code` and shown as "Email code" in login history and new sign-in emails. Failures are logged under the same method: `invalid_credentials` for each wrong code, `too_many_attempts` for the one that cancels it, `code_expired`, and `account_state_restriction` for an account that is not active. Failures for a known email are linked to the member, so they show in their login history.

**Where**: `lib/ysc_web/live/user_login_live.ex`, `lib/ysc_web/live/passkey_registration_live.ex`, `lib/ysc_web/live/set_password_live.ex`, `lib/ysc/accounts/login_codes.ex`, `lib/ysc_web/controllers/user_session_controller.ex`. Tests: `test/ysc/accounts/login_codes_test.exs`, `test/ysc_web/live/user_login_code_test.exs`.

## Step-up re-authentication

Sensitive settings changes — **email, phone, password** — require a recent re-authentication, not a password field.

**How it works**

1. The user submits the form (e.g. `request_email_change`, `request_password_change`). If the session already has a valid re-auth, the change proceeds immediately; otherwise a re-auth modal opens.
2. The modal offers whatever the account supports: password (only if the user has one), passkey (WebAuthn), or OAuth.
3. Password and passkey re-auth satisfy only the pending action: they do not write a session timestamp, so a later sensitive action (on this or another settings page) can prompt again even within five minutes. **OAuth re-auth** writes the session `reauth_verified_at` (in `AuthController`), and `YscWeb.UserAuth` (`:mount_reauth_session` on_mount hook) turns that into `session_reauth_verified` / `session_reauth_expires_at` assigns. **That window is 300 seconds** (`@reauth_ttl_seconds`), and handlers re-check the absolute expiry at action time rather than trusting a flag frozen at mount.
4. The pending change then continues (e.g. a verification code is sent to the new email address; the change only completes once that code is verified).

**OAuth leaves the LiveView**, so the pending intent travels in the `return_to` URL as an encrypted token (`YscWeb.ReauthResume`, 10-minute max age). The token is bound to the `user_id` that started the flow; it is rejected if a different user opens it.

**Security rules to preserve**

- An admin impersonating a member never inherits the admin's own re-auth as step-up for the member (`reauth_still_valid?` returns false while `impersonating?`).
- Login and step-up re-auth go through the same passkey verification path in `Ysc.Accounts` (including the signature-counter / cloned-authenticator check), so a credential rejected at login cannot pass re-auth.
- Never reintroduce a "current password" requirement for these flows.

**Where**: `lib/ysc_web/user_auth.ex`, `lib/ysc_web/reauth_resume.ex`, `lib/ysc_web/live/user_security_live.ex`, `lib/ysc_web/live/user_settings_live.ex`, the re-auth modal in `core_components.ex`, `assets/js/passkey_auth.js`. Tests: `test/ysc_web/reauth_resume_test.exs` plus the LiveView tests for the settings pages.

### Manual test matrix

Use four users: password-only, passkey (± password), code-only, and OAuth-only. Run each of email change, phone change and password change:

| User         | Expect in the re-auth modal                  | Then                                                   |
| ------------ | -------------------------------------------- | ------------------------------------------------------ |
| Password     | Password field and passkey option            | Wrong password shows an error; correct one proceeds    |
| Passkey-only | No password field; passkey button            | Browser passkey prompt, then the flow proceeds         |
| Code-only    | A note to add a passkey first, plus OAuth    | Adding a passkey works within five minutes of signing in with a code |
| OAuth-only   | OAuth option                                 | Round trip to the provider, resume with the pending change intact |

Also check: cancelling closes the modal and drops the pending change; after an OAuth re-auth, a second change within 5 minutes skips the modal and after 5 minutes it asks again; after a password or passkey re-auth, expect to be asked again.

## Passkey debugging

The `PasskeyAuth` hook (`assets/js/passkey_auth.js`) reports unexpected failures to Sentry and always pushes an error event back to the LiveView (`passkey_auth_error`, `passkey_registration_error`) so the UI never hangs.

**Sentry tags**: `component: passkey_auth`, `operation: authentication | registration`, `error_name`, `browser`. Breadcrumbs record the challenge start, legacy-vs-modern WebAuthn API choice and the base64 fallback. Filter Sentry by `component:passkey_auth` and read the breadcrumbs for the execution path.

**Console**: every message is prefixed `[PasskeyAuth]`. Expected errors (`NotAllowedError`, `AbortError`, `NotSupportedError`) are logged to the console only and are **not** sent to Sentry, so check the user's console rather than looking for a Sentry event. On Firefox mobile use `about:debugging` → This Firefox → Inspect.

| `error_name`         | Usual meaning                                           |
| -------------------- | ------------------------------------------------------- |
| `NotAllowedError`    | User cancelled the prompt, or it timed out              |
| `NotSupportedError`  | Browser/device doesn't support the feature              |
| `SecurityError`      | Origin / relying-party id mismatch, or not HTTPS        |
| `InvalidStateError`  | Credential already registered on this authenticator     |
| `UnknownError`       | Check the Sentry event's extra data                     |

`Empty challenge from parseRequestOptionsFromJSON` means the hook fell back to manual base64 conversion (expected on older browsers); `Challenge is required but was not provided` means the server sent incomplete options.
