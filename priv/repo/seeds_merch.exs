# Seeds the merch shop catalog for local development.
#
#     mix run priv/repo/seeds_merch.exs
#
# Without a PRINTFUL_API_TOKEN, dev uses the built-in fake Printful
# (Ysc.Printful.DemoClient), so this works with no account. With a token it
# syncs your real Printful test store instead.
#
# Product images are copied into the media library. The demo catalog's photos
# are this app's own static files, so they're read from priv/static and no web
# server needs to be running.

alias Ysc.Accounts.User
alias Ysc.Merch
alias Ysc.Repo

admin = Repo.get_by(User, email: "admin@ysc.org")

if is_nil(admin) do
  IO.puts(
    "No admin@ysc.org user found. Run `mix run priv/repo/seeds.exs` first."
  )
else
  demo? = Ysc.Printful.demo_mode?()

  if demo? do
    static = Plug.Static.init(at: "/", from: {:ysc, "priv/static"})

    serve_static = fn conn ->
      case Plug.Static.call(conn, static) do
        %{halted: true} = conn -> conn
        conn -> Plug.Conn.send_resp(conn, 404, "Not found")
      end
    end

    Application.put_env(:ysc, :merch_image_req_options, plug: serve_static)
  end

  # Process the images here rather than in the background, where jobs still
  # running when this script exits would be left stuck.
  :ok = Oban.pause_queue(queue: :media, local_only: true)

  mode = if demo?, do: "demo Printful", else: "Printful"
  IO.puts("Syncing merch catalog from #{mode}...")

  case Merch.sync_catalog(admin) do
    {:ok, summary} ->
      IO.puts(
        "Synced #{summary.products} products (#{summary.variants} variants), " <>
          "#{summary.images_failed} images could not be imported."
      )

      if summary.images_failed > 0 do
        IO.puts("Press Sync at /admin/merch to retry the failed images.")
      end

    {:error, error} ->
      IO.puts("Merch sync failed: #{Exception.message(error)}")
  end

  IO.puts("Processing images...")
  Oban.drain_queue(queue: :media)
end
