defmodule Ysc.PostsTest do
  @moduledoc """
  Tests for the Ysc.Posts context module.
  """
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures
  import Swoosh.TestAssertions

  alias Ysc.Posts
  alias Ysc.Posts.{Post, Comment}
  alias Ysc.Repo

  setup do
    author = user_fixture(%{role: "admin"})
    regular_user = user_fixture()

    %{author: author, regular_user: regular_user}
  end

  describe "create_post/2" do
    test "creates a post when authorized", %{author: author} do
      attrs = %{
        "title" => "Test Post",
        "preview_text" => "A preview",
        "body" => "Post body content",
        "url_name" => "test-post",
        "state" => "draft"
      }

      assert {:ok, %Post{} = post} = Posts.create_post(attrs, author)
      assert post.title == "Test Post"
      assert post.user_id == author.id
      assert post.updated_by_id == author.id
    end

    test "returns error when user is not authorized", %{regular_user: user} do
      attrs = %{"title" => "Test Post", "body" => "Content"}

      assert {:error, :unauthorized} = Posts.create_post(attrs, user)
    end

    test "scrubs raw_body and ignores client-supplied rendered_body", %{
      author: author
    } do
      attrs = %{
        "title" => "XSS Post",
        "url_name" => "xss-post-#{System.unique_integer([:positive])}",
        "raw_body" => "<p>Hello</p><script>alert(1)</script>",
        "rendered_body" => "<script>document.cookie</script>"
      }

      assert {:ok, %Post{} = post} = Posts.create_post(attrs, author)
      assert post.rendered_body =~ "Hello"
      refute post.rendered_body =~ "<script"
    end

    test "keeps Trix figure attachments in rendered_body", %{author: author} do
      attrs = %{
        "title" => "Figure Post",
        "url_name" => "figure-post-#{System.unique_integer([:positive])}",
        "raw_body" =>
          ~s(<p>Hello</p><figure class="attachment"><img src="https://example.com/x.jpg" alt="x"></figure>)
      }

      assert {:ok, %Post{} = post} = Posts.create_post(attrs, author)
      assert post.rendered_body =~ "<figure"
      assert post.rendered_body =~ "<img"
    end
  end

  describe "list_posts_by_ids/2" do
    test "returns posts in the same order as ids", %{author: author} do
      {:ok, post_a} =
        Posts.create_post(
          %{"title" => "A", "body" => "Body", "url_name" => "post-a"},
          author
        )

      {:ok, post_b} =
        Posts.create_post(
          %{"title" => "B", "body" => "Body", "url_name" => "post-b"},
          author
        )

      posts = Posts.list_posts_by_ids([post_b.id, post_a.id])
      assert Enum.map(posts, & &1.id) == [post_b.id, post_a.id]
    end

    test "preserves duplicate ids and skips nil or invalid ids", %{
      author: author
    } do
      {:ok, post} =
        Posts.create_post(
          %{"title" => "Dup", "body" => "Body", "url_name" => "post-dup"},
          author
        )

      posts =
        Posts.list_posts_by_ids([
          post.id,
          nil,
          "images.php",
          post.id,
          "invalid-id"
        ])

      assert Enum.map(posts, & &1.id) == [post.id, post.id]
    end
  end

  describe "get_post/2" do
    test "returns post by id", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{"title" => "Test", "body" => "Body", "url_name" => "test"},
          author
        )

      result = Posts.get_post(post.id)
      assert result.id == post.id
    end

    test "preloads associations when requested", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "preload-get-post"
          },
          author
        )

      result = Posts.get_post(post.id, [:author, :featured_image])
      assert result.id == post.id
      assert Ecto.assoc_loaded?(result.author)
      assert Ecto.assoc_loaded?(result.featured_image)
    end

    test "returns nil for non-existent post" do
      assert Posts.get_post(Ecto.ULID.generate()) == nil
    end

    test "returns nil for invalid ULID values" do
      assert Posts.get_post("images.php") == nil
    end
  end

  describe "get_post!/1" do
    test "returns post by id", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{"title" => "Test", "body" => "Body", "url_name" => "test-get"},
          author
        )

      result = Posts.get_post!(post.id)
      assert result.id == post.id
    end

    test "raises for non-existent post" do
      assert_raise Ecto.NoResultsError, fn ->
        Posts.get_post!(Ecto.ULID.generate())
      end
    end

    test "raises NoResultsError for invalid ULID format" do
      assert_raise Ecto.NoResultsError, fn ->
        Posts.get_post!("images.php")
      end
    end
  end

  describe "get_post_by_url_name/2" do
    test "returns post by url_name", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "my-unique-slug"
          },
          author
        )

      result = Posts.get_post_by_url_name("my-unique-slug")
      assert result.id == post.id
    end

    test "returns nil for non-existent url_name" do
      assert Posts.get_post_by_url_name("nonexistent-slug") == nil
    end

    test "preloads associations when requested", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "preload-url-name"
          },
          author
        )

      result =
        Posts.get_post_by_url_name("preload-url-name", [
          :author,
          :featured_image
        ])

      assert result.id == post.id
      assert Ecto.assoc_loaded?(result.author)
      assert Ecto.assoc_loaded?(result.featured_image)
    end
  end

  describe "get_post_by_id_or_url_name/1" do
    test "returns post by id", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{"title" => "Test", "body" => "Body", "url_name" => "id-or-url"},
          author
        )

      result = Posts.get_post_by_id_or_url_name(post.id)
      assert result.id == post.id
    end

    test "returns post by ULID-shaped url_name when id differs", %{
      author: author
    } do
      ulid_slug = Ecto.ULID.generate()

      {:ok, post} =
        Posts.create_post(
          %{"title" => "Test", "body" => "Body", "url_name" => ulid_slug},
          author
        )

      refute to_string(post.id) == ulid_slug
      assert Posts.get_post_by_id_or_url_name(ulid_slug).id == post.id
    end

    test "returns post by non-ULID url_name without raising", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "images.php-slug-#{System.unique_integer()}"
          },
          author
        )

      assert Posts.get_post_by_id_or_url_name(post.url_name).id == post.id
      assert Posts.get_post_by_id_or_url_name("images.php") == nil
    end
  end

  describe "update_post/4" do
    test "updates post when authorized", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Original",
            "body" => "Body",
            "url_name" => "update-test"
          },
          author
        )

      assert {:ok, updated} =
               Posts.update_post(post, %{"title" => "Updated"}, author)

      assert updated.title == "Updated"
    end

    test "returns error when not authorized", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{"title" => "Original", "body" => "Body", "url_name" => "auth-test"},
          author
        )

      assert {:error, :unauthorized} =
               Posts.update_post(post, %{"title" => "Updated"}, user)
    end

    test "sets updated_by_id to whoever performed the update", %{author: author} do
      editor = user_fixture(%{role: "admin"})

      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Original",
            "body" => "Body",
            "url_name" => "updated-by-test"
          },
          author
        )

      assert post.updated_by_id == author.id

      assert {:ok, updated} =
               Posts.update_post(post, %{"title" => "Edited"}, editor)

      assert updated.updated_by_id == editor.id
    end

    test "ignores a client-supplied updated_by_id (not mass-assignable)", %{
      author: author
    } do
      other_user = user_fixture()

      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Original",
            "body" => "Body",
            "url_name" => "no-mass-assign-test"
          },
          author
        )

      assert {:ok, updated} =
               Posts.update_post(
                 post,
                 %{"title" => "Edited", "updated_by_id" => other_user.id},
                 author
               )

      assert updated.updated_by_id == author.id
    end

    test "publishing post when author has no board position sets board_position_at_publish to nil",
         %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Member post",
            "body" => "Body",
            "url_name" => "member-post-nil-board",
            "state" => "draft"
          },
          author
        )

      assert post.board_position_at_publish == nil

      assert {:ok, published} =
               Posts.update_post(
                 post,
                 %{
                   "state" => "published",
                   "published_on" => DateTime.utc_now()
                 },
                 author
               )

      assert published.state == :published
      assert published.board_position_at_publish == nil
    end

    test "sets board_position_at_publish from author when publishing", %{
      author: author
    } do
      {:ok, author} =
        author
        |> Ecto.Changeset.change(%{board_position: :president})
        |> Repo.update()

      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Board snapshot",
            "body" => "Body",
            "url_name" => "board-snapshot",
            "state" => "draft"
          },
          author
        )

      published_on = DateTime.utc_now() |> DateTime.truncate(:second)

      assert {:ok, published} =
               Posts.update_post(
                 post,
                 %{
                   "state" => "published",
                   "published_on" => published_on
                 },
                 author
               )

      assert published.state == :published
      assert published.board_position_at_publish == "president"
    end

    test "does not override board_position_at_publish when already provided", %{
      author: author
    } do
      {:ok, author} =
        author
        |> Ecto.Changeset.change(%{board_position: :president})
        |> Repo.update()

      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Manual board field",
            "body" => "Body",
            "url_name" => "board-manual",
            "state" => "draft"
          },
          author
        )

      published_on = DateTime.utc_now() |> DateTime.truncate(:second)

      assert {:ok, published} =
               Posts.update_post(
                 post,
                 %{
                   "state" => "published",
                   "published_on" => published_on,
                   "board_position_at_publish" => "treasurer"
                 },
                 author
               )

      assert published.board_position_at_publish == "treasurer"
    end

    test "uses atom keys for board snapshot when params use atom state", %{
      author: author
    } do
      {:ok, author} =
        author
        |> Ecto.Changeset.change(%{board_position: :secretary})
        |> Repo.update()

      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Atom keys",
            "body" => "Body",
            "url_name" => "board-atoms",
            "state" => "draft"
          },
          author
        )

      published_on = DateTime.utc_now() |> DateTime.truncate(:second)

      assert {:ok, published} =
               Posts.update_post(
                 post,
                 %{state: :published, published_on: published_on},
                 author
               )

      assert published.board_position_at_publish == "secretary"
    end
  end

  describe "restore_post/2" do
    test "restores a deleted post to draft", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Restore me",
            "body" => "Body",
            "url_name" => "restore-me-#{System.unique_integer([:positive])}",
            "state" => "draft"
          },
          author
        )

      assert {:ok, deleted} = Posts.soft_delete_post(post, author)
      assert deleted.state == :deleted

      assert {:ok, restored} = Posts.restore_post(deleted, author)
      assert restored.state == :draft
      assert is_nil(restored.deleted_on)
      assert is_nil(restored.published_on)
    end

    test "refuses published posts", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Live restore",
            "body" => "Body",
            "url_name" => "live-restore-#{System.unique_integer([:positive])}",
            "state" => "draft"
          },
          author
        )

      published_on = DateTime.utc_now() |> DateTime.truncate(:second)

      assert {:ok, published} =
               Posts.update_post(
                 post,
                 %{state: :published, published_on: published_on},
                 author
               )

      assert {:error, :invalid_state} = Posts.restore_post(published, author)
      assert Posts.get_post(published.id).state == :published
    end
  end

  describe "update_post_editor/4" do
    test "updates editorial fields and sets updated_by_id", %{author: author} do
      editor = user_fixture(%{role: "admin"})

      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Original",
            "body" => "Body",
            "url_name" => "editor-updated-by-test"
          },
          author
        )

      assert {:ok, updated} =
               Posts.update_post_editor(post, %{"title" => "Edited"}, editor)

      assert updated.title == "Edited"
      assert updated.updated_by_id == editor.id
    end

    test "ignores mass-assigned lifecycle fields", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Original",
            "body" => "Body",
            "url_name" => "editor-lifecycle-test",
            "state" => "draft"
          },
          author
        )

      assert {:ok, updated} =
               Posts.update_post_editor(
                 post,
                 %{"title" => "Edited", "state" => "published"},
                 author
               )

      assert updated.title == "Edited"
      assert updated.state == :draft
    end

    test "returns error when not authorized", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Original",
            "body" => "Body",
            "url_name" => "editor-auth-test"
          },
          author
        )

      assert {:error, :unauthorized} =
               Posts.update_post_editor(post, %{"title" => "Edited"}, user)
    end

    test "ignores forged rendered_body and derives HTML from raw_body", %{
      author: author
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Safe",
            "raw_body" => "<p>Safe</p>",
            "url_name" =>
              "editor-rendered-body-#{System.unique_integer([:positive])}"
          },
          author
        )

      assert {:ok, updated} =
               Posts.update_post_editor(
                 post,
                 %{
                   "raw_body" => "<p>Updated</p><script>alert(1)</script>",
                   "rendered_body" => "<script>document.cookie</script>"
                 },
                 author
               )

      assert updated.rendered_body =~ "Updated"
      refute updated.rendered_body =~ "<script"

      assert {:ok, unchanged_html} =
               Posts.update_post_editor(
                 post,
                 %{"rendered_body" => "<script>alert(1)</script>"},
                 author
               )

      refute unchanged_html.rendered_body =~ "<script"
    end
  end

  describe "list_posts/1 and list_posts/2" do
    test "returns published posts", %{author: author} do
      {:ok, post1} =
        Posts.create_post(
          %{
            "title" => "Published 1",
            "body" => "Body",
            "url_name" => "pub-1",
            "state" => "published",
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      # Make it not featured
      post1
      |> Ecto.Changeset.change(featured_post: false)
      |> Repo.update!()

      result = Posts.list_posts(10)
      assert result != []
    end

    test "omits author secrets and image upload_data", %{
      author: author
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Slim list card",
            "preview_text" => "Card preview",
            "body" => "<p>Full article for reading time.</p>",
            "url_name" => "slim-list-card",
            "state" => "published",
            "featured_post" => false,
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      {posts, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Posts.list_posts(10) end,
          pattern: ~r/hashed_password|board_bio|upload_data/i,
          caller_pids: [self()]
        )

      listed = Enum.find(posts, &(&1.id == post.id))
      assert listed
      assert listed.title == "Slim list card"
      assert listed.preview_text == "Card preview"
      assert listed.author.id == author.id
      assert listed.author.first_name
      assert is_nil(listed.author.hashed_password)
      assert Ecto.assoc_loaded?(listed.author)
      assert Ecto.assoc_loaded?(listed.author.current_avatar)
      assert Ecto.assoc_loaded?(listed.featured_image)
      assert fat_cols == 0
    end

    test "omits raw_body from the card SELECT", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Card toast",
            "preview_text" => "Card preview",
            "raw_body" => "<p>Full article that must not be selected.</p>",
            "url_name" => "card-toast-#{System.unique_integer([:positive])}",
            "state" => "published",
            "featured_post" => false,
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      {posts, raw_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Posts.list_posts(10) end,
          pattern: ~r/raw_body/i,
          caller_pids: [self()]
        )

      listed = Enum.find(posts, &(&1.id == post.id))
      assert listed
      assert is_nil(listed.raw_body)
      assert listed.rendered_body
      assert raw_cols == 0
    end
  end

  describe "count_published_posts/0" do
    test "counts only published posts", %{author: author} do
      {:ok, _} =
        Posts.create_post(
          %{
            "title" => "Published",
            "body" => "Body",
            "url_name" => "count-pub",
            "state" => "published"
          },
          author
        )

      {:ok, _} =
        Posts.create_post(
          %{
            "title" => "Draft",
            "body" => "Body",
            "url_name" => "count-draft",
            "state" => "draft"
          },
          author
        )

      assert Posts.count_published_posts() >= 1
    end
  end

  describe "add_comment_to_post/2 board notification" do
    setup %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Midsummer Recap",
            "body" => "Body",
            "url_name" => "midsummer-recap",
            "state" => "published"
          },
          author
        )

      %{post: post}
    end

    test "emails the board a link to the comment", %{
      post: post,
      regular_user: user
    } do
      {:ok, comment} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Loved the photos"},
          user
        )

      link = "/posts/midsummer-recap#comments-#{comment.id}"

      assert_email_sent(fn email ->
        assert Enum.any?(email.to, fn {_name, addr} ->
                 addr == Ysc.EmailConfig.board_email()
               end)

        assert email.subject =~ "Midsummer Recap"
        assert email.html_body =~ link
        assert email.html_body =~ "Loved the photos"
        assert email.html_body =~ user.email
        assert email.reply_to == {"", user.email}
      end)
    end

    test "queues board mail with a stable idempotency key and reply_to", %{
      post: post,
      regular_user: user
    } do
      {:ok, comment} =
        Oban.Testing.with_testing_mode(:manual, fn ->
          Posts.add_comment_to_post(
            %{"post_id" => post.id, "text" => "Idempotent board ping"},
            user
          )
        end)

      jobs = all_enqueued(worker: YscWeb.Workers.EmailNotifier)

      board_job =
        Enum.find(jobs, fn job ->
          job.args["idempotency_key"] ==
            "post_comment_board_notification_#{comment.id}"
        end)

      assert board_job
      assert board_job.args["recipient"] == Ysc.EmailConfig.board_email()
      assert board_job.args["reply_to"] == user.email
      assert board_job.args["template"] == "post_comment_board_notification"
    end

    test "does not email the board when the comment is rejected", %{
      post: post,
      regular_user: user
    } do
      assert {:error, %Ecto.Changeset{}} =
               Posts.add_comment_to_post(
                 %{"post_id" => post.id, "text" => ""},
                 user
               )

      assert_no_email_sent()
    end
  end

  defp drain_emails(acc \\ []) do
    receive do
      {:email, email} -> drain_emails([email | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp sent_to?(email, address),
    do: Enum.any?(email.to, fn {_name, addr} -> addr == address end)

  describe "add_comment_to_post/2 reply notification" do
    setup %{author: author, regular_user: commenter} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Midsummer Recap",
            "body" => "Body",
            "url_name" => "midsummer-recap-reply",
            "state" => "published"
          },
          author
        )

      {:ok, root} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "First!"},
          commenter
        )

      drain_emails()
      %{post: post, root: root, commenter: commenter}
    end

    test "emails the owner of the root comment a link to the reply", %{
      post: post,
      root: root,
      commenter: commenter
    } do
      replier = user_fixture()

      {:ok, reply} =
        Posts.add_comment_to_post(
          %{
            "post_id" => post.id,
            "text" => "Welcome!",
            "comment_id" => root.id
          },
          replier
        )

      emails = drain_emails()
      assert length(emails) == 2

      email = Enum.find(emails, &sent_to?(&1, commenter.email))
      assert email.subject =~ "reply to your comment"
      assert email.html_body =~ "#comments-#{reply.id}"
      assert email.html_body =~ "Welcome!"
      assert Enum.any?(emails, &sent_to?(&1, Ysc.EmailConfig.board_email()))
    end

    test "reply-author preload omits hashed_password", %{
      post: post,
      root: root
    } do
      replier = user_fixture()

      {_reply, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Posts.add_comment_to_post(
              %{
                "post_id" => post.id,
                "text" => "Welcome slim!",
                "comment_id" => root.id
              },
              replier
            )
          end,
          pattern: ~r/hashed_password/i,
          caller_pids: [self()]
        )

      assert fat_cols == 0
    end

    test "does not email someone who replies to themselves", %{
      post: post,
      root: root,
      commenter: commenter
    } do
      {:ok, _} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Also me", "comment_id" => root.id},
          commenter
        )

      refute Enum.any?(drain_emails(), &sent_to?(&1, commenter.email))
    end

    test "walks up a reply-to-reply so the root author is notified, not the intermediate",
         %{
           post: post,
           root: root,
           commenter: commenter
         } do
      intermediate = user_fixture()
      nested_replier = user_fixture()

      {:ok, reply} =
        Posts.add_comment_to_post(
          %{
            "post_id" => post.id,
            "text" => "Middle",
            "comment_id" => root.id
          },
          intermediate
        )

      drain_emails()

      {:ok, nested} =
        Posts.add_comment_to_post(
          %{
            "post_id" => post.id,
            "text" => "Nested walk-up",
            "comment_id" => reply.id
          },
          nested_replier
        )

      emails = drain_emails()

      email = Enum.find(emails, &sent_to?(&1, commenter.email))
      assert email.subject =~ "reply to your comment"
      assert email.html_body =~ "#comments-#{nested.id}"
      assert email.html_body =~ "Nested walk-up"

      refute Enum.any?(emails, &sent_to?(&1, intermediate.email))
      assert Enum.any?(emails, &sent_to?(&1, Ysc.EmailConfig.board_email()))
    end

    test "ignores a comment_id from another article", %{
      author: author,
      root: root
    } do
      {:ok, other_post} =
        Posts.create_post(
          %{
            "title" => "Other",
            "body" => "Body",
            "url_name" => "other-article",
            "state" => "published"
          },
          author
        )

      {:ok, _} =
        Posts.add_comment_to_post(
          %{
            "post_id" => other_post.id,
            "text" => "Cross-post",
            "comment_id" => root.id
          },
          user_fixture()
        )

      refute Enum.any?(drain_emails(), &(&1.subject =~ "reply to your comment"))
    end
  end

  describe "add_comment_to_post/2" do
    test "adds a comment to a post", %{author: author, regular_user: user} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "comment-test",
            "state" => "published"
          },
          author
        )

      params = %{"post_id" => post.id, "text" => "Great post!"}

      assert {:ok, %Comment{} = comment} =
               Posts.add_comment_to_post(params, user)

      assert comment.text == "Great post!"
      assert comment.user_id == user.id
      assert comment.post_id == post.id
    end

    test "returns :post_not_commentable for draft posts", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{"title" => "Test", "body" => "Body", "url_name" => "comment-draft"},
          author
        )

      assert {:error, :post_not_commentable} =
               Posts.add_comment_to_post(
                 %{"post_id" => post.id, "text" => "Nope"},
                 user
               )
    end

    test "increments comment count on post", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "comment-count-test",
            "state" => "published"
          },
          author
        )

      # comment_count starts as nil or 0
      assert post.comment_count in [nil, 0]

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Comment 1"},
        user
      )

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Comment 2"},
        user
      )

      updated = Posts.get_post!(post.id)
      assert updated.comment_count == 2
    end

    test "returns error changeset when comment is invalid", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "comment-invalid",
            "state" => "published"
          },
          author
        )

      assert {:error, %Ecto.Changeset{}} =
               Posts.add_comment_to_post(
                 %{"post_id" => post.id, "text" => ""},
                 user
               )
    end
  end

  describe "get_comments_for_post/2" do
    test "returns comments for a post", %{author: author, regular_user: user} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "list-comments",
            "state" => "published"
          },
          author
        )

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Comment 1"},
        user
      )

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Comment 2"},
        user
      )

      comments = Posts.get_comments_for_post(post.id)
      assert length(comments) == 2
    end

    test "preloads associations when requested", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "list-comments-pre",
            "state" => "published"
          },
          author
        )

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Comment 1"},
        user
      )

      [c] = Posts.get_comments_for_post(post.id, [:author])
      assert c.text == "Comment 1"
      assert Ecto.assoc_loaded?(c.author)
    end

    test "author preload omits hashed_password and still loads display fields",
         %{
           author: author,
           regular_user: user
         } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "list-comments-slim-#{System.unique_integer()}",
            "state" => "published"
          },
          author
        )

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Slim author"},
        user
      )

      {comments, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Posts.get_comments_for_post(post.id, author: :current_avatar)
          end,
          pattern: ~r/hashed_password|board_bio|upload_data/i,
          caller_pids: [self()]
        )

      [comment] = comments
      assert comment.author.email == user.email
      assert comment.author.first_name == user.first_name

      assert comment.author.most_connected_country ==
               user.most_connected_country

      assert is_nil(comment.author.hashed_password)
      assert Ecto.assoc_loaded?(comment.author.current_avatar)
      assert fat_cols == 0
    end
  end

  describe "sort_comments_for_render/1" do
    test "sorts top-level comments with replies" do
      # Create mock comments
      parent = %Comment{id: "1", comment_id: nil, text: "Parent"}
      reply = %Comment{id: "2", comment_id: "1", text: "Reply"}

      sorted = Posts.sort_comments_for_render([parent, reply])

      # Parent should come first, followed by reply
      assert length(sorted) == 2
    end

    test "orders reply before parent when reply appears first in input" do
      parent = %Comment{id: "p1", comment_id: nil, text: "Parent"}
      reply = %Comment{id: "r1", comment_id: "p1", text: "Reply"}

      sorted = Posts.sort_comments_for_render([reply, parent])
      assert Enum.map(sorted, & &1.id) == ["p1", "r1"]
    end
  end

  describe "count_posts_with_url_name/1" do
    test "counts posts with matching url_name", %{author: author} do
      {:ok, _} =
        Posts.create_post(
          %{"title" => "Test", "body" => "Body", "url_name" => "slug-count"},
          author
        )

      {:ok, _} =
        Posts.create_post(
          %{
            "title" => "Test 2",
            "body" => "Body",
            "url_name" => "slug-count-2"
          },
          author
        )

      count = Posts.count_posts_with_url_name("slug-count")
      assert count >= 2
    end
  end

  describe "get_featured_post/0" do
    test "returns featured published post", %{author: author} do
      {:ok, featured} =
        Posts.create_post(
          %{
            "title" => "Featured",
            "body" => "Body",
            "url_name" => "featured-post",
            "state" => "published",
            "featured_post" => true,
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      result = Posts.get_featured_post()
      assert result.id == featured.id
      assert result.featured_post == true
    end

    test "returns nil when no featured post exists" do
      assert Posts.get_featured_post() == nil
    end
  end

  describe "get_featured_post_for_listing/0" do
    test "struct-selects card fields and skips author secrets", %{
      author: author
    } do
      {:ok, featured} =
        Posts.create_post(
          %{
            "title" => "Featured listing",
            "body" => "<p>Pinned story.</p>",
            "url_name" => "featured-listing-post",
            "state" => "published",
            "featured_post" => true,
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      {result, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Posts.get_featured_post_for_listing() end,
          pattern: ~r/hashed_password|board_bio|upload_data/i,
          caller_pids: [self()]
        )

      assert result.id == featured.id
      assert result.author.id == author.id
      assert is_nil(result.author.hashed_password)
      assert Ecto.assoc_loaded?(result.author.current_avatar)
      assert Ecto.assoc_loaded?(result.featured_image)
      assert fat_cols == 0
    end
  end

  describe "list_recent_published_posts_for_feed/1" do
    test "keeps rendered_body and author names without cover or secrets", %{
      author: author
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Feed post",
            "preview_text" => "Feed summary",
            "body" => "<p>Feed HTML body.</p>",
            "url_name" => "feed-post-slim",
            "state" => "published",
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      {posts, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Posts.list_recent_published_posts_for_feed(10) end,
          pattern: ~r/hashed_password|board_bio|upload_data/i,
          caller_pids: [self()]
        )

      listed = Enum.find(posts, &(&1.id == post.id))
      assert listed
      assert listed.preview_text == "Feed summary"
      assert listed.updated_at
      assert listed.author.first_name
      assert is_nil(listed.author.hashed_password)
      refute Ecto.assoc_loaded?(listed.featured_image)
      assert fat_cols == 0
    end

    test "omits raw_body from the feed SELECT", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Feed toast",
            "preview_text" => "Feed summary",
            "raw_body" => "<p>Feed HTML body.</p>",
            "url_name" => "feed-toast-#{System.unique_integer([:positive])}",
            "state" => "published",
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      {posts, raw_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Posts.list_recent_published_posts_for_feed(10) end,
          pattern: ~r/raw_body/i,
          caller_pids: [self()]
        )

      listed = Enum.find(posts, &(&1.id == post.id))
      assert listed
      assert is_nil(listed.raw_body)
      assert listed.rendered_body
      assert raw_cols == 0
    end
  end

  describe "list_posts/2" do
    test "returns paginated published posts using keyset cursor", %{
      author: author
    } do
      now = DateTime.utc_now()

      for i <- 1..5 do
        {:ok, _} =
          Posts.create_post(
            %{
              "title" => "Post #{i}",
              "body" => "Body",
              "url_name" => "post-#{i}",
              "state" => "published",
              "featured_post" => false,
              "published_on" =>
                DateTime.truncate(DateTime.add(now, -i, :second), :second)
            },
            author
          )
      end

      # First page: cursor is nil
      page1 = Posts.list_posts(nil, 2)
      assert length(page1) == 2

      # Second page: cursor is the published_on of the last item on page 1
      cursor = List.last(page1).published_on
      page2 = Posts.list_posts(cursor, 2)
      assert length(page2) >= 2

      # Pages must not overlap
      page1_ids = Enum.map(page1, & &1.id)
      page2_ids = Enum.map(page2, & &1.id)
      assert Enum.empty?(page1_ids -- (page1_ids -- page2_ids))
    end
  end

  describe "list_posts_paginated/1" do
    test "returns paginated posts with filters", %{author: author} do
      {:ok, _} =
        Posts.create_post(
          %{
            "title" => "Published",
            "body" => "Body",
            "url_name" => "paginated-1",
            "state" => "published"
          },
          author
        )

      {:ok, _} =
        Posts.create_post(
          %{
            "title" => "Draft",
            "body" => "Body",
            "url_name" => "paginated-2",
            "state" => "draft"
          },
          author
        )

      params = %{limit: 10, offset: 0}
      {:ok, {entries, meta}} = Posts.list_posts_paginated(params)
      # Should return at least the published and draft posts (not deleted)
      assert meta.total_count >= 1
      assert entries != []
    end

    test "filters by search_term using fuzzy search", %{author: author} do
      {:ok, _} =
        Posts.create_post(
          %{
            "title" => "UniqueSearchableTitleXYZ",
            "body" => "Body",
            "url_name" => "search-fuzzy-1",
            "state" => "published"
          },
          author
        )

      params = %{limit: 20, offset: 0}

      {:ok, {entries, _meta}} =
        Posts.list_posts_paginated(params,
          search_term: "UniqueSearchableTitleXYZ"
        )

      assert Enum.any?(entries, &(&1.title == "UniqueSearchableTitleXYZ"))
    end

    test "normalizes a bare search string as opts", %{author: author} do
      {:ok, _} =
        Posts.create_post(
          %{
            "title" => "BareStringSearchToken",
            "body" => "Body",
            "url_name" => "search-bare-1",
            "state" => "published"
          },
          author
        )

      params = %{limit: 20, offset: 0}

      {:ok, {entries, _meta}} =
        Posts.list_posts_paginated(params, "BareStringSearchToken")

      assert Enum.any?(entries, &(&1.title == "BareStringSearchToken"))
    end

    test "list_posts_paginated/2 treats LIKE wildcards in the query literally",
         %{author: author} do
      title = "WildcardPost#{System.unique_integer([:positive])}"

      {:ok, post} =
        Posts.create_post(
          %{
            "title" => title,
            "body" => "Body",
            "url_name" => "wildcard-post-#{System.unique_integer([:positive])}",
            "state" => "published"
          },
          author
        )

      params = %{limit: 50, offset: 0}

      # Without escape_like/1, "%" dumps every admin news list row.
      for wildcard <- ["%", "_", "%%"] do
        {:ok, {entries, _meta}} =
          Posts.list_posts_paginated(params, search_term: wildcard)

        refute Enum.any?(entries, &(&1.id == post.id))
      end

      {:ok, {entries, _meta}} =
        Posts.list_posts_paginated(params, search_term: title)

      assert Enum.any?(entries, &(&1.id == post.id))
    end

    test "applies date_from and date_to when valid ISO dates", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "DateFiltered",
            "body" => "Body",
            "url_name" => "date-filter-1",
            "state" => "published"
          },
          author
        )

      day = DateTime.to_date(post.inserted_at)
      date_from = Date.to_iso8601(Date.add(day, -1))
      date_to = Date.to_iso8601(Date.add(day, 1))

      params = %{limit: 50, offset: 0}

      {:ok, {entries, _meta}} =
        Posts.list_posts_paginated(params,
          date_from: date_from,
          date_to: date_to
        )

      ids = Enum.map(entries, & &1.id)
      assert post.id in ids
    end

    test "ignores invalid date strings for date filters", %{author: author} do
      {:ok, _} =
        Posts.create_post(
          %{
            "title" => "InvalidDateFilter",
            "body" => "Body",
            "url_name" => "date-bad-1",
            "state" => "published"
          },
          author
        )

      params = %{limit: 50, offset: 0}

      assert {:ok, {_entries, _meta}} =
               Posts.list_posts_paginated(params,
                 date_from: "not-a-date",
                 date_to: "also-bad"
               )
    end

    test "returns error when Flop params exceed configured limits" do
      assert {:error, _} = Posts.list_posts_paginated(%{limit: 9999, offset: 0})
    end

    test "omits post body HTML and author secrets on the admin list", %{
      author: author
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Admin list slim",
            "body" => "<p>Should not be selected on the list.</p>",
            "url_name" => "admin-list-slim",
            "state" => "published"
          },
          author
        )

      {result, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Posts.list_posts_paginated(%{limit: 50, offset: 0})
          end,
          pattern: ~r/hashed_password|board_bio|raw_body|rendered_body/i,
          caller_pids: [self()]
        )

      assert {:ok, {entries, _meta}} = result
      listed = Enum.find(entries, &(&1.id == post.id))
      assert listed
      assert listed.title == "Admin list slim"
      assert is_nil(listed.raw_body)
      assert is_nil(listed.rendered_body)
      assert listed.author.first_name
      assert is_nil(listed.author.hashed_password)
      assert fat_cols == 0
    end
  end

  describe "get_latest_comments/1" do
    test "returns latest comments from published posts", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Published Post",
            "body" => "Body",
            "url_name" => "latest-comments",
            "state" => "published",
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Comment 1"},
        user
      )

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Comment 2"},
        user
      )

      comments = Posts.get_latest_comments(5)
      assert length(comments) >= 2
      assert Enum.any?(comments, &(&1.text == "Comment 1"))
    end

    test "omits post raw_body and author hashed_password from the SELECT", %{
      author: author,
      regular_user: user
    } do
      marker = "latest-#{System.unique_integer([:positive])}"

      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Dashboard #{marker}",
            "body" => "Body",
            "url_name" => "latest-comments-slim-#{marker}",
            "state" => "published",
            "published_on" => DateTime.truncate(DateTime.utc_now(), :second)
          },
          author
        )

      Posts.add_comment_to_post(
        %{"post_id" => post.id, "text" => "Discuss #{marker}"},
        user
      )

      {{comments, raw_cols}, password_cols} =
        with_comment_column_counts(fn -> Posts.get_latest_comments(5) end)

      comment = Enum.find(comments, &(&1.text == "Discuss #{marker}"))
      assert comment
      assert comment.post.title == "Dashboard #{marker}"
      assert comment.post.url_name == "latest-comments-slim-#{marker}"
      assert is_nil(comment.post.raw_body)
      refute Ecto.assoc_loaded?(comment.post.author)
      assert comment.author.first_name == user.first_name
      assert comment.author.last_name == user.last_name
      assert is_nil(comment.author.hashed_password)
      assert raw_cols == 0
      assert password_cols == 0
    end
  end

  describe "reply comments" do
    test "adds reply to existing comment", %{author: author, regular_user: user} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "reply-test",
            "state" => "published"
          },
          author
        )

      {:ok, parent_comment} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Parent comment"},
          user
        )

      {:ok, reply} =
        Posts.add_comment_to_post(
          %{
            "post_id" => post.id,
            "text" => "Reply",
            "comment_id" => parent_comment.id
          },
          user
        )

      assert reply.comment_id == parent_comment.id
      assert reply.text == "Reply"
    end

    test "sort_comments_for_render/1 organizes replies under parents", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "sort-test",
            "state" => "published"
          },
          author
        )

      {:ok, parent} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Parent"},
          user
        )

      {:ok, _reply1} =
        Posts.add_comment_to_post(
          %{
            "post_id" => post.id,
            "text" => "Reply 1",
            "comment_id" => parent.id
          },
          user
        )

      {:ok, _reply2} =
        Posts.add_comment_to_post(
          %{
            "post_id" => post.id,
            "text" => "Reply 2",
            "comment_id" => parent.id
          },
          user
        )

      comments = Posts.get_comments_for_post(post.id)
      sorted = Posts.sort_comments_for_render(comments)

      # Parent should be first, followed by its replies
      assert length(sorted) >= 3
      assert Enum.at(sorted, 0).id == parent.id
    end
  end

  describe "get_all_authors/0" do
    test "returns all unique post authors", %{author: author} do
      {:ok, _} =
        Posts.create_post(
          %{"title" => "Post 1", "body" => "Body", "url_name" => "author-1"},
          author
        )

      authors = Posts.get_all_authors()
      assert authors != []
      assert Enum.any?(authors, fn {_name, user_id} -> user_id == author.id end)
    end
  end

  describe "get_post_by_url_name!/1" do
    test "returns post by url_name", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{"title" => "Test", "body" => "Body", "url_name" => "url-name-bang"},
          author
        )

      found = Posts.get_post_by_url_name!("url-name-bang")
      assert found.id == post.id
    end

    test "raises for non-existent url_name" do
      assert_raise Ecto.NoResultsError, fn ->
        Posts.get_post_by_url_name!("nonexistent-slug")
      end
    end
  end

  describe "get_comment!/2" do
    test "returns comment by id", %{author: author, regular_user: user} do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "get-comment",
            "state" => "published"
          },
          author
        )

      {:ok, comment} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Test comment"},
          user
        )

      found = Posts.get_comment!(comment.id)
      assert found.id == comment.id
    end

    test "preloads associations when requested", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "get-comment-pre",
            "state" => "published"
          },
          author
        )

      {:ok, comment} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Test comment"},
          user
        )

      found = Posts.get_comment!(comment.id, [:author, :post])
      assert Ecto.assoc_loaded?(found.author)
      assert Ecto.assoc_loaded?(found.post)
    end

    test "author preload omits hashed_password", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "get-comment-slim-#{System.unique_integer()}",
            "state" => "published"
          },
          author
        )

      {:ok, comment} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Slim get"},
          user
        )

      {found, fat_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn ->
            Posts.get_comment!(comment.id, author: :current_avatar)
          end,
          pattern: ~r/hashed_password|board_bio|upload_data/i,
          caller_pids: [self()]
        )

      assert found.author.email == user.email
      assert is_nil(found.author.hashed_password)
      assert Ecto.assoc_loaded?(found.author.current_avatar)
      assert fat_cols == 0
    end

    test "returns nil for missing comment id" do
      assert Posts.get_comment!(Ecto.ULID.generate()) == nil
    end
  end

  describe "get_insert_index_for_comment/1" do
    test "returns 0 for top-level comment" do
      comment = %Comment{comment_id: nil}
      assert Posts.get_insert_index_for_comment(comment) == 0
    end

    test "returns index for reply comment", %{
      author: author,
      regular_user: user
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Test",
            "body" => "Body",
            "url_name" => "index-test",
            "state" => "published"
          },
          author
        )

      {:ok, parent} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Parent"},
          user
        )

      {:ok, reply} =
        Posts.add_comment_to_post(
          %{"post_id" => post.id, "text" => "Reply", "comment_id" => parent.id},
          user
        )

      index = Posts.get_insert_index_for_comment(reply)
      assert is_integer(index)
      assert index >= 0
    end
  end

  describe "post_topic/1" do
    test "returns topic for post", %{author: author} do
      {:ok, post} =
        Posts.create_post(
          %{"title" => "Test", "body" => "Body", "url_name" => "topic-test"},
          author
        )

      topic = Posts.post_topic(post.id)
      assert is_binary(topic)
    end
  end

  describe "public post page access (#353)" do
    test "get_public_post/1 returns only published posts", %{author: author} do
      {:ok, draft} =
        Posts.create_post(
          %{
            "title" => "Draft",
            "body" => "Body",
            "url_name" => "public-access-draft-#{System.unique_integer()}"
          },
          author
        )

      {:ok, published} =
        Posts.create_post(
          %{
            "title" => "Published",
            "body" => "Body",
            "url_name" => "public-access-published-#{System.unique_integer()}",
            "state" => "published",
            "published_on" => DateTime.utc_now() |> DateTime.truncate(:second)
          },
          author
        )

      assert Posts.get_public_post(draft.id) == nil
      assert %Post{id: id} = Posts.get_public_post(published.id)
      assert id == published.id
    end

    test "get_public_post/1 returns nil for invalid ULID values" do
      assert Posts.get_public_post("images.php") == nil
      assert Posts.get_public_post("invalid-id") == nil
    end

    test "get_post_for_page/2 returns nil for invalid ULID values" do
      admin = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      assert Posts.get_post_for_page("images.php", nil) == nil
      assert Posts.get_post_for_page("invalid-id", nil) == nil
      assert Posts.get_post_for_page("images.php", admin) == nil
      assert Posts.get_post_for_page("invalid-id", admin) == nil
      assert Posts.get_post_for_page("images.php", volunteer) == nil
      assert Posts.get_post_for_page("invalid-id", volunteer) == nil
    end

    test "get_post_for_page/2 hides drafts from members but allows staff preview",
         %{
           author: author,
           regular_user: member
         } do
      {:ok, draft} =
        Posts.create_post(
          %{
            "title" => "Staff preview draft",
            "body" => "Body",
            "url_name" => "staff-preview-draft-#{System.unique_integer()}"
          },
          author
        )

      admin = user_fixture(%{role: :admin})
      volunteer = user_fixture(%{role: :volunteer})

      assert Posts.get_post_for_page(draft.id, member) == nil
      assert Posts.get_post_for_page(draft.id, nil) == nil
      assert %Post{id: id} = Posts.get_post_for_page(draft.id, admin)
      assert id == draft.id
      assert %Post{id: id} = Posts.get_post_for_page(draft.id, volunteer)
      assert id == draft.id
    end

    test "get_post_for_page_by_url_name/2 mirrors id-based access rules", %{
      author: author,
      regular_user: member
    } do
      url_name = "url-name-access-#{System.unique_integer()}"

      {:ok, draft} =
        Posts.create_post(
          %{"title" => "Draft", "body" => "Body", "url_name" => url_name},
          author
        )

      admin = user_fixture(%{role: :admin})

      assert Posts.get_post_for_page_by_url_name(url_name, member) == nil

      assert %Post{id: id} =
               Posts.get_post_for_page_by_url_name(url_name, admin)

      assert id == draft.id
    end
  end

  defp with_comment_column_counts(fun) do
    {result, raw_cols} =
      Ysc.QueryCounter.with_query_counter(fun,
        pattern: ~r/raw_body/i,
        caller_pids: [self()]
      )

    {_result, password_cols} =
      Ysc.QueryCounter.with_query_counter(fun,
        pattern: ~r/hashed_password/i,
        caller_pids: [self()]
      )

    {{result, raw_cols}, password_cols}
  end

  describe "get_post_for_editor!/1" do
    test "loads the post with the associations the editor renders", %{
      author: author
    } do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Editor load",
            "body" => "Body",
            "url_name" => "editor-load-#{System.unique_integer([:positive])}",
            "state" => "draft"
          },
          author
        )

      {loaded, password_cols} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Posts.get_post_for_editor!(post.id) end,
          pattern: ~r/hashed_password|board_bio/i,
          caller_pids: [self()]
        )

      assert loaded.id == post.id
      assert Ecto.assoc_loaded?(loaded.featured_image)
      assert Ecto.assoc_loaded?(loaded.author)
      assert Ecto.assoc_loaded?(loaded.updated_by)
      assert loaded.author.id == author.id
      assert loaded.author.first_name == author.first_name
      assert loaded.author.board_position == author.board_position
      assert is_nil(loaded.author.hashed_password)
      assert is_nil(loaded.author.board_bio)
      assert is_nil(loaded.updated_by.hashed_password)
      assert password_cols == 0
    end

    test "raises for a post that does not exist or an id that is not a ULID" do
      assert_raise Ecto.NoResultsError, fn ->
        Posts.get_post_for_editor!(Ecto.ULID.generate())
      end

      assert_raise Ecto.NoResultsError, fn ->
        Posts.get_post_for_editor!("not-a-ulid")
      end
    end
  end

  describe "admin dashboard counts" do
    defp create_post_in_state(author, state, tag) do
      {:ok, post} =
        Posts.create_post(
          %{
            "title" => "Dash #{tag}",
            "body" => "Body",
            "url_name" => "dash-#{tag}-#{System.unique_integer([:positive])}",
            "state" => state
          },
          author
        )

      post
    end

    test "count_draft_posts/0 counts drafts and ignores published posts", %{
      author: author
    } do
      before = Posts.count_draft_posts()

      create_post_in_state(author, "draft", "d1")
      create_post_in_state(author, "draft", "d2")
      create_post_in_state(author, "published", "p1")

      assert Posts.count_draft_posts() == before + 2
    end

    test "count_posts_with_publish_date/0 counts posts that have a publish date",
         %{author: author} do
      before = Posts.count_posts_with_publish_date()

      draft = create_post_in_state(author, "draft", "nodate")
      assert is_nil(Ysc.Repo.reload!(draft).published_on)
      assert Posts.count_posts_with_publish_date() == before

      dated = create_post_in_state(author, "draft", "dated")

      dated
      |> Ecto.Changeset.change(
        published_on: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Ysc.Repo.update!()

      assert Posts.count_posts_with_publish_date() == before + 1
    end

    test "post_stats/0 is one FILTER count of with_publish_date and drafts", %{
      author: author
    } do
      {dated_before, drafts_before} = Posts.post_stats()
      published_on = DateTime.utc_now() |> DateTime.truncate(:second)

      create_post_in_state(author, "draft", "stats-draft")

      published = create_post_in_state(author, "published", "stats-published")

      published
      |> Ecto.Changeset.change(published_on: published_on)
      |> Ysc.Repo.update!()

      dated_draft = create_post_in_state(author, "draft", "stats-dated-draft")

      dated_draft
      |> Ecto.Changeset.change(published_on: published_on)
      |> Ysc.Repo.update!()

      {{dated_count, drafts_count}, counts} =
        Ysc.QueryCounter.with_query_counter(
          fn -> Posts.post_stats() end,
          patterns: [
            posts: ~r/FROM "posts"/i,
            filter: ~r/FILTER \(WHERE/i
          ],
          caller_pids: [self()]
        )

      # Dated tile: published + dated draft. Draft tile: undated draft +
      # dated draft. `create_post/2` does not set `published_on` for
      # `:published` on its own.
      assert dated_count == dated_before + 2
      assert drafts_count == drafts_before + 2
      assert counts.posts == 1
      assert counts.filter == 1
    end

    test "ci_query_explain_post_stats_query/0 returns a query" do
      assert %Ecto.Query{} = Posts.ci_query_explain_post_stats_query()
    end

    test "ci_query_explain_post_for_editor_query/0 returns a query" do
      assert %Ecto.Query{} = Posts.ci_query_explain_post_for_editor_query()
    end
  end
end
