defmodule YscWeb.AdminEventsShareTest do
  use YscWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  alias Ysc.Media.Image
  alias Ysc.Repo
  alias Ysc.Social
  alias Ysc.Social.Share

  setup %{conn: conn} do
    user = user_fixture(%{role: :admin})
    original = Application.get_env(:ysc, :meta)
    Application.put_env(:ysc, :meta, access_token: "token", page_id: "PAGE")
    on_exit(fn -> Application.put_env(:ysc, :meta, original) end)

    # Jobs run inline in tests. Meta being down keeps new shares pending.
    Req.Test.set_req_test_to_shared()
    on_exit(fn -> Req.Test.set_req_test_to_private() end)

    Req.Test.stub(Ysc.Social.MetaClient, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{})
    end)

    %{conn: log_in_user(conn, user), user: user}
  end

  defp create_event(user, attrs \\ %{}) do
    image =
      %Image{user_id: user.id}
      |> Image.add_image_changeset(%{
        raw_image_path: "/test/raw/cover-#{System.unique_integer()}.jpg"
      })
      |> Repo.insert!()

    %{
      organizer_id: user.id,
      title: "Crayfish Party",
      state: :draft,
      location_name: "Swedish American Hall",
      address: "2174 Market St, San Francisco, CA 94114",
      image_id: image.id
    }
    |> Map.merge(attrs)
    |> event_fixture()
  end

  defp open_editor(conn, event) do
    {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/edit")
    view
  end

  defp open_publish(conn, event) do
    view = open_editor(conn, event)
    view |> element("#publish-now-btn") |> render_click()
    view
  end

  test "publishing without ticking a network shares nothing", %{
    conn: conn,
    user: user
  } do
    event = create_event(user)
    view = open_publish(conn, event)

    assert has_element?(view, "#share-event-form")
    assert Repo.reload(event).state == :draft

    view |> form("#share-event-form") |> render_submit()

    assert_redirect(view, "/admin/events")
    assert Repo.reload(event).state == :published
    assert Repo.aggregate(Share, :count) == 0
  end

  test "publishes and shares with the edited caption", %{conn: conn, user: user} do
    event = create_event(user)
    view = open_publish(conn, event)

    view
    |> form("#share-event-form", share: %{facebook: "true"})
    |> render_change()

    assert has_element?(view, "#share-facebook textarea", "Crayfish Party")
    assert has_element?(view, "#share-facebook textarea", "/events/#{event.id}")

    view
    |> form("#share-event-form",
      share: %{facebook_caption: "Kom på kräftskiva!"}
    )
    |> render_submit()

    assert_redirect(view, "/admin/events")
    assert Repo.reload(event).state == :published

    assert %{"facebook" => %{caption: "Kom på kräftskiva!", status: "pending"}} =
             shares = Social.shares_by_platform(event)

    refute Map.has_key?(shares, "instagram")
  end

  test "keeps the chosen networks while asking about a cabin blackout", %{
    conn: conn,
    user: user
  } do
    event =
      create_event(user, %{
        location_name: "Clear Lake Cabin",
        address: "9325 Bass Road, Kelseyville, CA 95451"
      })

    view = open_publish(conn, event)
    refute has_element?(view, "#event-blackout-prompt-modal")

    view
    |> form("#share-event-form", share: %{facebook: "true"})
    |> render_change()

    view |> form("#share-event-form") |> render_submit()

    assert has_element?(view, "#event-blackout-prompt-modal")
    refute has_element?(view, "#share-event-form")
    assert Repo.reload(event).state == :draft
    assert Repo.aggregate(Share, :count) == 0

    render_click(view, "skip-blackout")
    assert Repo.reload(event).state == :published
    assert %{"facebook" => _} = Social.shares_by_platform(event)
  end

  test "an invalid caption keeps the event a draft", %{conn: conn, user: user} do
    event = create_event(user)
    view = open_publish(conn, event)

    view
    |> form("#share-event-form", share: %{facebook: "true"})
    |> render_change()

    view
    |> form("#share-event-form", share: %{facebook_caption: ""})
    |> render_submit()

    assert has_element?(view, "#share-facebook", "can't be blank")
    assert Repo.reload(event).state == :draft
  end

  test "cancelling leaves the draft alone", %{conn: conn, user: user} do
    event = create_event(user)
    view = open_publish(conn, event)
    render_click(view, "close-share")
    render_click(view, "confirm-share", %{"share" => %{"facebook" => "true"}})

    refute has_element?(view, "#share-event-form")
    assert Repo.reload(event).state == :draft
  end

  test "Instagram isn't offered without a cover image", %{
    conn: conn,
    user: user
  } do
    view = open_publish(conn, create_event(user, %{image_id: nil}))

    assert has_element?(view, "#share-instagram", "Add a cover image")
    refute has_element?(view, "input[name='share[instagram]']")
    assert has_element?(view, "input[name='share[facebook]']")
  end

  test "a published event can be shared later and shows progress", %{
    conn: conn,
    user: user
  } do
    event = create_event(user, %{state: :published})
    view = open_editor(conn, event)
    view |> element("#share-event") |> render_click()

    view |> form("#share-event-form") |> render_submit()
    assert Repo.aggregate(Share, :count) == 0

    view
    |> form("#share-event-form", share: %{instagram: "true"})
    |> render_change()

    view |> form("#share-event-form") |> render_submit()
    assert has_element?(view, "#share-instagram-status[data-status=pending]")

    %{"instagram" => share} = Social.shares_by_platform(event)

    Social.update_share(share, %{
      status: "posted",
      permalink: "https://www.instagram.com/p/1"
    })

    assert has_element?(
             view,
             "#share-instagram-status a[href='https://www.instagram.com/p/1']"
           )
  end

  test "a past event publishes without the dialog and can't be shared", %{
    conn: conn,
    user: user
  } do
    event =
      create_event(user, %{
        start_date: ~U[2020-08-19 00:00:00Z],
        end_date: ~U[2020-08-19 00:00:00Z]
      })

    view = open_publish(conn, event)
    assert_redirect(view, "/admin/events")

    view = open_editor(conn, event)
    refute has_element?(view, "#share-event")
    render_click(view, "open-share")
    refute has_element?(view, "#share-event-form")
  end

  test "volunteers publish without being offered sharing", %{user: admin} do
    conn = log_in_user(build_conn(), user_fixture(%{role: :volunteer}))
    event = create_event(admin)
    view = open_editor(conn, event)
    refute has_element?(view, "#schedule-share-note")

    view |> element("#publish-now-btn") |> render_click()
    assert_redirect(view, "/admin/events")
    assert Repo.reload(event).state == :published

    view = open_editor(conn, event)
    refute has_element?(view, "#share-event")
    render_click(view, "open-share")
    refute has_element?(view, "#share-event-form")
  end

  test "without credentials, publishing works as before", %{
    conn: conn,
    user: user
  } do
    Application.put_env(:ysc, :meta, access_token: nil, page_id: nil)
    event = create_event(user)
    view = open_publish(conn, event)

    assert_redirect(view, "/admin/events")
    assert Repo.reload(event).state == :published
  end
end
