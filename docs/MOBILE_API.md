# YSC Mobile API Documentation

Base URL: `https://ysc.org/api/v1/mobile` (production) or `http://localhost:4000/api/v1/mobile` (development)

## Authentication

All endpoints require Bearer token authentication. Include the header:

```
Authorization: Bearer <KIOSK_API_KEY>
```

The API key is configured via the `KIOSK_API_KEY` environment variable. Contact the YSC admin to obtain the key.

**Error responses (401 Unauthorized):**
- Missing `Authorization` header → `{"error": "Missing authorization token"}`
- Invalid token → `{"error": "Invalid authorization token"}`

---

## Endpoints

### GET /bookings

List bookings for a property, optionally filtered by date range.

**Query parameters:**

| Parameter    | Required | Description                                      |
|-------------|----------|--------------------------------------------------|
| `property`  | Yes      | `tahoe` or `clear_lake`                          |
| `start_date`| No       | ISO 8601 date (e.g. `2025-03-17`)                |
| `end_date`  | No       | ISO 8601 date                                    |

**Example:** `GET /api/v1/mobile/bookings?property=tahoe&start_date=2025-03-01&end_date=2025-03-31`

**Response (200 OK):**

```json
{
  "data": [
    {
      "id": "01HXYZ...",
      "reference_id": "BK-ABC123",
      "property": "tahoe",
      "status": "complete",
      "checkin_date": "2025-03-15",
      "checkout_date": "2025-03-17",
      "guests_count": 4,
      "children_count": 0,
      "checked_in": true,
      "booking_mode": "buyout",
      "member": {
        "id": "01HXYZ...",
        "first_name": "Jane",
        "last_name": "Doe",
        "email": "jane@example.com",
        "avatar_url": "https://fly.storage.tigris.dev/avatars/01HXYZ.../profile.webp"
      },
      "rooms": [
        { "id": "01HXYZ...", "name": "Master Bedroom" }
      ],
      "guests": [
        {
          "id": "01HXYZ...",
          "first_name": "Jane",
          "last_name": "Doe",
          "is_primary": true,
          "is_child": false
        }
      ],
      "check_ins": [
        {
          "id": "01HXYZ...",
          "checked_in_at": "2025-03-15T14:30:00Z",
          "rules_agreed": true,
          "vehicles": [
            {
              "id": "01HXYZ...",
              "type": "sedan",
              "color": "blue",
              "make": "Toyota"
            }
          ]
        }
      ]
    }
  ]
}
```

**Field reference:**

| Field          | Type    | Description |
|----------------|---------|-------------|
| `member`       | object  | The YSC member who made the booking. `null` if no user linked. |
| `member.avatar_url` | string | Full URL to the member's profile picture. When the member has uploaded a custom avatar (or one was synced from Google/Facebook), this points to an optimized WebP image on our CDN. Otherwise falls back to a country-based default image (same as the website). Load this URL directly in an `<img>` or image component. |
| `status`       | string  | `draft`, `hold`, `complete`, `refunded`, or `canceled` |
| `booking_mode` | string  | `room`, `day`, or `buyout` |
| `checked_in`   | boolean | Whether the guest has completed check-in |

---

### GET /bookings/calendar

Calendar view: bookings grouped by date. Each date in the range lists the bookings that overlap that day.

**Query parameters:**

| Parameter    | Required | Description                                      |
|-------------|----------|--------------------------------------------------|
| `property`  | Yes      | `tahoe` or `clear_lake`                          |
| `start_date`| No       | ISO 8601 date. Default: today                    |
| `end_date`  | No       | ISO 8601 date. Default: 30 days from today       |

**Example:** `GET /api/v1/mobile/bookings/calendar?property=tahoe&start_date=2025-03-01&end_date=2025-03-31`

**Response (200 OK):**

