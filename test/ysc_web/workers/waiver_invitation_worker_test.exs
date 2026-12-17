defmodule YscWeb.Workers.WaiverInvitationWorkerTest do
  # Oban runs inline in tests, so `invite/2` already delivers; these tests drive
  # the worker directly to check delivery details.
  use Ysc.DataCase, async: false

  import Ecto.Query
  import Swoosh.TestAssertions
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures

  alias Ysc.Bookings.{WaiverInvitation, WaiverInvitations}
  alias Ysc.Repo
  alias YscWeb.Emails.WaiverInvitation, as: InvitationEmail
  alias YscWeb.Sms.WaiverInvitation, as: InvitationSms
  alias YscWeb.Workers.WaiverInvitationWorker

  setup do
    member = user_fixture(%{first_name: "Mia"})
    booking = active_check_in_booking_fixture(%{user_id: member.id})
    {:ok, member: member, booking: booking}
  end

  defp insert_invitation(booking, attrs) do
    %WaiverInvitation{}
    |> WaiverInvitation.create_changeset(
      Map.merge(
        %{"role" => "adult_guest", "full_name" => "Greta Guest"},
        attrs
      ),
      booking.id
    )
    |> Repo.insert!()
  end

  defp perform(invitation),
    do:
      perform_job(WaiverInvitationWorker, %{
        "invitation_id" => to_string(invitation.id)
      })

  defp token_from(body),
    do: body |> then(&Regex.run(~r{/waivers/sign/([\w-]+)}, &1)) |> List.last()

  test "emails a link that resolves to exactly that invitation", %{
    booking: booking
  } do
    invitation = insert_invitation(booking, %{"email" => "greta@example.com"})

    assert :ok = perform(invitation)

    assert_email_sent(fn email ->
      assert email.to == [{"", "greta@example.com"}]
      assert email.subject =~ "Sign the waiver"
      assert email.html_body =~ "/waivers/sign/"
      assert email.text_body =~ "Mia"
      assert email.text_body =~ "for yourself"

      assert {:ok, found} =
               WaiverInvitations.fetch_by_token(token_from(email.text_body))

      assert found.id == invitation.id
      # Same token in both bodies.
      assert token_from(email.text_body) == token_from(email.html_body)
    end)

    delivered = Repo.get!(WaiverInvitation, invitation.id)
    assert delivered.email_sent_at
    assert delivered.sms_sent_at == nil
    assert delivered.token_hash
  end

  test "delivery does not load user password hashes or booking JSON", %{
    booking: booking
  } do
    invitation = insert_invitation(booking, %{"email" => "slim@example.com"})

    {result, fat_cols} =
      Ysc.QueryCounter.with_query_counter(
        fn -> perform(invitation) end,
        pattern: ~r/hashed_password|board_bio|pricing_items/i,
        caller_pids: [self()]
      )

    assert result == :ok
    assert fat_cols == 0
  end

  test "texts the link when a phone number is given", %{booking: booking} do
    invitation = insert_invitation(booking, %{"phone" => "(415) 555-0142"})
    Cachex.del(:ysc_cache, "sms_rate_limit:14155550142")

    assert :ok = perform(invitation)

    delivered = Repo.get!(WaiverInvitation, invitation.id)
    assert delivered.sms_sent_at
    assert delivered.email_sent_at == nil
    refute_email_sent()
  end

  test "sends on every channel provided", %{booking: booking} do
    invitation =
      insert_invitation(booking, %{
        "email" => "g@example.com",
        "phone" => "415-555-0143"
      })

    Cachex.del(:ysc_cache, "sms_rate_limit:14155550143")

    assert :ok = perform(invitation)

    delivered = Repo.get!(WaiverInvitation, invitation.id)
    assert delivered.email_sent_at && delivered.sms_sent_at
    assert_email_sent(to: "g@example.com")
  end

  test "each delivery replaces the previous link", %{booking: booking} do
    invitation = insert_invitation(booking, %{"email" => "greta@example.com"})

    assert :ok = perform(invitation)
    assert_received {:email, first}
    assert :ok = perform(invitation)
    assert_received {:email, second}

    assert {:error, :invalid} =
             WaiverInvitations.fetch_by_token(token_from(first.text_body))

    assert {:ok, _} =
             WaiverInvitations.fetch_by_token(token_from(second.text_body))

    assert Repo.get!(WaiverInvitation, invitation.id).send_count == 2
  end

  test "a delivery that fails everywhere leaves the link the guest already has working",
       %{booking: booking} do
    invitation = insert_invitation(booking, %{"email" => "greta@example.com"})

    assert :ok = perform(invitation)
    assert_received {:email, first}
    old_token = token_from(first.text_body)
    live_hash = Repo.get!(WaiverInvitation, invitation.id).token_hash

    # Now the only contact is a number the SMS client cannot send to.
    Repo.update_all(from(i in WaiverInvitation, where: i.id == ^invitation.id),
      set: [email: nil, phone: "123"]
    )

    assert {:error, _} = perform(invitation)

    after_failure = Repo.get!(WaiverInvitation, invitation.id)
    assert after_failure.token_hash == live_hash
    assert after_failure.send_count == 1
    # The undelivered replacement is only staged, never live.
    assert after_failure.pending_token_hash
    assert {:ok, _} = WaiverInvitations.fetch_by_token(old_token)
  end

  test "a delivered replacement takes over and the staged token is cleared", %{
    booking: booking
  } do
    invitation = insert_invitation(booking, %{"email" => "greta@example.com"})
    assert :ok = perform(invitation)
    assert :ok = perform(invitation)

    row = Repo.get!(WaiverInvitation, invitation.id)
    assert row.pending_token_hash == nil
    assert row.send_count == 2
  end

  describe "SMS opt-out" do
    defp inbound!(from, body, at) do
      Repo.insert!(%Ysc.Sms.SmsReceived{
        provider: :flowroute,
        provider_message_id: Ecto.UUID.generate(),
        from: from,
        to: "18005550100",
        body: body,
        inserted_at: at,
        updated_at: at
      })
    end

    test "is not texted after replying STOP, even without an account", %{
      booking: booking
    } do
      invitation = insert_invitation(booking, %{"phone" => "(415) 555-0150"})
      Cachex.del(:ysc_cache, "sms_rate_limit:14155550150")
      inbound!("14155550150", "stop", ~U[2026-12-01 10:00:00Z])

      # Nothing was attempted, so there is nothing to retry.
      assert :ok = perform(invitation)

      row = Repo.get!(WaiverInvitation, invitation.id)
      assert row.sms_sent_at == nil
      assert row.last_sent_at == nil
    end

    test "still emails the guest when only the SMS channel is opted out", %{
      booking: booking
    } do
      invitation =
        insert_invitation(booking, %{
          "email" => "greta@example.com",
          "phone" => "415-555-0151"
        })

      inbound!("+1 (415) 555-0151", "STOP", ~U[2026-12-01 10:00:00Z])

      assert :ok = perform(invitation)

      row = Repo.get!(WaiverInvitation, invitation.id)
      assert row.email_sent_at
      assert row.sms_sent_at == nil
      assert_email_sent(to: "greta@example.com")
    end

    test "a later START re-subscribes the number", %{booking: booking} do
      invitation = insert_invitation(booking, %{"phone" => "415-555-0152"})
      Cachex.del(:ysc_cache, "sms_rate_limit:14155550152")
      inbound!("14155550152", "STOP", ~U[2026-12-01 10:00:00Z])
      inbound!("14155550152", "Start", ~U[2026-12-02 10:00:00Z])

      assert :ok = perform(invitation)
      assert Repo.get!(WaiverInvitation, invitation.id).sms_sent_at
    end
  end

  test "sends nothing for a signed, revoked or missing invitation", %{
    booking: booking
  } do
    invitation = insert_invitation(booking, %{"email" => "greta@example.com"})
    WaiverInvitations.revoke(invitation)

    assert :ok = perform(invitation)

    assert :ok =
             perform_job(WaiverInvitationWorker, %{
               "invitation_id" => Ecto.ULID.generate()
             })

    refute_email_sent()
  end

  test "sends nothing once the stay is over", %{member: member} do
    {past_in, past_out} = past_ended_stay_dates()

    booking =
      booking_fixture(%{
        user_id: member.id,
        status: :complete,
        checkin_date: past_in,
        checkout_date: past_out
      })

    invitation = insert_invitation(booking, %{"email" => "greta@example.com"})
    assert :ok = perform(invitation)
    refute_email_sent()
  end

  test "fails (to retry) when nothing could be delivered", %{booking: booking} do
    invitation = insert_invitation(booking, %{"phone" => "415-555-0144"})

    # A number the SMS client cannot send to (e.g. changed after the invitation).
    Repo.update_all(from(i in WaiverInvitation, where: i.id == ^invitation.id),
      set: [phone: "123"]
    )

    assert {:error, _} = perform(invitation)
    assert Repo.get!(WaiverInvitation, invitation.id).last_sent_at == nil
  end

  test "job args never carry the token", %{booking: booking} do
    invitation = insert_invitation(booking, %{"email" => "greta@example.com"})

    changeset =
      WaiverInvitationWorker.new(%{"invitation_id" => to_string(invitation.id)})

    assert Map.keys(Ecto.Changeset.get_field(changeset, :args)) == [
             "invitation_id"
           ]
  end

  describe "templates" do
    test "email renders for a guest and for the member", %{
      booking: booking,
      member: member
    } do
      booking = Repo.preload(booking, :user)
      guest = insert_invitation(booking, %{"email" => "greta@example.com"})
      expires = DateTime.utc_now()

      data =
        InvitationEmail.prepare_email_data(
          guest,
          booking,
          "https://x.test/waivers/sign/abc",
          expires
        )

      html = InvitationEmail.render(data)
      assert html =~ "Mia"
      assert html =~ "https://x.test/waivers/sign/abc"
      assert html =~ "added you"

      member_inv =
        insert_invitation(booking, %{
          "role" => "member",
          "full_name" => "Mia Member",
          "email" => member.email
        })

      data =
        InvitationEmail.prepare_email_data(
          member_inv,
          booking,
          "https://x.test/waivers/sign/abc",
          expires
        )

      assert InvitationEmail.render(data) =~ "Before your stay"
      assert InvitationEmail.text_body(data) =~ "Before your stay"
    end

    test "the expiry is stated in the cabin's time zone, not UTC", %{
      booking: booking
    } do
      booking = Repo.preload(booking, :user)
      guest = insert_invitation(booking, %{"email" => "greta@example.com"})

      # 04:00 UTC on the 19th is still the evening of the 18th at the cabin.
      data =
        InvitationEmail.prepare_email_data(
          guest,
          booking,
          "https://x.test/waivers/sign/abc",
          ~U[2026-12-19 04:00:00Z]
        )

      assert data.expires_on == "Dec 18, 2026 at 8:00 PM PST"
      assert InvitationEmail.text_body(data) =~ "Dec 18, 2026 at 8:00 PM PST"
      assert InvitationEmail.render(data) =~ "Dec 18, 2026 at 8:00 PM PST"
    end

    test "sms is short, signed [YSC] and carries the link" do
      body =
        InvitationSms.render(%{
          first_name: "Greta",
          inviter_name: "Mia",
          property_name: "Tahoe",
          sign_url: "https://x.test/waivers/sign/abc"
        })

      assert body =~ "[YSC]"
      assert body =~ "https://x.test/waivers/sign/abc"
      assert body =~ "STOP"
      assert String.length(body) < 320
    end
  end

  test "cancels instead of sending while waiver comms are disabled", %{
    booking: booking
  } do
    invitation =
      insert_invitation(booking, %{
        "email" => "greta@example.com",
        "phone" => "+14155550123"
      })

    Application.put_env(:ysc, :check_in_waiver_comms_enabled, false)

    on_exit(fn ->
      Application.put_env(:ysc, :check_in_waiver_comms_enabled, true)
    end)

    assert {:cancel, :waiver_comms_disabled} = perform(invitation)
    refute_email_sent()

    # Nothing was delivered, so no link was staged or promoted.
    assert Repo.get!(WaiverInvitation, invitation.id).last_sent_at == nil
  end
end
