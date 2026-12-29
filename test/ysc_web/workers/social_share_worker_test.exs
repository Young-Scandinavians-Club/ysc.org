defmodule YscWeb.Workers.SocialShareWorkerTest do
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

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
          conn
          |> Plug.Conn.put_resp_content_type(meta_content_type(conn))
          |> Plug.Conn.send_resp(status, Jason.encode!(json))
      end
    end)
  end

  # As the real API does: JSON is only labelled as such when asked for.
  defp meta_content_type(conn) do
    case Plug.Conn.get_req_header(conn, "accept") do
      ["application/json"] -> "application/json"
      _ -> "text/javascript"
    end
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
    assert body == %{"message" => "Hello", "link" => Social.page_url(post)}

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

  describe "when Meta refuses the publish request" do
    for {name, status, code} <- [
          {"for a missing permission", 403, 200},
          {"for too many requests", 400, 32},
          {"for too many requests without a code", 429, nil},
          {"without saying why", 401, nil},
          {"because of the content", 400, 100}
        ] do
      test "#{name}, the share failed and can be sent again", %{
        admin: admin,
        post: post
      } do
        answer = {unquote(status), meta_error(unquote(code), "Refused")}
        stub_meta(%{"POST /PAGE/feed" => answer})
        share = share(post, "facebook", admin)

        assert :ok = run(share)

        assert %{status: "failed", error_message: message} =
                 share = Repo.reload(share)

        assert message =~ "Refused"
        assert Share.sendable?(share)
      end
    end
  end

  test "treats Instagram's temporary errors as unclear, not refused", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{
      "GET /C1" => {200, %{"status_code" => "FINISHED"}},
      "POST /IG/media_publish" => {400, meta_error(-1, "Server error")}
    })

    share = share(post, "instagram", admin, %{container_id: "C1"})

    assert :ok = run(share)
    assert %{status: "unknown"} = Repo.reload(share)
  end

  test "tries again when Instagram temporarily can't take the image", %{
    admin: admin,
    post: post
  } do
    stub_image()
    share = share(post, "instagram", admin)

    for code <- [-2, -1, 1, 2] do
      stub_meta(%{"POST /IG/media" => {400, meta_error(code, "Try again")}})
      assert {:error, _} = run(share, attempt: 1)
      assert %{status: "pending"} = Repo.reload(share)
    end
  end

  test "treats an accepted request without a post id as unclear", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{"POST /PAGE/feed" => {200, %{}}})
    share = share(post, "facebook", admin)

    assert :ok = run(share)
    assert %{status: "unknown"} = Repo.reload(share)
  end

  test "treats an unreadable answer to the publish request as unclear", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{"POST /PAGE/feed" => {200, ["surprise"]}})
    share = share(post, "facebook", admin)

    assert :ok = run(share)
    assert %{status: "unknown"} = Repo.reload(share)
  end

  test "fails when the token gives no access to the page", %{
    admin: admin,
    post: post
  } do
    stub_meta(%{"GET /PAGE" => {200, %{"id" => "PAGE"}}})
    share = share(post, "facebook", admin)

    assert :ok = run(share)
    assert %{status: "failed", error_message: message} = Repo.reload(share)
    assert message =~ "no permission to post"
  end

  describe "Instagram's draft" do
    test "that was already published is not published again", %{
      admin: admin,
      post: post
    } do
      stub_meta(%{"GET /C1" => {200, %{"status_code" => "PUBLISHED"}}})
      share = share(post, "instagram", admin, %{container_id: "C1"})

      assert :ok = run(share)
      assert %{status: "unknown"} = Repo.reload(share)
      refute_received {:meta, "POST /IG/media_publish", _, _}
    end

    test "that Instagram rejected fails the share", %{admin: admin, post: post} do
      stub_meta(%{"GET /C1" => {200, %{"status_code" => "ERROR"}}})
      share = share(post, "instagram", admin, %{container_id: "C1"})

      assert :ok = run(share)
      assert %{status: "failed"} = Repo.reload(share)
    end

    test "is checked again later when the status is unavailable", %{
      admin: admin,
      post: post
    } do
      share = share(post, "instagram", admin, %{container_id: "C1"})

      for answer <- [{200, %{}}, :timeout] do
        stub_meta(%{"GET /C1" => answer})
        assert {:error, _} = run(share, attempt: 1)
        assert %{status: "pending"} = Repo.reload(share)
      end
    end
  end

  test "a post stays shared when its address can't be looked up", %{
    admin: admin,
    post: post
  } do
    for {answer, index} <- Enum.with_index([{200, %{}}, {500, %{}}]) do
      stub_meta(%{
        "GET /C1" => {200, %{"status_code" => "FINISHED"}},
        "POST /IG/media_publish" => {200, %{"id" => "M#{index}"}},
        "GET /M#{index}" => answer
      })

      share = share(post, "instagram", admin, %{container_id: "C1"})
      assert :ok = run(share)
      assert %{status: "posted", permalink: nil} = Repo.reload(share)
      Repo.delete!(share)
    end
  end

  describe "the image for Instagram" do
    setup do
      stub_meta(%{})
    end

    test "is required", %{admin: admin, post: post} do
      post |> Ecto.Changeset.change(image_id: nil) |> Repo.update!()
      share = share(post, "instagram", admin)

      assert :ok = run(share)

      assert %{
               status: "failed",
               error_message: "Instagram posts need an image."
             } =
               Repo.reload(share)
    end

    test "is uploaded again when storage is down, then fails the share", %{
      admin: admin,
      post: post
    } do
      uploader = Application.get_env(:ysc, :media_s3_uploader)

      Application.put_env(
        :ysc,
        :media_s3_uploader,
        Ysc.Media.BrokenTestS3Uploader
      )

      on_exit(fn -> Application.put_env(:ysc, :media_s3_uploader, uploader) end)

      stub_image()
      share = share(post, "instagram", admin)

      assert {:error, _} = run(share, attempt: 1)
      assert %{status: "pending"} = Repo.reload(share)

      assert :ok = run(share, attempt: 5)
      assert %{status: "failed"} = Repo.reload(share)
    end

    test "is downloaded again after a temporary problem", %{
      admin: admin,
      post: post
    } do
      share = share(post, "instagram", admin)

      Req.Test.stub(InstagramImage, &Plug.Conn.send_resp(&1, 503, ""))
      assert {:error, _} = run(share, attempt: 1)

      Req.Test.stub(InstagramImage, &Req.Test.transport_error(&1, :timeout))
      assert {:error, _} = run(share, attempt: 1)

      assert %{status: "pending"} = Repo.reload(share)
    end

    test "fails the share when the file is missing or broken", %{
      admin: admin,
      post: post
    } do
      for {status, body} <- [{404, ""}, {200, "not an image"}] do
        share = share(post, "instagram", admin)
        Req.Test.stub(InstagramImage, &Plug.Conn.send_resp(&1, status, body))

        assert :ok = run(share)
        assert %{status: "failed", error_message: message} = Repo.reload(share)
        assert message =~ "could not be prepared"
        Repo.delete!(share)
      end
    end
  end

  describe "events" do
    setup %{admin: admin, post: post} do
      event = event_fixture(%{organizer_id: admin.id, image_id: post.image_id})
      %{event: event}
    end

    defp event_share(event, platform) do
      %Share{event_id: event.id, platform: platform}
      |> Share.request_changeset("Hello")
      |> Repo.insert!()
    end

    test "posts a link to the event page and tells open editors", %{
      event: event
    } do
      stub_meta(%{"POST /PAGE/feed" => {200, %{"id" => "PAGE_1"}}})
      YscWeb.Endpoint.subscribe(Social.event_topic(event.id))
      share = event_share(event, "facebook")

      assert :ok = run(share)

      assert_received {:meta, "POST /PAGE/feed", body, _}
      assert body == %{"message" => "Hello", "link" => Social.page_url(event)}
      assert_received %{event: "share_updated"}
      assert %{status: "posted"} = Repo.reload(share)
    end

    test "needs a cover image for Instagram", %{event: event} do
      stub_meta(%{})
      event |> Ecto.Changeset.change(image_id: nil) |> Repo.update!()
      share = event_share(event, "instagram")

      assert :ok = run(share)

      assert %{status: "failed", error_message: message} = Repo.reload(share)
      assert message =~ "need an image"
    end

    test "is not sent once the event is cancelled", %{event: event} do
      stub_meta(%{})
      event |> Ecto.Changeset.change(state: :cancelled) |> Repo.update!()
      share = event_share(event, "facebook")

      assert :ok = run(share)

      assert %{status: "failed", error_message: message} = Repo.reload(share)
      assert message == "The event is no longer published."
      refute_received {:meta, _, _, _}
    end
  end
end