```json
{
  "data": {
    "2025-03-15": [
      {
        "id": "01HXYZ...",
        "reference_id": "BK-ABC123",
        "property": "tahoe",
        "status": "complete",
        "checkin_date": "2025-03-15",
        "checkout_date": "2025-03-17",
        "guests_count": 4,
        "children_count": 0,
        "checked_in": true,
        "booking_mode": "buyout",
        "member": {
          "id": "01HXYZ...",
          "first_name": "Jane",
          "last_name": "Doe",
          "email": "jane@example.com",
          "avatar_url": "https://fly.storage.tigris.dev/avatars/01HXYZ.../profile.webp"
        },
        "rooms": [...],
        "guests": [...],
        "check_ins": [...]
      }
    ],
    "2025-03-16": [...]
  },
  "start_date": "2025-03-01",
  "end_date": "2025-03-31"
}
```

The `data` object maps date strings (ISO 8601) to arrays of booking objects. Each booking has the same structure as in the index endpoint, including `member.avatar_url` for the profile picture (stored avatar or country-based default).

---

### GET /bookings/lookup

Look up bookings by guest or member last name.

**Query parameters:**

| Parameter   | Required | Description                                      |
|-------------|----------|--------------------------------------------------|
| `last_name` | Yes      | Guest or member last name (case-insensitive)     |
| `property`  | No       | `tahoe` or `clear_lake`. Default: `tahoe`        |

**Example:** `GET /api/v1/mobile/bookings/lookup?last_name=Doe&property=tahoe`

**Response (200 OK):** Same structure as `GET /bookings` index.

**Error responses:**
- 422 when `last_name` is missing or blank → `{"error": "last_name is required"}`

---

### GET /properties/:property/info

Property information: rules, check-in/check-out instructions, and active notices.

**Path parameter:** `property` — `tahoe` or `clear_lake`

**Example:** `GET /api/v1/mobile/properties/tahoe/info`

**Response (200 OK):**

```json
{
  "property": "tahoe",
  "settings": { ... },
  "static_info": {
    "name": "Lake Tahoe Cabin",
    "check_in_time": "3:00 PM",
    "check_out_time": "11:00 AM",
    "rules_categories": [...],
    "rules": { ... }
  },
  "rooms": [...],
  "active_door_code": "1234"
}
```

---

### GET /properties/:property/waiver

The **canonical waiver document** for a property: the exact text a signer agrees
to, its SHA-256, and the member's host responsibility agreement. The kiosk and
the pre-arrival signing page (see below) sign this same document, so a signature
made on either is found by `POST /waivers/lookup` and shown as "Welcome back".

**Path parameter:** `property` — `tahoe` or `clear_lake` (`400` otherwise)

**Response (200 OK):**

```json
{
  "data": {
    "property": "tahoe",
    "waiver": {
      "version": "2026-12-03.3",
      "sha256": "<hex SHA-256 of text>",
      "text": "<exact text to display, hash and send in the check-in `waiver`>",
      "sections": [{ "id": "electronic-consent", "kind": "electronic|rules|assumption|release|medical|guardian|general", "title": "...", "body": "markdown" }],
      "validity_months": 12
    },
    "host_agreement": { "version": "...", "sha256": "...", "title": "...", "body": "...", "text": "..." }
  }
}
```

The document is built by `Ysc.Bookings.WaiverDocument` from the same rules the
`/info` endpoint serves, and is byte-for-byte what the kiosk's `lib/waiver.ts`
builds from that response (a golden-fixture test pins this). **Recommended:**
have the kiosk fetch this endpoint instead of maintaining its own copy of the
wording, so there is one source. Any change to the rules, the property name or
the wording changes `sha256` and makes everyone re-sign on their next visit.

> The consent/release/guardian wording is a **draft** pending review by a
> California attorney and the club's insurance broker.

---

### POST /check-in

Perform check-in for one or more bookings from the kiosk. This replaces the
paper sign-in book, so the request carries each arriving person's electronic
signature and the exact waiver text they were shown.

**Request body (JSON):**

