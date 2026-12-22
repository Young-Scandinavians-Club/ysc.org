defmodule YscWeb.WaiverSignLiveTest do
  use YscWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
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
    member = user_fixture(%{first_name: "Mia"})

    booking =
      active_check_in_booking_fixture(%{user_id: member.id, children_count: 2})

    Ysc.Repo.insert!(%Bookings.BookingGuest{
      booking_id: booking.id,
      first_name: "Lilly",
      last_name: "Guest",
      is_child: true,
      order_index: 2
    })

    {:ok, member: member, booking: booking}
  end

  # Invites a guest and returns the token the guest received in their email.
  defp invitation_with_token(booking, attrs \\ %{}) do
    {:ok, invitation} =
      WaiverInvitations.invite(
        booking,
        Map.merge(
          %{"full_name" => "Greta Guest", "email" => "greta@example.com"},
          attrs
        )
      )

    assert_received {:email, email}
    [_, token] = Regex.run(~r{/waivers/sign/([\w-]+)}, email.text_body)
    {invitation, token}
  end

  defp fill_and_sign(view, overrides \\ %{}) do
    render_hook(view, "waiver_read", %{})

    render_hook(view, "signature", %{
      "strokes" => ["M1 1 L5 5 L9 9 L12 4 L20 20 L30 31"],
      "width" => 400,
      "height" => 160
    })

    params =
      Map.merge(
        %{
          "full_name" => "Greta Guest",
          "consent_electronic" => "true",
          "liability_release_acknowledged" => "true"
        },
        overrides
      )

    view |> form("#waiver-sign-form", sign: params) |> render_change()
    view
  end

  describe "disconnected mount" do
    test "dead render is a shell so crawlers skip the token lookup", %{
      conn: conn,
      booking: booking
    } do
      {_inv, token} = invitation_with_token(booking)

      {html, invitation_lookups} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            conn
            |> get(~p"/waivers/sign/#{token}")
            |> html_response(200)
          end,
          pattern:
            ~r/waiver_invitations|hashed_password|board_bio|pricing_items/i,
          caller_pids: [self()]
        )

      assert html =~ "Loading the waiver"
      assert html =~ ~s(id="waiver-sign-loading")
      refute html =~ "RELEASE OF LIABILITY"
      refute html =~ "waiver-sign-form"
      assert invitation_lookups == 0
    end
  end

  describe "unavailable links" do
    test "unknown token", %{conn: conn} do
      {:ok, view, html} =
        live(conn, ~p"/waivers/sign/#{String.duplicate("x", 43)}")

      assert html =~ "We can&#39;t find that link"
      refute has_element?(view, "#waiver-sign-form")
    end

    test "expired token", %{conn: conn, booking: booking} do
      {invitation, token} = invitation_with_token(booking)
      past = DateTime.add(DateTime.utc_now(), -60, :second)

      Repo.update_all(
        from(i in WaiverInvitation, where: i.id == ^invitation.id),
        set: [expires_at: past]
      )

      {:ok, view, html} = live(conn, ~p"/waivers/sign/#{token}")
      assert html =~ "This link has expired"
      refute has_element?(view, "#waiver-sign-form")
    end

    test "revoked token", %{conn: conn, booking: booking} do
      {invitation, token} = invitation_with_token(booking)
      WaiverInvitations.revoke(invitation)

      {:ok, _view, html} = live(conn, ~p"/waivers/sign/#{token}")
      assert html =~ "no longer active"
    end
  end

  describe "the waiver document" do
    test "shows the same document the kiosk is given, with a read-to-end gate",
         %{conn: conn, booking: booking} do
      {_inv, token} = invitation_with_token(booking)
      waiver = WaiverDocument.build(booking.property)

      {:ok, view, html} = live(conn, ~p"/waivers/sign/#{token}")

      assert has_element?(
               view,
               "#waiver-document[data-sha256='#{waiver.sha256}']"
             )

      assert html =~ "Signing electronically"
      assert html =~ "Express assumption of risk"
      assert html =~ "RELEASE OF LIABILITY AND WAIVER OF ORDINARY NEGLIGENCE"
      assert html =~ "Emergency medical authorization"
      assert html =~ "Severability and governing law"
      assert html =~ "If you are signing for a child"
      assert html =~ "for yourself"
      assert has_element?(view, "#waiver-scroll-hint")
      assert has_element?(view, "#waiver-sign-button[disabled]")

      render_hook(view, "waiver_read", %{})
      refute has_element?(view, "#waiver-scroll-hint")
    end

    test "rules content is escaped, never injected as markup" do
      html =
        YscWeb.WaiverMarkdown.to_html(
          "Hi <script>alert(1)</script> **bold** [x](javascript:alert(1)) [ok](https://ysc.org)"
        )
        |> Phoenix.HTML.safe_to_string()

      refute html =~ "<script>"
      assert html =~ "&lt;script&gt;"
      assert html =~ "<strong>bold</strong>"
      refute html =~ ~s(href="javascript)
      assert html =~ ~s(href="https://ysc.org")
    end
  end

  describe "signing" do
    test "cannot be submitted until read, consented, named and signed", %{
      conn: conn,
      booking: booking
    } do
      {_inv, token} = invitation_with_token(booking)
      {:ok, view, _} = live(conn, ~p"/waivers/sign/#{token}")

      # Inputs are locked until the waiver has been read to the end.
      assert has_element?(view, "#waiver-full-name[disabled]")
      assert has_element?(view, "#waiver-missing", "scroll to the end")
      render_hook(view, "waiver_read", %{})

      # Same "check the box" wording as the rest of the site (not British "tick").
      assert has_element?(
               view,
               "#waiver-missing",
               "check the electronic signing box"
             )

      assert has_element?(
               view,
               "#waiver-missing",
               "check the release of liability box"
             )

      refute has_element?(view, "#waiver-missing", "tick")

      # Read, named and consented, but no drawn signature yet.
      view
      |> form("#waiver-sign-form",
        sign: %{
          full_name: "Greta Guest",
          consent_electronic: "true",
          liability_release_acknowledged: "true"
        }
      )
      |> render_change()

      assert has_element?(view, "#waiver-sign-button[disabled]")

      # The page says what is still missing, and only that.
      assert has_element?(view, "#waiver-missing", "draw your signature")
      refute has_element?(view, "#waiver-missing", "scroll to the end")
      refute has_element?(view, "#waiver-missing", "full legal name")

      # Even a forced submit is refused server-side.
      html =
        render_submit(view, "sign", %{"sign" => %{"full_name" => "Greta Guest"}})

      assert html =~ "Please scroll to the end"
      assert {:ok, _} = WaiverInvitations.fetch_by_token(token)
    end

    test "a signed waiver is found by the kiosk lookup, and the link then dies",
         %{conn: conn, booking: booking} do
      {_inv, token} =
        invitation_with_token(booking, %{"phone" => "415-555-0199"})

      {:ok, view, _} = live(conn, ~p"/waivers/sign/#{token}")

      fill_and_sign(view, %{"receipt" => "true"})
      refute has_element?(view, "#waiver-sign-button[disabled]")
      html = view |> form("#waiver-sign-form") |> render_submit()

      assert html =~ "You&#39;re signed"
      assert has_element?(view, "#waiver-signed-next-steps")

      [signature] =
        Repo.all(from s in CheckInSignature, where: s.booking_id == ^booking.id)

      assert signature.full_name == "Greta Guest"
      assert signature.source == "pre_arrival"
      assert signature.receipt_email == "greta@example.com"

      sha = WaiverDocument.build(booking.property).sha256

      assert {:ok, _} =
               Bookings.find_waiver_coverage(
                 %{
                   role: "adult_guest",
                   full_name: "Greta Guest",
                   email: "greta@example.com"
                 },
                 sha
               )

      # Single use: reopening shows it as already signed.
      {:ok, _view, html} = live(conn, ~p"/waivers/sign/#{token}")
      assert html =~ "already been signed"
    end

    test "a guardian names each child; the children come from the booking", %{
      conn: conn,
      booking: booking
    } do
      {_inv, token} = invitation_with_token(booking)
      {:ok, view, html} = live(conn, ~p"/waivers/sign/#{token}")
      refute html =~ "waiver-child-0"

      fill_and_sign(view, %{"guardian" => "true"})
      assert has_element?(view, "#waiver-child-0-first-name[value='Lilly']")
      # Unnamed slot is blank for the guardian to fill in.
      assert has_element?(view, "#waiver-child-1-first-name")

      assert has_element?(
               view,
               "#waiver-guardian",
               "Check the box for each child"
             )

      # Guardian toggle on but nobody checked: not submittable.
      assert has_element?(view, "#waiver-sign-button[disabled]")
      assert has_element?(view, "#waiver-missing", "check each child")
      refute has_element?(view, "#waiver-missing", "tick")

      view
      |> form("#waiver-sign-form",
        sign: %{
          full_name: "Greta Guest",
          consent_electronic: "true",
          liability_release_acknowledged: "true",
          guardian: "true",
          minors: %{
            "0" => %{
              "covered" => "true",
              "first_name" => "Lilly",
              "last_name" => "Guest"
            }
          }
        }
      )
      |> render_change()

      refute has_element?(view, "#waiver-sign-button[disabled]")
      refute has_element?(view, "#waiver-missing")
      view |> form("#waiver-sign-form") |> render_submit()

      signatures =
        Repo.all(
          from s in CheckInSignature,
            where: s.booking_id == ^booking.id,
            order_by: s.inserted_at
        )

      assert Enum.map(signatures, & &1.role) |> Enum.sort() == [
               "adult_guest",
               "parent_guardian"
             ]

      guardian = Enum.find(signatures, &(&1.role == "parent_guardian"))

      assert guardian.minors == [
               %{"first_name" => "Lilly", "last_name" => "Guest"}
             ]
    end

    test "no guardian option when the booking has no children", %{
      conn: conn,
      member: member
    } do
      booking =
        active_check_in_booking_fixture(%{
          user_id: member.id,
          children_count: 0
        })

      {_inv, token} = invitation_with_token(booking)
      {:ok, view, _} = live(conn, ~p"/waivers/sign/#{token}")
      refute has_element?(view, "#waiver-guardian")
    end

    test "if the waiver changes while the page is open the signer must re-read it",
         %{conn: conn, booking: booking} do
      {_inv, token} = invitation_with_token(booking)
      {:ok, view, _} = live(conn, ~p"/waivers/sign/#{token}")
      fill_and_sign(view)

      # The club edits the rules after this page was loaded: what the signer saw
      # no longer matches the current document.
      :sys.replace_state(view.pid, fn state ->
        waiver = %{
          state.socket.assigns.waiver
          | sha256: String.duplicate("0", 64)
        }

        put_in(state.socket.assigns.waiver, waiver)
      end)

      html = view |> form("#waiver-sign-form") |> render_submit()

      assert html =~ "The waiver was just updated"
      assert has_element?(view, "#waiver-scroll-hint")

      assert Repo.aggregate(
               from(s in CheckInSignature, where: s.booking_id == ^booking.id),
               :count
             ) == 0

      assert {:ok, _} = WaiverInvitations.fetch_by_token(token)
    end

    test "choosing paper does not consume the link", %{
      conn: conn,
      booking: booking
    } do
      {_inv, token} = invitation_with_token(booking)
      {:ok, view, _} = live(conn, ~p"/waivers/sign/#{token}")

      html = view |> element("#waiver-use-paper") |> render_click()
      assert html =~ "paper sign-in book"
      assert {:ok, _} = WaiverInvitations.fetch_by_token(token)

      view |> element("#waiver-back-to-form") |> render_click()
      assert has_element?(view, "#waiver-sign-form")
    end

    test "coming back from the paper option clears the stored signature", %{
      conn: conn,
      booking: booking
    } do
      {_inv, token} = invitation_with_token(booking)
      {:ok, view, _} = live(conn, ~p"/waivers/sign/#{token}")

      fill_and_sign(view)
      refute has_element?(view, "#waiver-sign-button[disabled]")

      view |> element("#waiver-use-paper") |> render_click()
      view |> element("#waiver-back-to-form") |> render_click()

      # The restored signature pad is empty, so submitting must not be possible
      # with the signature drawn earlier.
      assert has_element?(view, "#waiver-sign-button[disabled]")
    end

    test "the page serves only the invitee's own booking and role", %{
      conn: conn,
      booking: booking
    } do
      {invitation, token} = invitation_with_token(booking)
      {:ok, _view, html} = live(conn, ~p"/waivers/sign/#{token}")

      # The booking member's name isn't a field the guest can sign as; the typed
      # name is theirs, and the stored role is the invitation's.
      assert html =~ "Mia"
      assert invitation.role == "adult_guest"
    end
  end
end
