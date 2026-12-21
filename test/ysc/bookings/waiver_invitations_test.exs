defmodule Ysc.Bookings.WaiverInvitationsTest do
  # Oban runs inline in tests, so inviting delivers (and emails) immediately.
  use Ysc.DataCase, async: false

  import Swoosh.TestAssertions
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures

  alias Ysc.Bookings

  alias Ysc.Bookings.{
    CheckInSignature,
    WaiverDocument,
    WaiverInvitation,
    WaiverInvitations
  }

  alias Ysc.Repo

  setup do
    member = user_fixture(%{phone_number: "+14155550100"})

    booking =
      active_check_in_booking_fixture(%{user_id: member.id, children_count: 2})

    {:ok, member: member, booking: booking}
  end

  defp sign_params(booking, overrides \\ %{}) do
    Map.merge(
      %{
        "waiver_sha256" => WaiverDocument.build(booking.property).sha256,
        "full_name" => "Greta Guest",
        "consent_electronic" => true,
        "liability_release_acknowledged" => true,
        "signature_strokes" => ["M1 1 L5 5 L9 9 L12 4 L20 20 L30 31"],
        "signature_width" => 400,
        "signature_height" => 160,
        "minors" => []
      },
      overrides
    )
  end

  # Delivers the invitation the way production does and returns the minted token.
  defp send_link(invitation) do
    assert {:ok, token, _} = WaiverInvitations.issue_token(invitation)
    token
  end

  defp invite_guest(booking, attrs \\ %{}) do
    {:ok, invitation} =
      WaiverInvitations.invite(
        booking,
        Map.merge(
          %{"full_name" => "Greta Guest", "email" => "greta@example.com"},
          attrs
        )
      )

    invitation
  end

  describe "invite/2" do
    test "creates an invitation and delivers a link that opens it", %{
      booking: booking
    } do
      invitation = invite_guest(booking, %{"phone" => "(415) 555-0199"})

      assert invitation.role == "adult_guest"
      assert invitation.booking_id == booking.id
      assert invitation.token_hash == nil
      assert invitation.phone == "(415) 555-0199"

      assert_email_sent(fn email ->
        assert [{_, "greta@example.com"}] = email.to

        assert [_, token] =
                 Regex.run(~r{/waivers/sign/([\w-]+)}, email.text_body)

        assert {:ok, found} = WaiverInvitations.fetch_by_token(token)
        assert found.id == invitation.id
      end)

      delivered = Repo.get!(WaiverInvitation, invitation.id)
      assert WaiverInvitations.status(delivered) == :sent
      assert delivered.email_sent_at && delivered.sms_sent_at
      assert delivered.send_count == 1
    end

    test "needs an email or a mobile number", %{booking: booking} do
      assert {:error, changeset} =
               WaiverInvitations.invite(booking, %{"full_name" => "No Contact"})

      assert %{email: [_]} = errors_on(changeset)
    end

    test "validates the phone number and email", %{booking: booking} do
      assert {:error, cs} =
               WaiverInvitations.invite(booking, %{
                 "full_name" => "Bad Phone",
                 "phone" => "12345"
               })

      assert %{phone: [_]} = errors_on(cs)

      assert {:error, cs} =
               WaiverInvitations.invite(booking, %{
                 "full_name" => "Bad Mail",
                 "email" => "nope"
               })

      assert %{email: [_]} = errors_on(cs)
    end

    test "refuses the member's own email so they cannot receive a guest's link",
         %{
           booking: booking,
           member: member
         } do
      assert {:error, cs} =
               WaiverInvitations.invite(booking, %{
                 "full_name" => "Some Guest",
                 "email" => String.upcase(member.email)
               })

      assert %{email: [msg]} = errors_on(cs)
      assert msg =~ "yours"

      assert {:error, cs} =
               WaiverInvitations.invite(booking, %{
                 "full_name" => "Some Guest",
                 "phone" => "415.555.0100"
               })

      assert %{phone: [_]} = errors_on(cs)
    end

    test "refuses a contact already used for someone else on the booking", %{
      booking: booking
    } do
      invite_guest(booking)

      assert {:error, cs} =
               WaiverInvitations.invite(booking, %{
                 "full_name" => "Other Person",
                 "email" => "Greta@Example.com"
               })

      assert %{email: [msg]} = errors_on(cs)
      assert msg =~ "someone else"
    end

    test "does not invite the same person twice", %{booking: booking} do
      invite_guest(booking)

      assert {:error, cs} =
               WaiverInvitations.invite(booking, %{
                 "full_name" => "greta  guest",
                 "email" => "greta@example.com"
               })

      assert errors_on(cs) != %{}
    end

    test "only for confirmed bookings that have not ended", %{member: member} do
      draft = booking_fixture(%{user_id: member.id, status: :draft})

      assert {:error, :booking_not_confirmed} =
               WaiverInvitations.invite(draft, %{
                 "full_name" => "Greta Guest",
                 "email" => "g@example.com"
               })

      {past_in, past_out} = past_ended_stay_dates()

      ended =
        booking_fixture(%{
          user_id: member.id,
          status: :complete,
          checkin_date: past_in,
          checkout_date: past_out
        })

      assert {:error, :booking_ended} =
               WaiverInvitations.invite(ended, %{
                 "full_name" => "Greta Guest",
                 "email" => "g@example.com"
               })
    end

    test "invite_member/1 uses the account email", %{
      booking: booking,
      member: member
    } do
      assert {:ok, invitation} = WaiverInvitations.invite_member(booking)
      assert invitation.role == "member"
      assert invitation.email == String.downcase(member.email)
      assert invitation.phone == nil
    end

    test "invite/2 loads the member without password hashes or bios", %{
      booking: booking
    } do
      {result, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            WaiverInvitations.invite(booking, %{
              "full_name" => "Slim Guest",
              "email" => "slim-invite@example.com"
            })
          end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert {:ok, _} = result
      assert fat_cols == 0
    end
  end

  describe "tokens" do
    test "only the hash is stored; expiry is capped at checkout", %{
      booking: booking
    } do
      invitation = invite_guest(booking)
      assert {:ok, token, updated} = WaiverInvitations.issue_token(invitation)

      assert updated.token_hash == WaiverInvitation.hash_token(token)
      refute updated.token_hash == token
      assert byte_size(token) >= 40

      checkout = YscWeb.TimeZone.at_utc(booking.checkout_date, ~T[11:00:00])

      cap =
        DateTime.add(
          DateTime.utc_now(),
          WaiverInvitations.link_validity_days() * 86_400,
          :second
        )

      assert DateTime.compare(
               updated.expires_at,
               Enum.min([checkout, cap], DateTime)
             ) in [:eq, :lt]
    end

    test "a new token invalidates the previous link", %{booking: booking} do
      invitation = invite_guest(booking)
      first = send_link(invitation)
      second = send_link(invitation)

      assert {:error, :invalid} = WaiverInvitations.fetch_by_token(first)
      assert {:ok, _} = WaiverInvitations.fetch_by_token(second)
    end

    test "unknown or malformed tokens are invalid" do
      assert {:error, :invalid} = WaiverInvitations.fetch_by_token("short")

      assert {:error, :invalid} =
               WaiverInvitations.fetch_by_token(String.duplicate("a", 43))

      assert {:error, :invalid} = WaiverInvitations.fetch_by_token(nil)
    end

    test "fetch_by_token loads stay identity without user secrets or booking JSON",
         %{booking: booking, member: member} do
      member
      |> Ecto.Changeset.change(%{board_bio: "must not load this bio"})
      |> Repo.update!()

      token = booking |> invite_guest() |> send_link()

      {result, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> WaiverInvitations.fetch_by_token(token) end,
          pattern:
            ~r/hashed_password|board_bio|pricing_items|modification_hold_attrs/i,
          caller_pids: [self()]
        )

      assert {:ok, invitation} = result
      assert invitation.booking.user.first_name == member.first_name
      assert is_nil(invitation.booking.user.hashed_password)
      assert is_nil(invitation.booking.user.board_bio)
      assert is_nil(invitation.booking.user.last_name)
      assert is_nil(invitation.booking.pricing_items)
      assert fat_cols == 0
    end

    test "sign-page and delivery queries omit fat user and booking columns" do
      {sql, _params} =
        Repo.to_sql(:all, WaiverInvitations.ci_query_explain_query())

      refute sql =~ "hashed_password"
      refute sql =~ "pricing_items"

      {delivery_sql, _} =
        Repo.to_sql(
          :all,
          WaiverInvitations.ci_query_explain_delivery_booking_query()
        )

      refute delivery_sql =~ "hashed_password"
      refute delivery_sql =~ "pricing_items"
      assert delivery_sql =~ "reference_id"

      {invite_sql, _} =
        Repo.to_sql(
          :all,
          WaiverInvitations.ci_query_explain_invite_user_query()
        )

      refute invite_sql =~ "hashed_password"
      refute invite_sql =~ "board_bio"
      assert invite_sql =~ "email"
      assert invite_sql =~ "first_name"
    end

    test "links expire", %{booking: booking} do
      token = booking |> invite_guest() |> send_link()
      future = DateTime.add(DateTime.utc_now(), 15 * 86_400, :second)

      assert {:error, :expired} =
               WaiverInvitations.fetch_by_token(token, future)
    end

    test "revoked links stop working and cannot be re-minted", %{
      booking: booking
    } do
      invitation = invite_guest(booking)
      token = send_link(invitation)
      assert :ok = WaiverInvitations.revoke(invitation)

      assert {:error, :revoked} = WaiverInvitations.fetch_by_token(token)

      assert {:error, :revoked} =
               WaiverInvitations.sign(token, sign_params(booking))

      assert {:error, :inactive} = WaiverInvitations.issue_token(invitation)
      assert {:error, :inactive} = WaiverInvitations.resend(invitation)
    end

    test "no link for a cancelled booking", %{booking: booking} do
      invitation = invite_guest(booking)
      token = send_link(invitation)

      booking |> Ecto.Changeset.change(status: :canceled) |> Repo.update!()

      assert {:error, :booking_cancelled} =
               WaiverInvitations.fetch_by_token(token)
    end

    test "resend is rate limited", %{booking: booking} do
      invitation = invite_guest(booking)
      WaiverInvitations.mark_sent(invitation, [:email])

      assert {:error, :too_soon} = WaiverInvitations.resend(invitation)

      later = DateTime.add(DateTime.utc_now(), 600, :second)
      assert {:ok, _job} = WaiverInvitations.resend(invitation, later)
    end
  end

  describe "sign/3" do
    test "writes a booking-scoped signature on the shared waiver version", %{
      booking: booking
    } do
      invitation = invite_guest(booking, %{"phone" => "415-555-0199"})
      token = send_link(invitation)

      assert {:ok, %{signatures: [signature]}} =
               WaiverInvitations.sign(token, sign_params(booking), %{
                 ip: "203.0.113.7",
                 user_agent: "TestUA"
               })

      waiver = WaiverDocument.build(booking.property)
      signature = Repo.preload(signature, :waiver_version)

      assert signature.source == "pre_arrival"
      assert signature.role == "adult_guest"
      assert signature.check_in_id == nil
      assert signature.booking_id == booking.id
      assert signature.invitation_id == invitation.id
      assert signature.full_name == "Greta Guest"
      assert signature.email == "greta@example.com"
      assert signature.phone == "415-555-0199"

      assert signature.consent_electronic and
               signature.liability_release_acknowledged

      assert signature.signature_strokes == [
               "M1 1 L5 5 L9 9 L12 4 L20 20 L30 31"
             ]

      assert signature.signed_ip == "203.0.113.7"
      assert signature.signed_user_agent == "TestUA"
      assert signature.waiver_version.sha256 == waiver.sha256
      assert signature.waiver_version.body == waiver.text
      assert String.length(signature.record_hash) == 64

      assert Repo.get!(WaiverInvitation, invitation.id).consumed_at

      assert WaiverInvitations.status(
               Repo.get!(WaiverInvitation, invitation.id)
             ) == :signed
    end

    test "is single use", %{booking: booking} do
      token = booking |> invite_guest() |> send_link()

      assert {:ok, _} = WaiverInvitations.sign(token, sign_params(booking))

      assert {:error, :consumed} =
               WaiverInvitations.sign(token, sign_params(booking))

      assert {:error, :consumed} = WaiverInvitations.fetch_by_token(token)

      assert Repo.aggregate(
               from(s in CheckInSignature, where: s.booking_id == ^booking.id),
               :count
             ) == 1
    end

    test "the previous link cannot be used after a re-send", %{booking: booking} do
      invitation = invite_guest(booking)
      old = send_link(invitation)
      _new = send_link(invitation)

      assert {:error, :invalid} =
               WaiverInvitations.sign(old, sign_params(booking))
    end

    test "an expired link cannot sign", %{booking: booking} do
      invitation = invite_guest(booking)
      token = send_link(invitation)

      past = DateTime.add(DateTime.utc_now(), -60, :second)

      from(i in WaiverInvitation, where: i.id == ^invitation.id)
      |> Repo.update_all(set: [expires_at: past])

      assert {:error, :expired} =
               WaiverInvitations.sign(token, sign_params(booking))
    end

    test "requires both separate acknowledgments", %{booking: booking} do
      token = booking |> invite_guest() |> send_link()

      assert {:error, %Ecto.Changeset{} = cs} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{"consent_electronic" => false})
               )

      assert %{consent_electronic: _} = errors_on(cs)

      assert {:error, %Ecto.Changeset{} = cs} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{
                   "liability_release_acknowledged" => false
                 })
               )

      assert %{liability_release_acknowledged: _} = errors_on(cs)

      # Failed attempts don't burn the link.
      assert {:ok, _} = WaiverInvitations.sign(token, sign_params(booking))
    end

    test "requires a typed name and a drawn signature", %{booking: booking} do
      token = booking |> invite_guest() |> send_link()

      assert {:error, %Ecto.Changeset{} = cs} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{"full_name" => " "})
               )

      assert %{full_name: _} = errors_on(cs)

      assert {:error, {:invalid, _}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{"signature_strokes" => []})
               )

      assert {:error, {:invalid, _}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{
                   "signature_strokes" => List.duplicate("M0 0 L1 1", 500)
                 })
               )

      assert Repo.get!(
               WaiverInvitation,
               token
               |> WaiverInvitations.fetch_by_token()
               |> elem(1)
               |> Map.fetch!(:id)
             ).consumed_at == nil
    end

    test "refuses a signature on a waiver the signer did not see", %{
      booking: booking
    } do
      token = booking |> invite_guest() |> send_link()

      assert {:error, :waiver_changed} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{
                   "waiver_sha256" => String.duplicate("0", 64)
                 })
               )
    end

    test "a guardian names the children they sign for", %{booking: booking} do
      token = booking |> invite_guest() |> send_link()

      minors = [
        %{"first_name" => "Lilly", "last_name" => "Guest"},
        %{"first_name" => "Max", "last_name" => "Guest"}
      ]

      assert {:ok, %{signatures: [adult, guardian]}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{"minors" => minors})
               )

      assert adult.role == "adult_guest" and adult.minors == []
      assert guardian.role == "parent_guardian"
      assert guardian.minors == minors
      assert guardian.booking_id == booking.id
      assert guardian.full_name == adult.full_name
    end

    test "cannot sign for more children than the booking has, or unnamed ones",
         %{booking: booking} do
      token = booking |> invite_guest() |> send_link()

      three =
        for n <- 1..3, do: %{"first_name" => "Kid#{n}", "last_name" => "Guest"}

      assert {:error, {:invalid, _}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{"minors" => three})
               )

      assert {:error, {:invalid, _}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{
                   "minors" => [%{"first_name" => "Solo", "last_name" => ""}]
                 })
               )
    end

    test "no guardian signature when the booking has no children", %{
      member: member
    } do
      booking =
        active_check_in_booking_fixture(%{
          user_id: member.id,
          children_count: 0
        })

      token = booking |> invite_guest() |> send_link()

      assert {:error, {:invalid, _}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{
                   "minors" => [%{"first_name" => "A", "last_name" => "B"}]
                 })
               )
    end

    test "emails a receipt only to the invitation's own address, and only when asked",
         %{booking: booking} do
      token = booking |> invite_guest() |> send_link()

      assert {:ok, %{signatures: [signature]}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{"receipt" => true})
               )

      assert signature.receipt_email == "greta@example.com"

      assert_received {:email,
                       %{
                         subject: "Your YSC cabin sign-in receipt",
                         to: [{_, "greta@example.com"}]
                       }}

      other =
        invite_guest(booking, %{
          "full_name" => "Hans Host",
          "email" => "hans@example.com"
        })

      token = send_link(other)

      assert {:ok, %{signatures: [signature]}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{"full_name" => "Hans Host"})
               )

      assert signature.receipt_email == nil

      refute_received {:email,
                       %{
                         subject: "Your YSC cabin sign-in receipt",
                         to: [{_, "hans@example.com"}]
                       }}
    end

    test "the member signs as member (and can be the guardian)", %{
      booking: booking
    } do
      {:ok, invitation} = WaiverInvitations.invite_member(booking)
      token = send_link(invitation)

      assert {:ok, %{signatures: [signature, guardian]}} =
               WaiverInvitations.sign(
                 token,
                 sign_params(booking, %{
                   "full_name" => "Mia Member",
                   "minors" => [
                     %{"first_name" => "Lilly", "last_name" => "Member"}
                   ]
                 })
               )

      assert signature.role == "member"
      assert guardian.role == "parent_guardian"
    end
  end

  describe "kiosk coverage (find_waiver_coverage/3)" do
    test "a guest who signed on their phone is found by name + email or phone",
         %{booking: booking} do
      invitation = invite_guest(booking, %{"phone" => "415-555-0199"})
      token = send_link(invitation)

      {:ok, %{signatures: [signature]}} =
        WaiverInvitations.sign(token, sign_params(booking))

      sha = WaiverDocument.build(booking.property).sha256

      assert {:ok, found} =
               Bookings.find_waiver_coverage(
                 %{
                   role: "adult_guest",
                   full_name: "greta GUEST",
                   email: "Greta@example.com"
                 },
                 sha
               )

      assert found.id == signature.id

      assert {:ok, _} =
               Bookings.find_waiver_coverage(
                 %{
                   role: "adult_guest",
                   full_name: "Greta Guest",
                   phone: "(415) 555-0199"
                 },
                 sha
               )

      assert {:error, :none} =
               Bookings.find_waiver_coverage(
                 %{
                   role: "adult_guest",
                   full_name: "Greta Guest",
                   email: "someone@else.com"
                 },
                 sha
               )

      assert {:error, :outdated} =
               Bookings.find_waiver_coverage(
                 %{
                   role: "adult_guest",
                   full_name: "Greta Guest",
                   email: "greta@example.com"
                 },
                 String.duplicate("a", 64)
               )

      # Collapsed internal whitespace matches the indexed SQL expression
      # (`regexp_replace(trim(full_name), '\s+', ' ', 'g')`).
      assert {:ok, _} =
               Bookings.find_waiver_coverage(
                 %{
                   role: "adult_guest",
                   full_name: "  Greta   Guest  ",
                   email: "greta@example.com"
                 },
                 sha
               )
    end

    test "a member who signed on their phone is found through the booking", %{
      booking: booking,
      member: member
    } do
      {:ok, invitation} = WaiverInvitations.invite_member(booking)

      {:ok, %{signatures: [signature]}} =
        invitation
        |> send_link()
        |> WaiverInvitations.sign(
          sign_params(booking, %{"full_name" => "Mia Member"})
        )

      sha = WaiverDocument.build(booking.property).sha256

      assert {:ok, found} =
               Bookings.find_waiver_coverage(%{role: "member"}, sha, [member.id])

      assert found.id == signature.id

      assert {:error, :none} =
               Bookings.find_waiver_coverage(%{role: "member"}, sha, [
                 user_fixture().id
               ])
    end
  end

  describe "member coverage follows the signer, not the booking's owner" do
    defp sign_member!(booking, member) do
      booking = Repo.preload(booking, :user)
      {:ok, invitation} = WaiverInvitations.invite_member(booking)

      {:ok, %{signatures: [signature]}} =
        invitation
        |> send_link()
        |> WaiverInvitations.sign(
          sign_params(booking, %{
            "full_name" => "#{member.first_name} #{member.last_name}"
          })
        )

      signature
    end

    test "reassigning the booking does not hand the signature to the new owner",
         %{booking: booking, member: member} do
      signature = sign_member!(booking, member)
      assert signature.user_id == member.id

      new_owner = user_fixture()

      booking
      |> Ecto.Changeset.change(user_id: new_owner.id)
      |> Repo.update!()

      sha = WaiverDocument.build(booking.property).sha256
      reassigned = Repo.get!(Ysc.Bookings.Booking, booking.id)

      # The new owner (the booking's current user) never signed.
      assert {:error, :none} =
               Bookings.find_waiver_coverage(%{role: "member"}, sha, [
                 reassigned.user_id
               ])

      # The signer is still covered on any booking they hold.
      assert {:ok, found} =
               Bookings.find_waiver_coverage(%{role: "member"}, sha, [member.id])

      assert found.id == signature.id
    end

    test "a guest's signature carries no account", %{booking: booking} do
      token = booking |> invite_guest() |> send_link()

      assert {:ok, %{signatures: [signature]}} =
               WaiverInvitations.sign(token, sign_params(booking))

      assert signature.user_id == nil
    end

    test "kiosk member signatures are bound to the signing owner", %{
      booking: booking,
      member: member
    } do
      waiver = %{
        "sha256" => Ysc.Bookings.WaiverVersion.hash("Kiosk rules"),
        "version" => "kiosk-1",
        "body" => "Kiosk rules"
      }

      host = %{
        "sha256" => Ysc.Bookings.WaiverVersion.hash("Host rules"),
        "version" => "host-1",
        "body" => "Host rules"
      }

      {:ok, check_in} =
        Bookings.create_check_in(%{
          rules_agreed: true,
          bookings: [booking],
          waiver: waiver,
          host_agreement: host,
          signatures: [
            %{
              "client_signature_id" => Ecto.UUID.generate(),
              "role" => "member",
              "full_name" => "Mia Member",
              "signature_strokes" => ["M 1 1 L 50 20"],
              "signature_width" => 400,
              "signature_height" => 160,
              "minors" => [],
              "consent_electronic" => true,
              "liability_release_acknowledged" => true,
              "host_agreement_acknowledged" => true,
              "signed_at" => DateTime.utc_now()
            }
          ]
        })

      [signature] = check_in.signatures
      assert signature.user_id == member.id

      new_owner = user_fixture()

      assert {:ok, _} =
               Bookings.find_waiver_coverage(
                 %{role: "member"},
                 waiver["sha256"],
                 [
                   member.id
                 ]
               )

      assert {:error, :none} =
               Bookings.find_waiver_coverage(
                 %{role: "member"},
                 waiver["sha256"],
                 [
                   new_owner.id
                 ]
               )
    end
  end

  describe "guest coverage lookups" do
    test "match on formatted phone or email without needing the same punctuation",
         %{booking: booking} do
      guest = invite_guest(booking, %{"phone" => "(415) 555-0177"})
      token = send_link(guest)
      {:ok, _} = WaiverInvitations.sign(token, sign_params(booking))
      sha = WaiverDocument.build(booking.property).sha256

      lookup = fn extra ->
        Bookings.find_waiver_coverage(
          Map.merge(
            %{role: "adult_guest", full_name: "  greta   GUEST "},
            extra
          ),
          sha
        )
      end

      assert {:ok, signature} = lookup.(%{phone: "+1 415.555.0177"})
      # Coverage returns identity + waiver version/hash, not stroke paths or
      # the waiver body (those stay on disk for the receipt worker).
      assert signature.id
      assert signature.inserted_at
      assert signature.waiver_version.sha256 == sha
      assert is_binary(signature.waiver_version.version)
      assert signature.signature_strokes == []

      assert {:ok, _} = lookup.(%{email: " GRETA@example.com "})
      assert {:error, :none} = lookup.(%{email: "someone@else.com"})
      assert {:error, :none} = lookup.(%{phone: "415-555-9999"})
      # Too few digits never match.
      assert {:error, :none} = lookup.(%{phone: "0177"})
    end

    test "coverage lookup does not SELECT signature strokes or waiver body",
         %{booking: booking} do
      guest = invite_guest(booking, %{"phone" => "(415) 555-0177"})
      token = send_link(guest)
      {:ok, _} = WaiverInvitations.sign(token, sign_params(booking))
      sha = WaiverDocument.build(booking.property).sha256

      {_result, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Bookings.find_waiver_coverage(
              %{
                role: "adult_guest",
                full_name: "Greta Guest",
                email: "greta@example.com"
              },
              sha
            )
          end,
          pattern: ~r/signature_strokes|"body"/i,
          caller_pids: [self()]
        )

      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          Bookings.ci_query_explain_guest_waiver_coverage_query()
        )

      refute sql =~ "signature_strokes"
      refute sql =~ "body"
      assert sql =~ "sha256"
      assert sql =~ "version"
      assert fat_cols == 0
    end

    test "batched guest coverage also omits strokes and the waiver body" do
      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          Bookings.ci_query_explain_guest_waiver_coverage_batch_query()
        )

      refute sql =~ "signature_strokes"
      refute sql =~ "\"body\""
      assert sql =~ "sha256"
      assert sql =~ "version"
      assert sql =~ "full_name"
      # Two identities are OR'd so one round trip can cover a cabin party.
      assert sql =~ " OR "
    end
  end

  describe "one signature scope" do
    test "a signature cannot belong to a check-in and a booking at once", %{
      booking: booking
    } do
      token = booking |> invite_guest() |> send_link()

      {:ok, %{signatures: [signature]}} =
        WaiverInvitations.sign(token, sign_params(booking))

      {:ok, check_in} = Bookings.create_check_in(%{rules_agreed: true})

      version =
        Repo.get!(Ysc.Bookings.WaiverVersion, signature.waiver_version_id)

      changeset =
        %CheckInSignature{}
        |> CheckInSignature.pre_arrival_changeset(
          %{
            "client_signature_id" => "web-scope-test",
            "role" => "adult_guest",
            "full_name" => "Greta Guest",
            "signature_strokes" => ["M1 1 L5 5"],
            "signature_width" => 400,
            "signature_height" => 160,
            "consent_electronic" => true,
            "liability_release_acknowledged" => true,
            "signed_at" => DateTime.utc_now()
          },
          booking.id,
          nil,
          version
        )
        |> Ecto.Changeset.put_change(:check_in_id, check_in.id)

      assert {:error, cs} = Repo.insert(changeset)

      assert {"must belong to a check-in or a booking, not both or neither", _} =
               cs.errors[:check_in_id]
    end
  end

  describe "staged tokens" do
    test "stage_token keeps the live link until mark_sent promotes it", %{
      booking: booking
    } do
      invitation = invite_guest(booking)
      old = send_link(invitation)

      {:ok, staged, row} = WaiverInvitations.stage_token(invitation)
      assert {:ok, _} = WaiverInvitations.fetch_by_token(old)
      assert {:error, :invalid} = WaiverInvitations.fetch_by_token(staged)

      WaiverInvitations.mark_sent(row, [:email])

      assert {:ok, _} = WaiverInvitations.fetch_by_token(staged)
      assert {:error, :invalid} = WaiverInvitations.fetch_by_token(old)
    end

    test "a staged token is not promoted once the invitation is revoked", %{
      booking: booking
    } do
      invitation = invite_guest(booking)
      {:ok, staged, row} = WaiverInvitations.stage_token(invitation)
      :ok = WaiverInvitations.revoke(invitation)

      WaiverInvitations.mark_sent(row, [:email])

      assert {:error, _} = WaiverInvitations.fetch_by_token(staged)
    end
  end

  test "signatures stay append-only", %{booking: booking} do
    token = booking |> invite_guest() |> send_link()

    {:ok, %{signatures: [signature]}} =
      WaiverInvitations.sign(token, sign_params(booking))

    assert_raise Postgrex.Error, ~r/append-only/, fn ->
      signature
      |> Ecto.Changeset.change(full_name: "Tampered")
      |> Repo.update!()
    end
  end

  describe "while waiver comms are disabled" do
    setup do
      Application.put_env(:ysc, :check_in_waiver_comms_enabled, false)

      on_exit(fn ->
        Application.put_env(:ysc, :check_in_waiver_comms_enabled, true)
      end)
    end

    test "inviting a guest is refused: no invitation, no email or SMS", %{
      booking: booking
    } do
      assert {:error, :comms_disabled} =
               WaiverInvitations.invite(booking, %{
                 "full_name" => "Greta Guest",
                 "email" => "greta@example.com",
                 "phone" => "+14155550123"
               })

      assert Repo.aggregate(WaiverInvitation, :count) == 0
      refute_email_sent()
    end

    test "inviting the member is refused", %{booking: booking} do
      assert {:error, :comms_disabled} =
               WaiverInvitations.invite_member(booking)

      assert Repo.aggregate(WaiverInvitation, :count) == 0
      refute_email_sent()
    end

    test "re-sending an existing invitation is refused", %{booking: booking} do
      Application.put_env(:ysc, :check_in_waiver_comms_enabled, true)
      invitation = invite_guest(booking)
      Application.put_env(:ysc, :check_in_waiver_comms_enabled, false)

      assert {:error, :comms_disabled} = WaiverInvitations.resend(invitation)
    end
  end
end