| Field                | Type    | Required | Description |
|----------------------|---------|----------|-------------|
| `property`           | string  | Yes      | `tahoe` or `clear_lake` |
| `booking_ids`        | array   | Yes      | List of booking IDs or reference IDs (e.g. `["BK-ABC123"]`) |
| `rules_agreed`       | boolean | Yes      | Must be `true` |
| `client_check_in_id` | string  | Yes      | 8–64 chars. Idempotency key: replaying it returns the original check-in (`200`) instead of creating a duplicate |
| `kiosk_device_id`    | string  | No       | Identifies the tablet |
| `waiver`             | object  | Yes      | `{ "version", "sha256", "text" }`: the exact text shown to signers. `sha256` is the lowercase hex SHA-256 of the UTF-8 `text`; the server recomputes it and rejects a mismatch |
| `host_agreement`     | object  | Yes      | `{ "version", "sha256", "text" }`: the member's per-visit host responsibility agreement, stored by hash. The member's signature or returning entry must carry `host_agreement_acknowledged: true` |
| `signatures`         | array   | Yes\*   | Up to 50 signatures (below). \*May be empty only when everyone is `returning` |
| `returning`          | array   | No       | Adults whose earlier signature is still valid (below). The booking `member` must appear in `signatures` or `returning` |
| `vehicles`           | array   | No       | List of vehicle objects |

**Signature object:**

| Field                            | Type    | Required | Description |
|----------------------------------|---------|----------|-------------|
| `client_signature_id`            | string  | Yes      | 8–64 chars, unique per signature (idempotency) |
| `role`                           | string  | Yes      | `member`, `adult_guest`, or `parent_guardian` |
| `full_name`                      | string  | Yes      | Typed by the signer |
| `email`, `phone`                 | string  | No       | Contact info |
| `receipt_email`                  | string  | No       | If present, the signer is emailed a copy of what they signed |
| `signature_strokes`              | array   | Yes      | SVG path data, one string per stroke |
| `signature_width`, `signature_height` | integer | Yes | Size of the signature box the strokes were drawn in |
| `minors`                         | array   | `parent_guardian` only | `[{ "first_name", "last_name" }]` for each child covered; must be empty for other roles |
| `consent_electronic`             | boolean | Yes      | Must be `true` |
| `liability_release_acknowledged` | boolean | Yes      | Must be `true` |
| `host_agreement_acknowledged`    | boolean | Member only | Must be `true` for the member on a check-in |
| `signed_at`                      | string  | Yes      | ISO 8601 UTC from the device clock (the kiosk may be offline) |

**Returning object** (arrival against a signature that is still valid; the server
re-verifies and answers `422` if it is not):

| Field                         | Type   | Required | Description |
|-------------------------------|--------|----------|-------------|
| `client_arrival_id`           | string | Yes      | 3–80 chars, unique (idempotency) |
| `role`                        | string | Yes      | `member` or `adult_guest` (never `parent_guardian`) |
| `full_name`                   | string | Yes      | As typed |
| `email`, `phone`              | string | Guests   | Matched together with the name |
| `arrived_at`                  | string | Yes      | ISO 8601 UTC, device clock |
| `host_agreement_acknowledged` | boolean | Member | Must be `true` for the member on a check-in |

A signature covers a returning adult when it is on the **same waiver hash** the
kiosk is showing now and is **under 365 days old**. The member is matched through
the booking's owner; guests by case/space-insensitive name **and** email or
phone.

Signature rows and waiver versions are append-only (enforced by a database
trigger). The server records its own receipt time and a `record_hash` per
signature.

**Vehicle object:** `{ "type": "sedan", "color": "blue", "make": "Toyota" }`

**Example request:**

