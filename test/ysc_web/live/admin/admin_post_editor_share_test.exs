defmodule YscWeb.AdminPostEditorShareTest do
  use YscWeb.ConnCase, async: false
  use Oban.Testing, repo: Ysc.Repo

  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  alias Ysc.Media.Image
  alias Ysc.Posts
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

  defp image(user) do
    %Image{user_id: user.id}
    |> Image.add_image_changeset(%{
      raw_image_path: "/test/raw/hero-#{System.unique_integer()}.jpg"
    })
    |> Repo.insert!()
  end

  defp create_post(user, attrs \\ %{}) do
    {:ok, post} =
      Posts.create_post(
        Map.merge(
          %{
            "title" => "Midsummer",
            "url_name" => "midsummer-#{System.unique_integer([:positive])}",
            "raw_body" => "<div>Thanks!</div>",
            "image_id" => image(user).id,
            "state" => "draft"
          },
          attrs
        ),
        user
      )

    post
  end

  defp open_publish(conn, post) do
    {:ok, view, _html} = live(conn, ~p"/admin/posts/#{post.id}")
    render_click(view, "publish-post")
    view
  end

  test "publishing without ticking a network shares nothing", %{
    conn: conn,
    user: user
  } do
    post = create_post(user)
    view = open_publish(conn, post)

    assert has_element?(view, "#share-post-form")
    assert Repo.reload(post).state == :draft

    view |> form("#share-post-form") |> render_submit()

    assert_redirect(view)
    assert Repo.reload(post).state == :published
    assert Repo.aggregate(Share, :count) == 0
  end

  test "publishes and shares with the edited caption", %{conn: conn, user: user} do
    post = create_post(user)
    view = open_publish(conn, post)

    view
    |> form("#share-post-form", share: %{instagram: "true"})
    |> render_change()

    view
    |> form("#share-post-form", share: %{instagram_caption: "God midsommar!"})
    |> render_submit()

    assert_redirect(view)
    assert Repo.reload(post).state == :published

    assert %{"instagram" => %{caption: "God midsommar!", status: "pending"}} =
             shares = Social.shares_by_platform(post.id)

    refute Map.has_key?(shares, "facebook")
  end

  test "an invalid caption keeps the post a draft", %{conn: conn, user: user} do
    post = create_post(user)
    view = open_publish(conn, post)

    view
    |> form("#share-post-form", share: %{facebook: "true"})
    |> render_change()

    view
    |> form("#share-post-form", share: %{facebook_caption: ""})
    |> render_submit()

    assert has_element?(view, "#share-facebook", "can't be blank")
    assert Repo.reload(post).state == :draft
  end

  test "choosing the missing featured image leads to the share dialog", %{
    conn: conn,
    user: user
  } do
    post = create_post(user, %{"image_id" => nil})
    view = open_publish(conn, post)
    assert_patch(view, ~p"/admin/posts/#{post.id}/settings")

    send(
      view.pid,
      {YscWeb.MediaPickerComponent, :post_featured_image, image(user).id}
    )

    assert_patch(view, ~p"/admin/posts/#{post.id}")
    assert has_element?(view, "#share-post-form")
    refute has_element?(view, "#admin-post-settings-modal")
    assert Repo.reload(post).state == :draft
  end

  test "suggests captions from edits that are not autosaved yet", %{
    conn: conn,
    user: user
  } do
    post = create_post(user)
    {:ok, view, _html} = live(conn, ~p"/admin/posts/#{post.id}")
    slug = "lucia-#{System.unique_integer([:positive])}"

    view
    |> form("#edit_post_form", post: %{title: "Lucia", url_name: slug})
    |> render_change()

    render_click(view, "publish-post")

    assert %{title: "Lucia", url_name: ^slug} = Repo.reload(post)

    view
    |> form("#share-post-form", share: %{instagram: "true"})
    |> render_change()

    assert has_element?(view, "#share-instagram textarea", "Lucia")
    assert has_element?(view, "#share-instagram textarea", "/posts/#{slug}")
  end

  test "repeating a failed share keeps the caption", %{conn: conn, user: user} do
    post = create_post(user, %{"state" => "published"})

    {:ok, [share]} =
      Social.share_post(post, %{"facebook" => "My own words"}, user)

    Social.update_share(share, %{status: "failed", error_message: "No"})

    {:ok, view, _html} = live(conn, ~p"/admin/posts/#{post.id}")
    view |> element("#share-post") |> render_click()

    view
    |> form("#share-post-form", share: %{facebook: "true"})
    |> render_change()

    assert has_element?(view, "#share-facebook textarea", "My own words")
  end

  test "cancelling leaves the draft alone", %{conn: conn, user: user} do
    post = create_post(user)
    view = open_publish(conn, post)
    render_click(view, "close-share")

    refute has_element?(view, "#share-post-form")
    assert Repo.reload(post).state == :draft
  end

  test "a published post can be shared later and shows progress", %{
    conn: conn,
    user: user
  } do
    post = create_post(user, %{"state" => "published"})
    {:ok, view, _html} = live(conn, ~p"/admin/posts/#{post.id}")

    view |> element("#share-post") |> render_click()

    view
    |> form("#share-post-form", share: %{facebook: "true"})
    |> render_change()

    view |> form("#share-post-form") |> render_submit()
    assert has_element?(view, "#share-facebook-status[data-status=pending]")

    %{"facebook" => share} = Social.shares_by_platform(post.id)

    Social.update_share(share, %{status: "failed", error_message: "Page gone"})
    assert has_element?(view, "#share-facebook-status", "Page gone")
    assert has_element?(view, "#share-post-form input[name='share[facebook]']")

    Social.update_share(share, %{
      status: "posted",
      permalink: "https://www.facebook.com/1"
    })

    assert has_element?(
             view,
             "#share-facebook-status a[href='https://www.facebook.com/1']"
           )

    refute has_element?(view, "input[name='share[facebook]']")
  end

  test "volunteers publish without being offered sharing", %{user: admin} do
    volunteer = user_fixture(%{role: :volunteer})
    conn = log_in_user(build_conn(), volunteer)
    draft = create_post(admin)
    view = open_publish(conn, draft)

    assert_redirect(view)
    assert Repo.reload(draft).state == :published

    {:ok, view, _html} = live(conn, ~p"/admin/posts/#{draft.id}")
    refute has_element?(view, "#share-post")

    render_click(view, "open-share")
    refute has_element?(view, "#share-post-form")
  end

  test "without credentials, publishing works as before", %{
    conn: conn,
    user: user
  } do
    Application.put_env(:ysc, :meta, access_token: nil, page_id: nil)
    post = create_post(user)
    view = open_publish(conn, post)

    assert_redirect(view)
    assert Repo.reload(post).state == :published
  end
end
