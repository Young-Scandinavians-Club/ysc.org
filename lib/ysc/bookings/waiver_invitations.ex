defmodule Ysc.Bookings.WaiverInvitations do
  @moduledoc """
  Pre-arrival waiver signing.

  A member invites each adult in their party (and themself) to sign the
  property waiver on their own phone before the trip. Each invitation is
  delivered by `YscWeb.Workers.WaiverInvitationWorker` to the invitee's own
  email and/or mobile number as a unique link. Opening it shows the exact
  current waiver (`Ysc.Bookings.WaiverDocument`, the same text the kiosk shows)
  and lets that person sign for themselves.

  Guarantees:

    * **Only the signer signs.** The token is minted by the worker at send time
      and is only ever delivered to the invitee. The member sees invitation
      status, never a link, and cannot invite an adult at the member's own
      email/phone. A member cannot sign for another adult or someone else's
      child: an adult signs only for themself, plus the children they attest
      to be the parent/legal guardian of.
    * **Links expire and are single use.** `consume` is one atomic `UPDATE`;
      re-sending mints a new token and kills the old one.
    * **Same records as the kiosk.** Signing writes `CheckInSignature` rows
      (scoped to the booking, `source: "pre_arrival"`) on the same
      `WaiverVersion` (by SHA-256), so `Bookings.find_waiver_coverage/3` — and
      therefore the kiosk's `POST /api/v1/mobile/waivers/lookup` — treats the
      person as a returning visitor on arrival.
  """
  import Ecto.Query

  alias Ecto.Multi

  alias Ysc.Accounts.User

  alias Ysc.Bookings.{
    Booking,
    BookingGuest,
    CheckInSignature,
    WaiverComms,
    WaiverDocument,
    WaiverInvitation,
    WaiverVersion
  }

  alias Ysc.Repo
  alias Ysc.TimeZone
  alias YscWeb.Workers.{CheckInReceiptWorker, WaiverInvitationWorker}

  # Sign page + invite/delivery only need identity. Omit user secrets
  # (`hashed_password`, `board_bio`) and booking JSON (`pricing_items`).
  @sign_booking_fields [
    :id,
    :user_id,
    :property,
    :checkin_date,
    :checkout_date,
    :children_count,
    :status
  ]
  @sign_user_fields [:id, :first_name]
  @sign_guest_fields [
    :id,
    :booking_id,
    :first_name,
    :last_name,
    :is_child,
    :order_index
  ]
  @invite_user_fields [:id, :first_name, :last_name, :email, :phone_number]
  @delivery_booking_fields [
    :id,
    :user_id,
    :property,
    :checkin_date,
    :checkout_date,
    :reference_id,
    :status
  ]
  @delivery_user_fields [:id, :first_name]
  @delivery_status_fields [:id, :email, :phone, :consumed_at, :revoked_at]

  # Cabin eligibility is judged on the cabin's calendar, whatever the
  # app-wide `:default_timezone` fallback is set to.
  @cabin_timezone "America/Los_Angeles"
  @link_validity_days 14
  @resend_cooldown_seconds 300
  @max_strokes 200
  @max_stroke_bytes 100_000

  def link_validity_days, do: @link_validity_days
  def resend_cooldown_seconds, do: @resend_cooldown_seconds

  # ── Change notifications ────────────────────────────────────────────────────

  @doc """
  Subscribes the caller to changes of a booking's invitations (invited, link
  delivered, signed, cancelled). Messages: `{:waiver_invitations_changed, booking_id}`.
  """
  def subscribe(booking_id),
    do: Phoenix.PubSub.subscribe(Ysc.PubSub, topic(booking_id))

  defp topic(booking_id), do: "waiver_invitations:#{booking_id}"

  defp broadcast_change(booking_id) do
    Phoenix.PubSub.broadcast(
      Ysc.PubSub,
      topic(booking_id),
      {:waiver_invitations_changed, booking_id}
    )
  end

  # ── Queries ─────────────────────────────────────────────────────────────────

  def get(id), do: Repo.get(WaiverInvitation, id)

  def list_for_booking(booking_id) do
    from(i in WaiverInvitation,
      where: i.booking_id == ^booking_id,
      order_by: [asc: i.inserted_at, asc: i.id]
    )
    |> Repo.all()
  end

  @doc """
  `:signed`, `:revoked`, `:expired` (link lapsed unsigned), `:sent` or
  `:pending` (not delivered yet).
  """
  def status(%WaiverInvitation{} = invitation, now \\ DateTime.utc_now()) do
    cond do
      invitation.consumed_at -> :signed
      invitation.revoked_at -> :revoked
      is_nil(invitation.last_sent_at) -> :pending
      expired?(invitation, now) -> :expired
      true -> :sent
    end
  end

  defp expired?(%WaiverInvitation{expires_at: nil}, _now), do: false

  defp expired?(%WaiverInvitation{expires_at: expires_at}, now),
    do: DateTime.compare(expires_at, now) != :gt

  # ── Inviting ────────────────────────────────────────────────────────────────

  @doc """
  Invites one adult guest. `attrs` takes `"full_name"`, `"email"`, `"phone"`
  (string or atom keys). The booking must be confirmed and not yet over.
  """
  def invite(%Booking{} = booking, attrs) do
    booking = Repo.preload(booking, user: invite_user_query())

    attrs =
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put("role", "adult_guest")

    with :ok <- check_comms_enabled(),
         :ok <- check_eligible(booking) do
      changeset =
        %WaiverInvitation{}
        |> WaiverInvitation.create_changeset(attrs, booking.id)
        |> reject_member_contact(booking)
        |> reject_shared_contact(booking.id)

      insert_and_send(changeset)
    end
  end

  @doc "Invites the booking member themself, by the email on their account."
  def invite_member(%Booking{} = booking) do
    booking = Repo.preload(booking, user: invite_user_query())

    with :ok <- check_comms_enabled(),
         :ok <- check_eligible(booking) do
      user = booking.user

      attrs = %{
        "role" => "member",
        "full_name" => String.trim("#{user.first_name} #{user.last_name}"),
        "email" => user.email
      }

      %WaiverInvitation{}
      |> WaiverInvitation.create_changeset(attrs, booking.id)
      |> Ecto.Changeset.put_change(:user_id, user.id)
      |> insert_and_send()
    end
  end

  defp insert_and_send(changeset) do
    case Repo.insert(changeset) do
      {:ok, invitation} ->
        enqueue_delivery(invitation)
        broadcast_change(invitation.booking_id)
        {:ok, invitation}

      {:error, _changeset} = error ->
        error
    end
  end

  # Waiver comms are held back (see `Ysc.Bookings.WaiverComms`): refuse up front
  # rather than create an invitation whose link would never be delivered.
  defp check_comms_enabled do
    if WaiverComms.enabled?(), do: :ok, else: {:error, :comms_disabled}
  end

  defp check_eligible(%Booking{status: :complete} = booking) do
    if Date.compare(booking.checkout_date, TimeZone.today(@cabin_timezone)) ==
         :gt,
       do: :ok,
       else: {:error, :booking_ended}
  end

  defp check_eligible(%Booking{}), do: {:error, :booking_not_confirmed}

  # A member who types their own contact for a guest could receive the link and
  # sign for them. Each adult must be reachable at their own address.
  defp reject_member_contact(changeset, %Booking{user: user}) do
    email = Ecto.Changeset.get_field(changeset, :email)

    phone =
      WaiverInvitation.normalize_phone(
        Ecto.Changeset.get_field(changeset, :phone)
      )

    changeset
    |> then(fn cs ->
      if email && user && email == WaiverInvitation.normalize_email(user.email),
        do: own_contact_error(cs, :email),
        else: cs
    end)
    |> then(fn cs ->
      member_phone = user && WaiverInvitation.normalize_phone(user.phone_number)

      if phone && member_phone && phone == member_phone,
        do: own_contact_error(cs, :phone),
        else: cs
    end)
  end

  defp own_contact_error(changeset, field) do
    Ecto.Changeset.add_error(
      changeset,
      field,
      "is yours. Each guest signs for themselves, so use their own email or mobile number"
    )
  end

  # Two people on one booking cannot share a contact point: whoever opens the
  # link could sign as either.
  defp reject_shared_contact(%Ecto.Changeset{valid?: false} = changeset, _),
    do: changeset

  defp reject_shared_contact(changeset, booking_id) do
    email = Ecto.Changeset.get_field(changeset, :email)

    phone =
      WaiverInvitation.normalize_phone(
        Ecto.Changeset.get_field(changeset, :phone)
      )

    existing =
      from(i in WaiverInvitation,
        where: i.booking_id == ^booking_id and is_nil(i.revoked_at),
        select: {i.email, i.phone}
      )
      |> Repo.all()

    taken_email? = email && Enum.any?(existing, fn {e, _} -> e == email end)

    taken_phone? =
      phone &&
        Enum.any?(existing, fn {_, p} ->
          WaiverInvitation.normalize_phone(p) == phone
        end)

    changeset
    |> then(fn cs ->
      if taken_email?,
        do:
          Ecto.Changeset.add_error(
            cs,
            :email,
            "is already used for someone else on this booking"
          ),
        else: cs
    end)
    |> then(fn cs ->
      if taken_phone?,
        do:
          Ecto.Changeset.add_error(
            cs,
            :phone,
            "is already used for someone else on this booking"
          ),
        else: cs
    end)
  end

  @doc "Queues delivery (mints a fresh token at send time)."
  def enqueue_delivery(%WaiverInvitation{} = invitation) do
    WaiverInvitationWorker.enqueue(invitation)
  end

  @doc """
  Re-sends the link (new token; the previous one stops working). Refused for
  signed/revoked invitations and within #{@resend_cooldown_seconds}s of the last
  send.
  """
  def resend(%WaiverInvitation{} = invitation, now \\ DateTime.utc_now()) do
    invitation = Repo.get!(WaiverInvitation, invitation.id)

    cond do
      not WaiverComms.enabled?() ->
        {:error, :comms_disabled}

      not WaiverInvitation.active?(invitation) ->
        {:error, :inactive}

      invitation.last_sent_at &&
          DateTime.diff(now, invitation.last_sent_at) < @resend_cooldown_seconds ->
        {:error, :too_soon}

      true ->
        enqueue_delivery(invitation)
    end
  end

  @doc "Cancels an unsigned invitation; its link stops working."
  def revoke(%WaiverInvitation{} = invitation) do
    {count, _} =
      from(i in WaiverInvitation,
        where:
          i.id == ^invitation.id and is_nil(i.consumed_at) and
            is_nil(i.revoked_at)
      )
      |> Repo.update_all(set: [revoked_at: DateTime.utc_now()])

    if count == 1 do
      broadcast_change(invitation.booking_id)
      :ok
    else
      {:error, :inactive}
    end
  end

  # ── Tokens ──────────────────────────────────────────────────────────────────

  @doc """
  Mints a new link token for an active invitation, makes it the live link at
  once and stores only its hash. Returns `{:ok, token, invitation}`; the token
  must go to the invitee and nowhere else (not to logs, job args or the member).

  Delivery uses `stage_token/2` instead, so a failed send does not invalidate
  the link the guest already has.
  """
  def issue_token(%WaiverInvitation{} = invitation, now \\ DateTime.utc_now()) do
    mint_token(invitation, now, :live)
  end

  @doc """
  Mints a replacement token **without** replacing the live one. The previous
  link (if any) keeps working until `mark_sent/3` is called for the returned
  invitation, i.e. until a channel has actually delivered the new link.
  Returns `{:ok, token, invitation}` where `invitation.expires_at` is the new
  link's expiry (for the message text) and `invitation.pending_token_hash`
  identifies the staged token.
  """
  def stage_token(%WaiverInvitation{} = invitation, now \\ DateTime.utc_now()) do
    mint_token(invitation, now, :pending)
  end

  defp mint_token(%WaiverInvitation{} = invitation, now, mode) do
    invitation =
      Repo.preload(invitation, booking: delivery_booking_without_user_query())

    expires_at = link_expiry(invitation.booking, now)

    cond do
      DateTime.compare(expires_at, now) != :gt ->
        {:error, :booking_ended}

      invitation.booking.status != :complete ->
        {:error, :booking_not_confirmed}

      true ->
        token = WaiverInvitation.generate_token()
        hash = WaiverInvitation.hash_token(token)

        sets =
          case mode do
            :live ->
              [
                token_hash: hash,
                token_issued_at: now,
                expires_at: expires_at,
                pending_token_hash: nil,
                pending_token_issued_at: nil,
                pending_expires_at: nil
              ]

            :pending ->
              [
                pending_token_hash: hash,
                pending_token_issued_at: now,
                pending_expires_at: expires_at
              ]
          end

        {count, rows} =
          from(i in WaiverInvitation,
            where:
              i.id == ^invitation.id and is_nil(i.consumed_at) and
                is_nil(i.revoked_at),
            select: i
          )
          |> Repo.update_all(set: sets)

        case {count, rows} do
          {1, [updated]} ->
            {:ok, token, display_expiry(updated, mode)}

          _ ->
            {:error, :inactive}
        end
    end
  end

  defp display_expiry(updated, :live), do: updated

  defp display_expiry(updated, :pending),
    do: %{updated | expires_at: updated.pending_expires_at}

  # The link lives #{@link_validity_days} days or until checkout, whichever is first.
  defp link_expiry(%Booking{checkout_date: checkout_date}, now) do
    cap = DateTime.add(now, @link_validity_days * 86_400, :second)
    checkout = TimeZone.at_utc(checkout_date, ~T[11:00:00])
    Enum.min([cap, checkout], DateTime)
  end

  @doc """
  Records that the link went out on `channels` (`:email`, `:sms`). When the
  invitation came from `stage_token/2`, this is also the moment the staged
  token replaces the live one (the previous link stops working), provided the
  invitation is still unsigned and unrevoked.
  """
  def mark_sent(
        %WaiverInvitation{} = invitation,
        channels,
        now \\ DateTime.utc_now()
      ) do
    sets =
      [last_sent_at: now] ++
        if(:email in channels, do: [email_sent_at: now], else: []) ++
        if(:sms in channels, do: [sms_sent_at: now], else: [])

    from(i in WaiverInvitation, where: i.id == ^invitation.id)
    |> Repo.update_all(set: sets, inc: [send_count: 1])

    promote_staged_token(invitation)
    broadcast_change(invitation.booking_id)

    :ok
  end

  defp promote_staged_token(%WaiverInvitation{pending_token_hash: hash} = inv)
       when is_binary(hash) do
    from(i in WaiverInvitation,
      where:
        i.id == ^inv.id and i.pending_token_hash == ^hash and
          is_nil(i.consumed_at) and is_nil(i.revoked_at),
      update: [
        set: [
          token_hash: i.pending_token_hash,
          token_issued_at: i.pending_token_issued_at,
          expires_at: i.pending_expires_at,
          pending_token_hash: nil,
          pending_token_issued_at: nil,
          pending_expires_at: nil
        ]
      ]
    )
    |> Repo.update_all([])
  end

  defp promote_staged_token(_invitation), do: :ok

  @doc """
  Resolves a link token. `{:ok, invitation}` (with slim `booking.user` and
  `booking.booking_guests`) or
  `{:error, :invalid | :revoked | :consumed | :expired | :booking_cancelled}`.
  """
  def fetch_by_token(token, now \\ DateTime.utc_now())

  def fetch_by_token(token, now)
      when is_binary(token) and byte_size(token) in 20..100 do
    case Repo.one(fetch_by_token_query(token)) do
      nil ->
        {:error, :invalid}

      %{revoked_at: %DateTime{}} ->
        {:error, :revoked}

      %{consumed_at: %DateTime{}} ->
        {:error, :consumed}

      invitation ->
        cond do
          expired?(invitation, now) -> {:error, :expired}
          invitation.booking.status != :complete -> {:error, :booking_cancelled}
          true -> {:ok, invitation}
        end
    end
  end

  def fetch_by_token(_token, _now), do: {:error, :invalid}

  @doc """
  Loads the booking + inviter name the delivery worker needs to render
  email/SMS. Omits user secrets and booking pricing JSON.
  """
  def preload_for_delivery(%WaiverInvitation{} = invitation) do
    Repo.preload(invitation, [booking: delivery_booking_query()], force: true)
  end

  @doc """
  Re-reads only the columns `deliver_if_current/4` needs before a send
  (contact + active?). Skips the rest of the invitation row.
  """
  def get_delivery_status(id) do
    Repo.one(
      from(i in WaiverInvitation,
        where: i.id == ^id,
        select: struct(i, ^@delivery_status_fields)
      )
    )
  end

  defp fetch_by_token_query(token) do
    from(i in WaiverInvitation,
      where: i.token_hash == ^WaiverInvitation.hash_token(token),
      preload: [booking: ^sign_booking_query()]
    )
  end

  defp sign_booking_query do
    from(b in Booking,
      select: struct(b, ^@sign_booking_fields),
      preload: [
        user: ^sign_user_query(),
        booking_guests: ^sign_guests_query()
      ]
    )
  end

  defp sign_user_query do
    from(u in User, select: struct(u, ^@sign_user_fields))
  end

  defp sign_guests_query do
    from(g in BookingGuest,
      order_by: [asc: g.order_index],
      select: struct(g, ^@sign_guest_fields)
    )
  end

  defp invite_user_query do
    from(u in User, select: struct(u, ^@invite_user_fields))
  end

  defp delivery_booking_query do
    from(b in Booking,
      select: struct(b, ^@delivery_booking_fields),
      preload: [user: ^delivery_user_query()]
    )
  end

  defp delivery_booking_without_user_query do
    from(b in Booking, select: struct(b, ^@delivery_booking_fields))
  end

  defp delivery_user_query do
    from(u in User, select: struct(u, ^@delivery_user_fields))
  end

  @doc false
  def ci_query_explain_query do
    fetch_by_token_query(String.duplicate("a", 43))
  end

  @doc false
  def ci_query_explain_delivery_booking_query, do: delivery_booking_query()

  @doc false
  def ci_query_explain_invite_user_query, do: invite_user_query()

  # ── Signing ─────────────────────────────────────────────────────────────────

  @doc """
  Records the invitee's signature. `params` (string keys):

    * `"waiver_sha256"` – the hash of the document the person was shown; refused
      if the waiver changed since (they must read the new one)
    * `"full_name"` – typed full legal name
    * `"consent_electronic"`, `"liability_release_acknowledged"` – both must be
      `true` (separate acknowledgments)
    * `"signature_strokes"` (SVG path strings), `"signature_width"`,
      `"signature_height"`
    * `"minors"` – optional `[%{"first_name", "last_name"}]`: children the signer
      attests to be the parent/legal guardian of (needs at least one child on the
      booking; at most `children_count`)
    * `"receipt"` – email a copy (only to the invitation's own email)

  `meta` carries `:ip` and `:user_agent` for the audit trail.

  Returns `{:ok, %{signatures: [...], invitation: invitation}}` or
  `{:error, reason}` where reason is `:invalid | :revoked | :consumed | :expired
  | :booking_cancelled | :waiver_changed | {:invalid, message} | %Ecto.Changeset{}`.
  """
  def sign(token, params, meta \\ %{}) when is_map(params) do
    with {:ok, invitation} <- fetch_by_token(token),
         waiver = WaiverDocument.build(invitation.booking.property),
         :ok <- check_waiver_unchanged(params, waiver),
         {:ok, strokes} <- check_strokes(params),
         {:ok, minors} <- parse_minors(invitation.booking, params) do
      persist_signatures(
        invitation,
        WaiverInvitation.hash_token(token),
        waiver,
        strokes,
        minors,
        params,
        meta
      )
    end
  end

  defp check_waiver_unchanged(params, waiver) do
    if String.downcase(to_string(params["waiver_sha256"])) == waiver.sha256,
      do: :ok,
      else: {:error, :waiver_changed}
  end

  defp check_strokes(params) do
    strokes = params["signature_strokes"]

    cond do
      not is_list(strokes) or strokes == [] ->
        {:error, {:invalid, "Please draw your signature."}}

      length(strokes) > @max_strokes or not Enum.all?(strokes, &is_binary/1) or
          strokes |> Enum.map(&byte_size/1) |> Enum.sum() > @max_stroke_bytes ->
        {:error,
         {:invalid, "That signature is too large. Clear it and sign again."}}

      true ->
        {:ok, strokes}
    end
  end

  defp parse_minors(%Booking{} = booking, params) do
    minors = params["minors"] |> List.wrap()
    children = booking.children_count || 0

    cond do
      minors == [] ->
        {:ok, []}

      children == 0 ->
        {:error, {:invalid, "There are no children on this booking."}}

      length(minors) > children ->
        {:error,
         {:invalid, "You listed more children than are on this booking."}}

      true ->
        parsed =
          Enum.map(minors, fn
            %{"first_name" => f, "last_name" => l}
            when is_binary(f) and is_binary(l) ->
              %{"first_name" => String.trim(f), "last_name" => String.trim(l)}

            _ ->
              nil
          end)

        if Enum.any?(
             parsed,
             &(is_nil(&1) or &1["first_name"] == "" or &1["last_name"] == "")
           ),
           do:
             {:error,
              {:invalid,
               "Enter the first and last name of each child you sign for."}},
           else:
             {:ok,
              Enum.uniq_by(
                parsed,
                &{String.downcase(&1["first_name"]),
                 String.downcase(&1["last_name"])}
              )}
    end
  end

  # Ecto.Multi is opaque; Dialyzer flags the transaction call (as for create_check_in/1).
  @dialyzer {:nowarn_function, persist_signatures: 7}
  defp persist_signatures(
         invitation,
         token_hash,
         waiver,
         strokes,
         minors,
         params,
         meta
       ) do
    booking = invitation.booking
    now = DateTime.utc_now()
    receipt_email = if params["receipt"] in [true, "true"], do: invitation.email

    base = %{
      "full_name" => params["full_name"],
      "email" => invitation.email,
      "phone" => invitation.phone,
      "receipt_email" => receipt_email,
      "signature_strokes" => strokes,
      "signature_width" => params["signature_width"],
      "signature_height" => params["signature_height"],
      "consent_electronic" => params["consent_electronic"] in [true, "true"],
      "liability_release_acknowledged" =>
        params["liability_release_acknowledged"] in [true, "true"],
      "signed_at" => now
    }

    # The adult signs for themself; if they are also a parent/legal guardian a
    # second record names the children (mirrors the kiosk's separate guardian block).
    rows =
      [
        {"web-" <> to_string(invitation.id),
         Map.merge(base, %{"role" => invitation.role, "minors" => []})}
      ] ++
        if minors == [],
          do: [],
          else: [
            {"web-g-" <> to_string(invitation.id),
             Map.merge(base, %{"role" => "parent_guardian", "minors" => minors})
             |> Map.put("receipt_email", nil)}
          ]

    multi =
      Multi.new()
      |> Multi.run(:consume, fn repo, _ ->
        consume(repo, invitation, token_hash, now)
      end)
      |> Multi.insert(
        :waiver_version,
        WaiverVersion.changeset(%WaiverVersion{}, %{
          "sha256" => waiver.sha256,
          "version" => waiver.version,
          "body" => waiver.text,
          "kind" => "waiver"
        }),
        on_conflict: :nothing,
        conflict_target: :sha256
      )
      |> Multi.run(:waiver_version_row, fn repo, _ ->
        {:ok, repo.get_by!(WaiverVersion, sha256: waiver.sha256)}
      end)

    multi =
      rows
      |> Enum.with_index()
      |> Enum.reduce(multi, fn {{client_id, attrs}, index}, acc ->
        Multi.run(acc, {:signature, index}, fn repo,
                                               %{waiver_version_row: version} ->
          %CheckInSignature{}
          |> CheckInSignature.pre_arrival_changeset(
            Map.put(attrs, "client_signature_id", client_id),
            booking.id,
            invitation.id,
            version,
            Map.put(meta, :user_id, invitation.user_id || booking.user_id)
          )
          |> repo.insert()
        end)
      end)

    multi =
      CheckInReceiptWorker.enqueue_step(multi, :receipts, fn changes ->
        changes
        |> Enum.filter(fn {key, _} -> match?({:signature, _}, key) end)
        |> Enum.map(fn {_, sig} -> sig end)
      end)

    case Repo.transaction(multi) do
      {:ok, changes} ->
        signatures =
          changes
          |> Enum.filter(fn {key, _} -> match?({:signature, _}, key) end)
          |> Enum.sort_by(fn {{:signature, i}, _} -> i end)
          |> Enum.map(fn {_, sig} -> sig end)

        broadcast_change(invitation.booking_id)

        {:ok,
         %{signatures: signatures, invitation: %{invitation | consumed_at: now}}}

      {:error, :consume, reason, _} ->
        {:error, reason}

      {:error, _step, %Ecto.Changeset{} = changeset, _} ->
        {:error, changeset}

      {:error, _step, reason, _} ->
        {:error, reason}
    end
  end

  # Single use: only one request can flip `consumed_at` from NULL, and only while
  # the same token is current and unexpired.
  defp consume(repo, invitation, token_hash, now) do
    {count, _} =
      from(i in WaiverInvitation,
        where:
          i.id == ^invitation.id and i.token_hash == ^token_hash and
            is_nil(i.consumed_at) and
            is_nil(i.revoked_at) and i.expires_at > ^now
      )
      |> repo.update_all(set: [consumed_at: now])

    if count == 1, do: {:ok, now}, else: {:error, :consumed}
  end
end