```json
{
  "property": "tahoe",
  "booking_ids": ["BK-ABC123"],
  "rules_agreed": true,
  "client_check_in_id": "ci-lq3x9a0f1b2c3d4e5f60718",
  "kiosk_device_id": "kiosk-lq3x8z",
  "waiver": { "version": "2026-12-03.3", "sha256": "<hex SHA-256 of text>", "text": "…full text…" },
  "host_agreement": { "version": "2026-12-03.2", "sha256": "<hex SHA-256 of text>", "text": "…host agreement text…" },
  "signatures": [
    {
      "client_signature_id": "sig-lq3x9a0f1b2c3d4e5f60718",
      "role": "member",
      "full_name": "Jane Doe",
      "signature_strokes": ["M10 20 L12 24 L15 30"],
      "signature_width": 600,
      "signature_height": 180,
      "minors": [],
      "consent_electronic": true,
      "liability_release_acknowledged": true,
      "host_agreement_acknowledged": true,
      "signed_at": "2026-12-03T20:15:30.123Z"
    }
  ],
  "vehicles": [
    { "type": "sedan", "color": "blue", "make": "Toyota" }
  ]
}
```

**Response (201 Created):** Check-in record with linked bookings, vehicles, an
`arrivals` list (`kind`: `signed` or `returning`, per adult) and a receipt per
signature (`id`, `client_signature_id`, `role`, `full_name`,
`signed_at`, `waiver_version`, `waiver_sha256`). Signature images, contact
details and the waiver text are not echoed back.

**Who signed in, individually.** Every arrival is stored against the person it
is, so the club can tell exactly who signed in rather than just how many:

- `booking_guest_id` – the guest on the booking's guest list the arrival was
  matched to. The server resolves this when it records the arrival (the member
  by role, everyone else by name); it is `NULL` for someone nobody listed.
  Arrivals already stored for the stay keep the guest they claimed, so a late
  arrival never takes over someone who has already signed in.
- `user_id` – the member's account, set only on the booking member's own
  arrival (`NULL` for guests).

The kiosk sends nothing extra. Arrival rows are append-only, so links are not
backfilled for arrivals recorded before this existed; the bookings API still
reports those guests as signed by matching on name.

---

### POST /waivers/lookup

Does this person already have a waiver that is still valid?

| Field           | Type   | Required | Description |
|-----------------|--------|----------|-------------|
| `property`      | string | Yes      | `tahoe` or `clear_lake` |
| `waiver_sha256` | string | Yes      | Hash of the waiver version the kiosk is about to show |
| `role`          | string | Yes      | `member` (with `booking_id`) or `adult_guest` (with `full_name` and `email` or `phone`) |

**Response (200):** `{ "data": { "valid": true, "signed_at", "waiver_version", "expires_at" } }`
or `{ "data": { "valid": false, "reason": "none" | "outdated" | "expired" } }`.
When `valid` is false (or the call fails) the kiosk falls back to a full signature.

---

### POST /check-in/signatures

Late arrivals: add signatures to a booking that is **already checked in**. Each
person signs for themselves.

| Field        | Type   | Required | Description |
|--------------|--------|----------|-------------|
| `property`   | string | Yes      | `tahoe` or `clear_lake` |
| `booking_id` | string | Yes      | Booking ID or reference ID |
| `waiver`     | object | Yes      | As above |
| `signatures` | array  | Yes\*    | As above (any role). Signatures whose `client_signature_id` already exists on this booking's check-in are skipped, so replays are safe (also after checkout: a replay of records that are all stored returns them, `201`, without writing or emailing again). An id that belongs to a different check-in is rejected (`422`) |
| `returning`  | array  | No       | As above. \*Either `signatures` or `returning` must be non-empty |

**Response (201 Created):** The check-in with all of its signature receipts.
Returns `422` if the booking has not been checked in or its stay is not active, or if a member signature carries `host_agreement_acknowledged` (the host agreement is only accepted at check-in). All bookings in one check-in must belong to the same member.

---

## Pre-arrival waiver signing (web, not part of the kiosk API)

Adults can sign before the trip, on their own phone. Nothing here is called by
the kiosk; it only changes what `POST /waivers/lookup` finds.

**Flow**

