defmodule Ysc.SocialTest do
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures

  alias Ysc.Posts
  alias Ysc.Repo
  alias Ysc.Social
  alias Ysc.Social.Share
  alias YscWeb.Workers.SocialShareWorker

  # Jobs run inline in tests by default; these look at what gets queued.
  setup do
    Process.put(:oban_testing, :manual)
    admin = user_fixture(%{role: :admin})

    {:ok, post} =
      Posts.create_post(
        %{
          "title" => "Midsummer",
          "url_name" => "midsummer-#{System.unique_integer([:positive])}",
          "raw_body" => "<div>Thanks for coming!</div>",
          "state" => "published"
        },
        admin
      )

    %{admin: admin, post: post}
  end

  test "suggests captions, with the address spelled out for Instagram", %{
    post: post
  } do
    captions = Social.default_captions(post)

    assert captions["facebook"] == "Midsummer\n\nThanks for coming!"
    assert captions["instagram"] =~ "/posts/#{post.url_name}"
    refute captions["instagram"] =~ "http"
  end

  test "leaves upload names and sizes out of captions", %{post: post} do
    body = """
    <div>Thanks for coming!</div>\
    <figure class="attachment attachment--preview"><img src="/a.jpg">\
    <figcaption class="attachment__caption">\
    <span class="attachment__name">IMG_1234.jpg</span> \
    <span class="attachment__size">2.4 MB</span></figcaption></figure>\
    <div>More text &amp; news.</div>\
    """

    assert Social.default_captions(%{post | rendered_body: body})["facebook"] ==
             "Midsummer\n\nThanks for coming!\n\nMore text & news."
  end

  test "suggests only the title for a post without text", %{post: post} do
    post = %{post | rendered_body: nil}
    assert Social.default_captions(post)["facebook"] == "Midsummer"
  end

  test "shortens long posts between words", %{post: post} do
    post = %{post | preview_text: String.duplicate("skål ", 200)}
    caption = Social.default_captions(post)["facebook"]

    assert String.ends_with?(caption, "skål…")
    assert String.length(caption) < 450
  end

  test "queues one job per chosen network", %{admin: admin, post: post} do
    assert {:ok, [share]} =
             Social.share(post, %{"facebook" => "Hi"}, admin)

    assert share.requested_by_id == admin.id
    assert_enqueued(worker: SocialShareWorker, args: %{share_id: share.id})
  end

  test "does not share twice, but lets a failed share be repeated", %{
    admin: admin,
    post: post
  } do
    {:ok, [share]} = Social.share(post, %{"facebook" => "Hi"}, admin)
    assert {:ok, []} = Social.share(post, %{"facebook" => "Hi"}, admin)

    Social.update_share(share, %{status: "posted"})
    assert {:ok, []} = Social.share(post, %{"facebook" => "Hi"}, admin)

    Social.update_share(share, %{status: "failed", error_message: "No"})
    Repo.delete_all(Oban.Job)

    assert {:ok, [again]} =
             Social.share(post, %{"facebook" => "Again"}, admin)

    assert again.id == share.id
    assert %{status: "pending", caption: "Again", error_message: nil} = again
    assert_enqueued(worker: SocialShareWorker, args: %{share_id: share.id})
  end

  test "replaces the job of a share that was cut off by a shutdown", %{
    admin: admin,
    post: post
  } do
    {:ok, [share]} = Social.share(post, %{"facebook" => "Hi"}, admin)
    [old_job] = Repo.all(Oban.Job)
    old_job |> Ecto.Changeset.change(state: "executing") |> Repo.update!()

    two_hours_ago =
      DateTime.utc_now()
      |> DateTime.add(-2, :hour)
      |> DateTime.truncate(:second)

    share |> Ecto.Changeset.change(updated_at: two_hours_ago) |> Repo.update!()

    assert {:ok, [_]} = Social.share(post, %{"facebook" => "Hi"}, admin)
    assert Repo.reload(old_job).state == "cancelled"

    assert [%{args: %{"share_id" => id}}] =
             all_enqueued(worker: SocialShareWorker)

    assert id == share.id
  end

  test "queues nothing when one caption is invalid", %{admin: admin, post: post} do
    captions = %{"facebook" => "Hi", "instagram" => String.duplicate("a", 2201)}

    assert [instagram_caption: _] = Social.caption_errors(captions)
    assert {:error, _} = Social.share(post, captions, admin)
    assert Repo.aggregate(Share, :count) == 0
    refute_enqueued(worker: SocialShareWorker)
  end

  test "refuses drafts and everyone but admins", %{
    admin: admin,
    post: post
  } do
    captions = %{"facebook" => "Hi"}

    assert {:error, :not_published} =
             Social.share(%{post | state: :draft}, captions, admin)

    for role <- [:volunteer, :member] do
      user = user_fixture(%{role: role})
      assert {:error, :unauthorized} = Social.share(post, captions, user)
    end

    assert Repo.aggregate(Share, :count) == 0
  end

  test "a share that stalled can be sent again" do
    old = DateTime.add(DateTime.utc_now(), -2, :hour)

    assert Share.sendable?(%Share{status: "publishing", updated_at: old})

    refute Share.sendable?(%Share{
             status: "publishing",
             updated_at: DateTime.utc_now()
           })

    refute Share.sendable?(%Share{status: "posted", updated_at: old})
  end

  describe "events" do
    setup %{admin: admin} do
      event =
        event_fixture(%{
          organizer_id: admin.id,
          title: "Crayfish Party",
          description: "Silly hats and snaps.",
          location_name: "Swedish American Hall",
          address: "2174 Market St, San Francisco, CA 94114",
          start_date: ~U[2045-08-19 00:00:00Z],
          start_time: ~T[18:00:00],
          end_date: nil
        })

      %{event: event}
    end

    test "suggests captions with the date, the place and where to get tickets",
         %{event: event} do
      ticket_tier_fixture(%{event_id: event.id})
      captions = Social.default_captions(event)

      details =
        "Crayfish Party\n\nAug 19, 2045 at 6:00 PM\nSwedish American Hall\n\nSilly hats and snaps."

      assert captions["facebook"] ==
               "#{details}\n\nGet your tickets: #{Social.page_url(event)}"

      assert Social.page_url(event) =~ "/events/#{event.id}"

      assert captions["instagram"] =~ "#{details}\n\nGet your tickets at "
      assert captions["instagram"] =~ ~r{/events\z}
      refute captions["instagram"] =~ "http"
    end

    test "does not promise tickets that aren't on sale", %{event: event} do
      facebook = &Social.default_captions(&1)["facebook"]
      url = Social.page_url(event)

      assert facebook.(event) =~ "\n\nDetails: #{url}"

      assert facebook.(%{event | tickets_tbd: true}) =~
               "Tickets coming soon. Details: #{url}"

      assert facebook.(%{event | external_ticket_url: "https://example.org"}) =~
               "Details and tickets: #{url}"
    end

    test "leaves out what isn't filled in", %{event: event} do
      event = %{event | description: "", location_name: nil, address: nil}

      assert Social.default_captions(event)["facebook"] =~
               ~r/\ACrayfish Party\n\nAug 19, 2045 at 6:00 PM\n\nDetails: /

      address = %{event | address: "2174 Market St"}
      assert Social.default_captions(address)["facebook"] =~ "2174 Market St"
    end

    test "queues a share once per network", %{admin: admin, event: event} do
      captions = %{"facebook" => "Hi"}
      assert {:ok, [share]} = Social.share(event, captions, admin)
      assert %{post_id: nil, event_id: event_id} = share
      assert event_id == event.id
      assert_enqueued(worker: SocialShareWorker, args: %{share_id: share.id})

      assert {:ok, []} = Social.share(event, captions, admin)

      assert %{"facebook" => %{caption: "Hi"}} =
               Social.shares_by_platform(event)
    end

    test "refuses drafts, past events and everyone but admins", %{
      admin: admin,
      event: event
    } do
      captions = %{"facebook" => "Hi"}
      draft = %{event | state: :draft}
      past = %{event | start_date: ~U[2020-08-19 00:00:00Z]}

      assert {:error, :not_published} = Social.share(draft, captions, admin)
      assert {:error, :ended} = Social.share(past, captions, admin)

      for role <- [:volunteer, :member] do
        user = user_fixture(%{role: role})
        assert {:error, :unauthorized} = Social.share(event, captions, user)
      end

      assert Repo.aggregate(Share, :count) == 0
    end
  end
end
