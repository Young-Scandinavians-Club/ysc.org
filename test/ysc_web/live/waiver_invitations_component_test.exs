defmodule YscWeb.WaiverInvitationsComponentTest do
  # The member panel on the booking receipt.
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions
  import Ysc.AccountsFixtures
  import Ysc.BookingsFixtures

  alias Ysc.Bookings.{BookingGuest, WaiverInvitation, WaiverInvitations}
  alias Ysc.Repo

  setup %{conn: conn} do
    original_stripe_client = Application.get_env(:ysc, :stripe_client)
    Application.put_env(:ysc, :stripe_client, Ysc.TestStripeClient)

    on_exit(fn ->
      Application.put_env(:ysc, :stripe_client, original_stripe_client)
    end)

    member = user_fixture(%{first_name: "Mia"})

    booking =
      active_check_in_booking_fixture(%{user_id: member.id, guests_count: 2})

    Repo.insert!(%BookingGuest{
      booking_id: booking.id,
      first_name: "Greta",
      last_name: "Guest",
      order_index: 1
    })

    {:ok, conn: log_in_user(conn, member), member: member, booking: booking}
  end

  defp open(conn, booking) do
    {:ok, view, _html} = live(conn, ~p"/bookings/#{booking.id}/receipt")
    # The receipt loads its data asynchronously.
    render_async(view, 5_000)
    view
  end

  test "shows named adult guests and lets the member send them their own link",
       %{
         conn: conn,
         booking: booking
       } do
    view = open(conn, booking)
    assert has_element?(view, "#waiver-invitations")

    [guest_form] =
      booking
      |> Repo.preload(:booking_guests)
      |> Map.fetch!(:booking_guests)
      |> Enum.filter(&(&1.first_name == "Greta"))

    view
    |> form("#waiver-invite-form-#{guest_form.id}",
      invite: %{
        "full_name" => "Greta Guest",
        "email" => "greta@example.com",
        "phone" => ""
      }
    )
    |> render_submit()

    assert_email_sent(fn email ->
      assert [{_, "greta@example.com"}] = email.to
      assert email.text_body =~ "/waivers/sign/"
    end)

    assert has_element?(view, "#waiver-invitations-notice", "Greta Guest")
    # Status, never the link, is what the member sees.
    html = render(view)
    refute html =~ "/waivers/sign/"
    assert html =~ "Link sent"
    # The invited guest is no longer a suggestion.
    refute has_element?(view, "#waiver-invite-form-#{guest_form.id}")
  end

  test "the panel updates by itself when a guest signs while it is open", %{
    conn: conn,
    booking: booking
  } do
    {:ok, invitation} =
      WaiverInvitations.invite(booking, %{
        "full_name" => "Greta Guest",
        "email" => "greta@example.com"
      })

    assert_received {:email, email}
    [_, token] = Regex.run(~r{/waivers/sign/([\w-]+)}, email.text_body)

    view = open(conn, booking)
    row = "#waiver-invitation-#{invitation.id}"
    assert render(view |> element(row)) =~ "Link sent"
    assert has_element?(view, "#waiver-resend-#{invitation.id}")

    waiver = Ysc.Bookings.WaiverDocument.build(booking.property)

    assert {:ok, _} =
             WaiverInvitations.sign(token, %{
               "waiver_sha256" => waiver.sha256,
               "full_name" => "Greta Guest",
               "consent_electronic" => true,
               "liability_release_acknowledged" => true,
               "signature_strokes" => ["M1 1 L5 5 L9 9 L12 4 L20 20 L30 31"],
               "signature_width" => 400,
               "signature_height" => 160
             })

    # The notification reaches the receipt, which relays it to the panel (two
    # round trips through the LiveView process).
    _ = render(view)
    _ = render(view)

    assert render(view |> element(row)) =~ "Signed"
    refute has_element?(view, "#waiver-resend-#{invitation.id}")
  end

  test "rejects the member's own contact details", %{
    conn: conn,
    booking: booking,
    member: member
  } do
    view = open(conn, booking)

    view
    |> form("#waiver-invite-form",
      invite: %{
        "full_name" => "Not Mia",
        "email" => member.email,
        "phone" => ""
      }
    )
    |> render_submit()

    assert render(view) =~ "is yours"
    refute_email_sent()
    assert WaiverInvitations.list_for_booking(booking.id) == []
  end

  test "the member can get their own link, resend and cancel", %{
    conn: conn,
    booking: booking,
    member: member
  } do
    view = open(conn, booking)

    view |> element("#waiver-invite-self") |> render_click()
    assert_email_sent(to: {"", String.downcase(member.email)})
    refute has_element?(view, "#waiver-invite-self")

    [invitation] = WaiverInvitations.list_for_booking(booking.id)

    # Just sent: re-send is rate limited.
    view |> element("#waiver-resend-#{invitation.id}") |> render_click()
    assert render(view) =~ "just sent"

    view |> element("#waiver-revoke-#{invitation.id}") |> render_click()
    assert Repo.get!(WaiverInvitation, invitation.id).revoked_at
    refute has_element?(view, "#waiver-invitation-#{invitation.id}")
  end

  test "other people's bookings and finished stays show no panel", %{
    conn: conn,
    booking: booking
  } do
    other = user_fixture()
    refute YscWeb.WaiverInvitationsComponent.visible?(booking, other)
    refute YscWeb.WaiverInvitationsComponent.visible?(booking, nil)

    refute YscWeb.WaiverInvitationsComponent.visible?(
             %{booking | status: :draft},
             %{id: booking.user_id}
           )

    {past_in, past_out} = past_ended_stay_dates()
    past = %{booking | checkin_date: past_in, checkout_date: past_out}

    refute YscWeb.WaiverInvitationsComponent.visible?(past, %{
             id: booking.user_id
           })

    _ = conn
  end

  test "the panel is hidden while waiver comms are disabled", %{
    conn: conn,
    booking: booking,
    member: member
  } do
    assert YscWeb.WaiverInvitationsComponent.visible?(booking, member)

    Application.put_env(:ysc, :check_in_waiver_comms_enabled, false)

    on_exit(fn ->
      Application.put_env(:ysc, :check_in_waiver_comms_enabled, true)
    end)

    refute YscWeb.WaiverInvitationsComponent.visible?(booking, member)
    refute open(conn, booking) |> has_element?("#waiver-invitations")
  end
end