1. On the booking receipt (`/bookings/:id/receipt`) the booking member sees a
   *Waivers before you arrive* panel (confirmed bookings that have not ended).
   They enter each adult guest's **own** email and/or mobile number, or get their own link.
   The member never sees a link.
2. `YscWeb.Workers.WaiverInvitationWorker` (Oban, `:mailers`) mints a random
   256-bit token at send time and emails (`YscWeb.Emails.WaiverInvitation`)
   and/or texts (`YscWeb.Sms.WaiverInvitation`) it to the invitee. Only the
   token's SHA-256 is stored; job args hold just the invitation id, and these
   messages deliberately bypass the generic notifiers that persist rendered
   messages.
3. The link, `/waivers/sign/:token` (`YscWeb.WaiverSignLive`), shows the same
   document as `GET /properties/:property/waiver` with the kiosk's clickwrap
   rules: scroll to the end, an explicit e-sign consent (with a paper-book
   option), a **separate** release acknowledgment, typed full name, drawn
   signature (vector strokes in the kiosk's SVG-path format), and a guardian
   section that names each child (taken from the booking). Submitting rejects
   the signature if the waiver changed since it was displayed.
4. Signing inserts `check_in_signatures` rows (`source: "pre_arrival"`, scoped
   to the booking via `booking_id` instead of a check-in, with `invitation_id`,
   `signed_ip`, `signed_user_agent`; server-stamped `signed_at`) on the same
   `waiver_versions` row (by SHA-256) as the kiosk, plus a `parent_guardian`
   row naming the children when the signer attests to being their guardian.
   `Bookings.find_waiver_coverage/3` finds them: guests by name + the
   email/phone the link was sent to (the invitation's contact is copied onto the
   signature), the member through the booking owner. On arrival the kiosk shows
   "Welcome back" and the person only taps to check in.

**Guarantees**

- *Only the signer signs.* An adult signs only for themself. A guest invitation
  is refused if its email/phone is the member's, or already used by someone else
  on that booking. A guardian can only name children up to the booking's
  `children_count`.
- *Links expire and are single use.* Expiry is 14 days or 11:00 PT on checkout
  day, whichever is first. Consumption is one atomic `UPDATE ... WHERE
  consumed_at IS NULL AND token_hash = ? AND expires_at > now()` in the same
  transaction as the signature rows. Re-sending (limited to once per 5 minutes)
  mints a new token and invalidates the old link; the member can also cancel.
- Signatures stay append-only (existing DB trigger).

**Known limits** (also see the kiosk `docs/COMPLIANCE.md`)

- A member can still enter a different address they control for a guest. The
  record shows where the link went, plus IP and user agent, but it is not
  identity verification, the same trust level as the paper book.
- Guardian signatures made online are per booking; the kiosk still asks a
  parent/guardian to sign for children on arrival unless the kiosk is changed to
  honour them (not done).
- The token is in the URL path, so it appears in the app's request logs. It is
  single use and expires, but treat logs as sensitive.
- Texting a third party's number needs counsel review (consent/opt-out wording);
  the message includes "Reply STOP".
- Contact details are collected on the receipt page, **not** in the checkout /
  booking-change guest forms.

---

## Profile pictures (`avatar_url`)

The `member.avatar_url` field in booking responses is a full URL you can load directly.

**Avatar sources (in priority order):**

1. **Uploaded avatar:** If the member has uploaded a profile picture (or one was synced from their Google/Facebook login), the URL points to an optimized WebP image on our CDN. Multiple sizes are generated (50×50 thumbnail, 200×200 profile, 500×500 large); the API returns the profile-size variant.
2. **Country default:** If the member has no custom avatar, a country-based default image hosted on ysc.org is used (determined by the member's most connected Nordic country).

Use it in your UI like any image URL:

```html
<img src="{member.avatar_url}" alt="Profile" />
```

No authentication is needed to fetch the image; both the CDN-hosted avatars and the default images are publicly accessible.
