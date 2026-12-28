defmodule YscWeb.Workers.SocialShareWorkerTest do
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures

  alias Ysc.Media.Image, as: MediaImage
  alias Ysc.Posts
  alias Ysc.Repo
  alias Ysc.Social
  alias Ysc.Social.InstagramImage
  alias Ysc.Social.MetaClient
  alias Ysc.Social.Share
  alias YscWeb.Workers.SocialShareWorker

  setup do
    original = Application.get_env(:ysc, :meta)

    Application.put_env(:ysc, :meta,
      access_token: "system-token",
      page_id: "PAGE"
    )

    on_exit(fn -> Application.put_env(:ysc, :meta, original) end)

    admin = user_fixture(%{role: :admin})

    image =
      %MediaImage{user_id: admin.id}
      |> MediaImage.add_image_changeset(%{
        raw_image_path: "https://assets.example.org/hero.webp",
        alt_text: "Dancing around the maypole"
      })
      |> Repo.insert!()

    {:ok, post} =
      Posts.create_post(
        %{
          "title" => "Midsummer",
          "url_name" => "midsummer-#{System.unique_integer([:positive])}",
          "raw_body" => "<div>Thanks for coming!</div>",
          "image_id" => image.id,
          "state" => "published"
        },
        admin
      )

    %{admin: admin, post: post}
  end

  defp share(post, platform, admin, attrs \\ %{}) do
    %Share{post_id: post.id, platform: platform, requested_by_id: admin.id}
    |> Share.request_changeset("Hello")
    |> Repo.insert!()
    |> Share.progress_changeset(attrs)
    |> Repo.update!()
  end

  # Answers Meta's requests from `answers` ("METHOD /path" => {status, body} or
  # :timeout) and reports each one to the test.
  defp stub_meta(answers) do
    test = self()

    Req.Test.stub(MetaClient, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      "/v26.0" <> path = conn.request_path
      key = "#{conn.method} #{path}"

      send(
        test,
        {:meta, key, URI.decode_query(body),
         Plug.Conn.get_req_header(conn, "authorization")}
      )

      answers =
        Map.put_new(
          answers,
          "GET /PAGE",
          {200,
           %{
             "access_token" => "page-token",
             "instagram_business_account" => %{"id" => "IG"}
           }}
        )

      case Map.fetch!(answers, key) do
        :timeout ->
          Req.Test.transport_error(conn, :timeout)

        {status, json} ->
          conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
      end
    end)
  end

  defp stub_image do
    {:ok, image} = Image.new(700, 1000, color: :blue)
    {:ok, webp} = Image.write(image, :memory, suffix: ".webp")

    Req.Test.stub(InstagramImage, fn conn ->
      Plug.Conn.send_resp(conn, 200, webp)
    end)
  end

  defp run(share, opts \\ []),
    do: perform_job(SocialShareWorker, %{share_id: share.id}, opts)

  defp meta_error(code, message),
    do: %{"error" => %{"code" => code, "message" => message}}

  test "posts a link to the Facebook page with the page's own token", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{"POST /PAGE/feed" => {200, %{"id" => "PAGE_1"}}})
    share = share(post, "facebook", admin)

    assert :ok = run(share)

    assert_received {:meta, "GET /PAGE", _, ["Bearer system-token"]}
    assert_received {:meta, "POST /PAGE/feed", body, ["Bearer page-token"]}
    assert body == %{"message" => "Hello", "link" => Social.post_url(post)}

    assert %{
             status: "posted",
             remote_id: "PAGE_1",
             permalink: "https://www.facebook.com/PAGE_1",
             posted_at: %DateTime{}
           } = Repo.reload(share)
  end

  test "posts a JPEG to Instagram", %{admin: admin, post: post} do
    stub_image()

    stub_meta(%{
      "POST /IG/media" => {200, %{"id" => "C1"}},
      "GET /C1" => {200, %{"status_code" => "FINISHED"}},
      "POST /IG/media_publish" => {200, %{"id" => "M1"}},
      "GET /M1" => {200, %{"permalink" => "https://www.instagram.com/p/x/"}}
    })

    share = share(post, "instagram", admin)
    assert :ok = run(share)

    assert_received {:meta, "POST /IG/media", body, _}
    assert body["image_url"] =~ ~r{social/#{share.id}-.+\.jpg}
    assert body["caption"] == "Hello"
    assert body["alt_text"] == "Dancing around the maypole"

    assert_received {:meta, "POST /IG/media_publish", %{"creation_id" => "C1"},
                     _}

    assert %{status: "posted", permalink: "https://www.instagram.com/p/x/"} =
             Repo.reload(share)
  end

  test "waits while Instagram prepares the image, then reuses its draft", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{"GET /C1" => {200, %{"status_code" => "IN_PROGRESS"}}})
    share = share(post, "instagram", admin, %{container_id: "C1"})

    assert {:snooze, _} = run(share)
    refute_received {:meta, "POST /IG/media", _, _}
    assert %{status: "pending"} = Repo.reload(share)
  end

  test "never repeats a publish request that got no answer", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{"POST /PAGE/feed" => :timeout})
    share = share(post, "facebook", admin)

    assert :ok = run(share)
    assert %{status: "unknown"} = Repo.reload(share)

    assert_received {:meta, "POST /PAGE/feed", _, _}
    assert :ok = run(share)
    refute_received {:meta, "POST /PAGE/feed", _, _}
  end

  test "does not resend after a crash during publishing", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{})
    share = share(post, "facebook", admin, %{status: "publishing"})

    assert :ok = run(share)
    assert %{status: "unknown"} = Repo.reload(share)
    refute_received {:meta, _, _, _}
  end

  test "retries problems before publishing and gives up on the last attempt", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{"GET /PAGE" => {500, meta_error(2, "Try later")}})
    share = share(post, "facebook", admin)

    assert {:error, _} = run(share, attempt: 1)
    assert %{status: "pending"} = Repo.reload(share)

    assert :ok = run(share, attempt: 5)

    assert %{status: "failed", error_message: "Try later"} = Repo.reload(share)
  end

  test "says so when the token no longer works", %{admin: admin, post: post} do
    stub_meta(%{"GET /PAGE" => {400, meta_error(190, "Session expired")}})
    share = share(post, "facebook", admin)

    assert :ok = run(share)
    assert %{status: "failed", error_message: message} = Repo.reload(share)
    assert message =~ "needs to be renewed"
    assert message =~ "Session expired"
  end

  test "fails when no Instagram account is linked", %{admin: admin, post: post} do
    stub_meta(%{"GET /PAGE" => {200, %{"access_token" => "page-token"}}})
    share = share(post, "instagram", admin)

    assert :ok = run(share)
    assert %{status: "failed"} = Repo.reload(share)
  end

  test "does not share a post that was unpublished meanwhile", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{})
    share = share(post, "facebook", admin)
    post |> Ecto.Changeset.change(state: :draft) |> Repo.update!()

    assert :ok = run(share)
    assert %{status: "failed"} = Repo.reload(share)
    refute_received {:meta, _, _, _}
  end
end
