defmodule Ysc.MediaTest do
  @moduledoc """
  Tests for Ysc.Media context module.
  """
  use Ysc.DataCase, async: true

  alias Ysc.Media
  alias Ysc.Media.Image
  import Ysc.AccountsFixtures

  setup do
    user = user_fixture()
    %{user: user}
  end

  describe "year_utc_range/1" do
    test "returns inclusive UTC bounds for a calendar year" do
      {start_dt, end_dt} = Media.year_utc_range(2026)

      assert start_dt == ~U[2026-01-01 00:00:00Z]
      assert end_dt == ~U[2026-12-31 23:59:59Z]
    end
  end

  describe "list_images/0" do
    test "returns all images" do
      {:ok, images} = Media.list_images()
      assert is_list(images)
    end
  end

  describe "get_available_years/0" do
    test "returns list of years" do
      years = Media.get_available_years()
      assert is_list(years)
      assert Enum.all?(years, &is_integer/1)
    end
  end

  describe "total_image_count_from_timeline/1" do
    test "sums per-year counts" do
      timeline = [
        %{year: 2026, count: 3},
        %{year: 2025, count: 7}
      ]

      assert Media.total_image_count_from_timeline(timeline) == 10
      assert Media.total_image_count_from_timeline([]) == 0
    end
  end

  describe "Image.display_path/1" do
    test "returns nil for nil image" do
      assert Image.display_path(nil) == nil
    end

    test "prefers optimized path when both are set" do
      image = %Image{
        raw_image_path: "/media/raw.jpg",
        optimized_image_path: "/media/optimized.webp"
      }

      assert Image.display_path(image) == "/media/optimized.webp"
    end

    test "falls back to raw path when optimized is nil" do
      image = %Image{
        raw_image_path: "/media/raw.jpg",
        optimized_image_path: nil
      }

      assert Image.display_path(image) == "/media/raw.jpg"
    end

    test "works with map-like image assigns" do
      image = %{
        raw_image_path: "/media/raw.jpg",
        optimized_image_path: "/media/opt.webp"
      }

      assert Image.display_path(image) == "/media/opt.webp"
    end
  end

  describe "fetch_image/1" do
    test "returns image when found" do
      # Create an image
      user = user_fixture()

      {:ok, image} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/image.jpg",
          processing_state: :unprocessed
        }
        |> Repo.insert()

      found = Media.fetch_image(image.id)
      assert found.id == image.id
    end

    test "returns nil when not found" do
      assert Media.fetch_image(Ecto.ULID.generate()) == nil
    end
  end

  describe "list_unprocessed_images/0" do
    test "returns images in unprocessed or processing state" do
      images = Media.list_unprocessed_images()
      assert is_list(images)
    end
  end

  describe "set_image_processing_state/2" do
    test "updates image processing state", %{user: user} do
      {:ok, image} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/image.jpg",
          processing_state: :unprocessed
        }
        |> Repo.insert()

      assert {:ok, updated} =
               Media.set_image_processing_state(image, :processing)

      assert updated.processing_state == :processing
    end
  end

  describe "get_image!/1" do
    test "returns image by id", %{user: user} do
      {:ok, image} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/image.jpg",
          processing_state: :unprocessed
        }
        |> Repo.insert()

      found = Media.get_image!(image.id)
      assert found.id == image.id
    end

    test "raises for non-existent image" do
      assert_raise Ecto.NoResultsError, fn ->
        Media.get_image!(Ecto.ULID.generate())
      end
    end
  end

  describe "get_timeline_indices/0" do
    test "returns timeline indices with year and count" do
      indices = Media.get_timeline_indices()
      assert is_list(indices)

      assert Enum.all?(indices, fn idx ->
               Map.has_key?(idx, :year) && Map.has_key?(idx, :count)
             end)
    end
  end

  describe "list_images_cursor/1" do
    test "returns images with cursor pagination" do
      images = Media.list_images_cursor(limit: 10)
      assert is_list(images)
      assert length(images) <= 10
    end

    test "filters by before_date" do
      before_date = DateTime.utc_now()
      images = Media.list_images_cursor(before_date: before_date, limit: 10)
      assert is_list(images)
    end

    test "filters by start_at_year" do
      current_year = Date.utc_today().year
      images = Media.list_images_cursor(start_at_year: current_year, limit: 10)
      assert is_list(images)

      assert Enum.all?(images, fn image ->
               image.inserted_at.year == current_year
             end)
    end

    test "limit 0 returns empty list" do
      assert Media.list_images_cursor(limit: 0) == []
    end

    test "year pagination keeps results within the selected year", %{user: user} do
      year = 2020
      other_year = 2019

      {:ok, in_year} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/in-year.jpg",
          processing_state: :unprocessed,
          inserted_at: ~U[2020-06-15 12:00:00Z],
          updated_at: ~U[2020-06-15 12:00:00Z]
        }
        |> Repo.insert()

      {:ok, older} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/older.jpg",
          processing_state: :unprocessed,
          inserted_at: ~U[2019-06-15 12:00:00Z],
          updated_at: ~U[2019-06-15 12:00:00Z]
        }
        |> Repo.insert()

      page1 =
        Media.list_images_cursor(
          start_at_year: year,
          limit: 10,
          search: "in-year"
        )

      assert Enum.any?(page1, &(&1.id == in_year.id))
      refute Enum.any?(page1, &(&1.id == older.id))

      cursor = List.last(page1).inserted_at

      page2 =
        Media.list_images_cursor(
          start_at_year: year,
          before_date: cursor,
          limit: 10,
          search: "in-year"
        )

      refute Enum.any?(page2, &(&1.id == older.id))
      refute Enum.any?(page2, &(&1.inserted_at.year == other_year))
    end

    test "filters by search on title", %{user: user} do
      {:ok, _img} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/a.jpg",
          processing_state: :unprocessed,
          title: "Sunset at beach"
        }
        |> Repo.insert()

      {:ok, _img} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/b.jpg",
          processing_state: :unprocessed,
          title: "Mountain view"
        }
        |> Repo.insert()

      results = Media.list_images_cursor(search: "sunset", limit: 50)
      assert results != []

      assert Enum.all?(
               results,
               &String.contains?(String.downcase(&1.title || ""), "sunset")
             )
    end

    test "filters by search on alt_text", %{user: user} do
      {:ok, _img} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/c.jpg",
          processing_state: :unprocessed,
          alt_text: "A golden retriever playing"
        }
        |> Repo.insert()

      results = Media.list_images_cursor(search: "golden", limit: 50)
      assert results != []
    end

    test "filters by search on basename of raw_image_path when title and alt omit the term",
         %{user: user} do
      token = "PathOnlySearchToken#{System.unique_integer([:positive])}"

      {:ok, matching} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://cdn.example.com/2024/#{token}_photo.webp",
          processing_state: :unprocessed,
          title: "Holiday snap",
          alt_text: "Friends"
        }
        |> Repo.insert()

      {:ok, other} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://cdn.example.com/2024/ordinary_name.jpg",
          processing_state: :unprocessed,
          title: "Different subject",
          alt_text: "Nature"
        }
        |> Repo.insert()

      results = Media.list_images_cursor(search: token, limit: 50)
      ids = Enum.map(results, & &1.id)

      assert matching.id in ids
      refute other.id in ids
    end

    test "search returns empty list for non-matching term" do
      results =
        Media.list_images_cursor(search: "zzz_nonexistent_xyz", limit: 50)

      assert results == []
    end

    test "treats LIKE wildcards in the search literally", %{user: user} do
      {:ok, img} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/wildcard.jpg",
          processing_state: :unprocessed,
          title: "Ordinary Beach Photo"
        }
        |> Repo.insert()

      # Without escape_like/1, "%" dumps every media-library image.
      for wildcard <- ["%", "_", "%%"] do
        results = Media.list_images_cursor(search: wildcard, limit: 50)
        refute Enum.any?(results, &(&1.id == img.id))
      end

      results = Media.list_images_cursor(search: "Ordinary Beach", limit: 50)
      assert Enum.any?(results, &(&1.id == img.id))
    end

    test "search with empty string returns all images" do
      all = Media.list_images_cursor(limit: 50)
      with_empty_search = Media.list_images_cursor(search: "", limit: 50)
      assert length(all) == length(with_empty_search)
    end

    test "second page items are strictly before the cursor", %{user: user} do
      now = DateTime.utc_now()

      for i <- 1..4 do
        {:ok, _} =
          %Image{
            user_id: user.id,
            raw_image_path: "https://example.com/cursor-#{i}.jpg",
            processing_state: :unprocessed,
            inserted_at:
              DateTime.truncate(DateTime.add(now, -i * 60, :second), :second),
            updated_at:
              DateTime.truncate(DateTime.add(now, -i * 60, :second), :second)
          }
          |> Repo.insert()
      end

      page1 = Media.list_images_cursor(limit: 2)
      assert length(page1) == 2

      cursor_image = List.last(page1)

      page2 =
        Media.list_images_cursor(
          limit: 2,
          before_date: cursor_image.inserted_at,
          before_id: cursor_image.id
        )

      assert Enum.all?(page2, fn img ->
               DateTime.compare(img.inserted_at, cursor_image.inserted_at) ==
                 :lt or
                 (DateTime.compare(img.inserted_at, cursor_image.inserted_at) ==
                    :eq and
                    img.id < cursor_image.id)
             end)
    end

    test "paginates through images that share the same inserted_at", %{
      user: user
    } do
      shared_time = ~U[2024-06-01 12:00:00Z]

      images =
        for i <- 1..5 do
          {:ok, image} =
            %Image{
              user_id: user.id,
              raw_image_path: "https://example.com/shared-ts-#{i}.jpg",
              processing_state: :unprocessed,
              inserted_at: shared_time,
              updated_at: shared_time
            }
            |> Repo.insert()

          image
        end

      page1 = Media.list_images_cursor(limit: 2)
      assert length(page1) == 2

      cursor_image = List.last(page1)
      page2_ids = images |> Enum.map(& &1.id) |> MapSet.new()

      page2 =
        Media.list_images_cursor(
          limit: 10,
          before_date: cursor_image.inserted_at,
          before_id: cursor_image.id
        )

      assert length(page2) == 3
      refute cursor_image.id in Enum.map(page2, & &1.id)
      assert Enum.all?(page2, &MapSet.member?(page2_ids, &1.id))
    end

    test "paginates across years when browsing the full timeline", %{user: user} do
      {:ok, recent} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/recent.jpg",
          processing_state: :unprocessed,
          inserted_at: ~U[2026-03-01 12:00:00Z],
          updated_at: ~U[2026-03-01 12:00:00Z]
        }
        |> Repo.insert()

      {:ok, older} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/older.jpg",
          processing_state: :unprocessed,
          inserted_at: ~U[2020-03-01 12:00:00Z],
          updated_at: ~U[2020-03-01 12:00:00Z]
        }
        |> Repo.insert()

      page1 = Media.list_images_cursor(limit: 1, search: "recent")
      assert Enum.map(page1, & &1.id) == [recent.id]

      page2 =
        Media.list_images_cursor(
          limit: 10,
          before_date: recent.inserted_at,
          before_id: recent.id,
          search: "older"
        )

      assert Enum.map(page2, & &1.id) == [older.id]
    end
  end

  describe "list_images_grouped_by_year/1" do
    test "returns images grouped by year" do
      grouped = Media.list_images_grouped_by_year()
      assert is_map(grouped)
    end

    test "filters by year when provided" do
      current_year = Date.utc_today().year
      grouped = Media.list_images_grouped_by_year(current_year)
      assert is_map(grouped)
    end
  end

  describe "count_images/0" do
    test "returns total image count" do
      count = Media.count_images()
      assert is_integer(count)
      assert count >= 0
    end
  end

  describe "list_images_per_year/0" do
    test "returns images per year" do
      result = Media.list_images_per_year()
      # Function returns a map with year as keys and lists of images as values
      assert is_map(result)
    end
  end

  describe "add_new_image/2, update_image/3, delete_image/2" do
    test "admin can create, update, and delete an image" do
      admin = user_fixture(%{role: "admin"})

      assert {:ok, image} =
               Media.add_new_image(
                 %{
                   raw_image_path: "https://example.com/new.jpg",
                   title: "Original title"
                 },
                 admin
               )

      assert {:ok, updated} =
               Media.update_image(image, %{title: "Updated title"}, admin)

      assert updated.title == "Updated title"

      assert {:ok, _} = Media.delete_image(updated, admin)
      assert Media.fetch_image(updated.id) == nil
    end

    test "volunteer can create, update, and delete an image" do
      volunteer = user_fixture(%{role: "volunteer"})

      assert {:ok, image} =
               Media.add_new_image(
                 %{raw_image_path: "https://example.com/volunteer.jpg"},
                 volunteer
               )

      assert {:ok, updated} =
               Media.update_image(image, %{title: "Volunteer title"}, volunteer)

      assert updated.title == "Volunteer title"

      assert {:ok, _} = Media.delete_image(updated, volunteer)
      assert Media.fetch_image(updated.id) == nil
    end

    test "member cannot update or delete an image", %{user: user} do
      admin = user_fixture(%{role: "admin"})

      {:ok, image} =
        Media.add_new_image(
          %{raw_image_path: "https://example.com/protected.jpg"},
          admin
        )

      assert {:error, _} = Media.update_image(image, %{title: "Nope"}, user)
      assert {:error, _} = Media.delete_image(image, user)
      assert Media.fetch_image(image.id)
    end

    test "member cannot create an image", %{user: user} do
      assert {:error, _} =
               Media.add_new_image(
                 %{
                   raw_image_path: "https://example.com/denied.jpg"
                 },
                 user
               )
    end
  end

  describe "compute_file_hash/1" do
    defp tmp_path(content) do
      path = "/tmp/media_hash_test_#{System.unique_integer([:positive])}"
      File.write!(path, content)
      on_exit(fn -> File.rm(path) end)
      path
    end

    test "returns a 64-character lowercase hex string" do
      hash = Media.compute_file_hash(tmp_path("hello"))
      assert String.length(hash) == 64
      assert hash =~ ~r/^[0-9a-f]{64}$/
    end

    test "same file content produces the same hash" do
      assert Media.compute_file_hash(tmp_path("deterministic")) ==
               Media.compute_file_hash(tmp_path("deterministic"))
    end

    test "different file content produces different hashes" do
      refute Media.compute_file_hash(tmp_path("content_a")) ==
               Media.compute_file_hash(tmp_path("content_b"))
    end

    test "matches the expected SHA-256 of the file content" do
      content = "known content for hashing"
      expected = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
      assert Media.compute_file_hash(tmp_path(content)) == expected
    end

    test "works correctly on binary file content" do
      content = :crypto.strong_rand_bytes(4096)
      expected = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
      assert Media.compute_file_hash(tmp_path(content)) == expected
    end
  end

  describe "find_image_by_content_hash/1" do
    test "returns nil when no image has the given hash" do
      assert Media.find_image_by_content_hash("hashnotinthisdatabase") == nil
    end

    test "returns the image matching the given hash", %{user: user} do
      {:ok, image} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/img.jpg",
          processing_state: :unprocessed,
          content_hash: "deadbeef01234567890a"
        }
        |> Repo.insert()

      found = Media.find_image_by_content_hash("deadbeef01234567890a")
      assert found.id == image.id
    end

    test "does not return an image with a different hash", %{user: user} do
      {:ok, _image} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/other.jpg",
          processing_state: :unprocessed,
          content_hash: "aaaaaaaabbbbbbbb"
        }
        |> Repo.insert()

      assert Media.find_image_by_content_hash("ccccccccdddddddd") == nil
    end
  end

  describe "set_content_hash/2" do
    test "persists the content hash on the image record", %{user: user} do
      {:ok, image} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/img.jpg",
          processing_state: :unprocessed
        }
        |> Repo.insert()

      assert {:ok, updated} = Media.set_content_hash(image, "myhash123")
      assert updated.content_hash == "myhash123"
      assert Media.fetch_image(image.id).content_hash == "myhash123"
    end

    test "overwrites an existing hash", %{user: user} do
      {:ok, image} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/img.jpg",
          processing_state: :unprocessed,
          content_hash: "oldhash"
        }
        |> Repo.insert()

      assert {:ok, _} = Media.set_content_hash(image, "newhash")
      assert Media.fetch_image(image.id).content_hash == "newhash"
    end

    test "returns error when another image already owns the content hash", %{
      user: user
    } do
      hash = "duphash#{System.unique_integer([:positive])}"

      {:ok, _winner} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/winner.jpg",
          processing_state: :unprocessed,
          content_hash: hash
        }
        |> Repo.insert()

      {:ok, loser} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/loser.jpg",
          processing_state: :unprocessed
        }
        |> Repo.insert()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Media.set_content_hash(loser, hash)

      assert %{content_hash: _} = errors_on(changeset)
    end
  end

  describe "reuse_existing_processed_image/2" do
    test "copies all processed fields from source to target", %{user: user} do
      {:ok, source} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/source.jpg",
          optimized_image_path: "https://cdn.example.com/source_opt.webp",
          thumbnail_path: "https://cdn.example.com/source_thumb.webp",
          blur_hash: "L6Pj0^jE.AyX_3t7",
          width: 1920,
          height: 1080,
          processing_state: :completed,
          content_hash: "sourcehash999"
        }
        |> Repo.insert()

      {:ok, target} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/duplicate.jpg",
          processing_state: :unprocessed
        }
        |> Repo.insert()

      result = Media.reuse_existing_processed_image(target, source)

      assert result.processing_state == :completed
      assert result.optimized_image_path == source.optimized_image_path
      assert result.thumbnail_path == source.thumbnail_path
      assert result.blur_hash == source.blur_hash
      assert result.width == source.width
      assert result.height == source.height
      # content_hash is NOT copied — only one record can own a given hash
      assert result.content_hash == nil
    end

    test "persisted record reflects the reused values", %{user: user} do
      {:ok, source} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/source.jpg",
          optimized_image_path: "https://cdn.example.com/opt.webp",
          thumbnail_path: "https://cdn.example.com/thumb.webp",
          blur_hash: "L6Pj0^jE",
          width: 800,
          height: 600,
          processing_state: :completed,
          content_hash: "persistedhash"
        }
        |> Repo.insert()

      {:ok, target} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/dup.jpg",
          processing_state: :unprocessed
        }
        |> Repo.insert()

      Media.reuse_existing_processed_image(target, source)

      reloaded = Media.fetch_image(target.id)
      assert reloaded.processing_state == :completed
      assert reloaded.optimized_image_path == source.optimized_image_path
      assert reloaded.thumbnail_path == source.thumbnail_path
      assert reloaded.content_hash == nil
    end
  end

  describe "content_hash uniqueness constraint" do
    test "rejects two images with the same content_hash", %{user: user} do
      {:ok, _} =
        %Media.Image{user_id: user.id}
        |> Media.Image.add_image_changeset(%{
          raw_image_path: "https://example.com/a.jpg",
          content_hash: "uniquehash_xyz"
        })
        |> Repo.insert()

      assert {:error, changeset} =
               %Media.Image{user_id: user.id}
               |> Media.Image.add_image_changeset(%{
                 raw_image_path: "https://example.com/b.jpg",
                 content_hash: "uniquehash_xyz"
               })
               |> Repo.insert()

      assert {:content_hash, _} =
               List.keyfind(changeset.errors, :content_hash, 0)
    end

    test "allows two images with nil content_hash", %{user: user} do
      {:ok, _} =
        %Media.Image{
          user_id: user.id,
          raw_image_path: "https://example.com/a.jpg",
          processing_state: :unprocessed
        }
        |> Repo.insert()

      assert {:ok, _} =
               %Media.Image{
                 user_id: user.id,
                 raw_image_path: "https://example.com/b.jpg",
                 processing_state: :unprocessed
               }
               |> Repo.insert()
    end
  end

  describe "update_processed_image/2" do
    test "updates image processing fields", %{user: user} do
      {:ok, image} =
        %Image{
          user_id: user.id,
          raw_image_path: "https://example.com/raw.jpg",
          processing_state: :processing
        }
        |> Repo.insert()

      updated =
        Media.update_processed_image(image, %{
          optimized_image_path: "https://cdn.example.com/opt.jpg",
          thumbnail_path: "https://cdn.example.com/thumb.jpg",
          blur_hash: "LEHV6nWB2yk8pyo0adR*.7kCMdnj",
          width: 800,
          height: 600,
          processing_state: "completed"
        })

      assert updated.optimized_image_path =~ "opt.jpg"
      assert updated.thumbnail_path =~ "thumb.jpg"
      assert updated.width == 800
      assert updated.height == 600
      assert updated.processing_state == :completed
    end
  end

  describe "public_image_storage_key/1" do
    test "uses a unique prefix so the same filename cannot collide" do
      first = Media.public_image_storage_key("club-logo.png")
      second = Media.public_image_storage_key("club-logo.png")

      assert first != second
      assert first =~ ~r{^public/[^/]+/club-logo\.png$}
      assert second =~ ~r{^public/[^/]+/club-logo\.png$}
      refute first == "public/club-logo.png"
    end

    test "keeps only the basename so client path segments cannot choose a prefix" do
      key = Media.public_image_storage_key("../../existing/club-logo.png")

      assert key =~ ~r{^public/[^/]+/club-logo\.png$}
      refute key =~ "existing"
      refute key =~ ".."
    end
  end

  describe "image_content_type_from_filename/1" do
    test "maps allowed image extensions" do
      assert Media.image_content_type_from_filename("photo.JPG") == "image/jpeg"

      assert Media.image_content_type_from_filename("photo.jpeg") ==
               "image/jpeg"

      assert Media.image_content_type_from_filename("photo.png") == "image/png"
      assert Media.image_content_type_from_filename("photo.gif") == "image/gif"

      assert Media.image_content_type_from_filename("photo.webp") ==
               "image/webp"
    end

    test "does not trust a spoofed HTML extension as an image type" do
      assert Media.image_content_type_from_filename("payload.html") ==
               "application/octet-stream"
    end
  end

  describe "preload_uploader/1" do
    test "loads the user who uploaded the image" do
      image = Ysc.TestDataFactory.create_test_image()

      loaded = image.id |> Media.fetch_image() |> Media.preload_uploader()

      assert Ecto.assoc_loaded?(loaded.uploader)
      assert loaded.uploader.id == image.user_id
    end

    test "passes a missing image through as nil" do
      assert Media.fetch_image(Ecto.ULID.generate()) |> Media.preload_uploader() ==
               nil
    end
  end
end
