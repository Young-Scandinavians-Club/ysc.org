defmodule YscWeb.AdminSettingsLiveTest do
  @moduledoc """
  Admin settings LiveView tests.

  Runs with `async: false` because connected-mount async loading and Oban PubSub
  can race with assertions when the full suite runs under CI load.

  The settings form is driven by Cachex `all-site-settings`. `DataCase`
  re-warms that key from the current sandbox so a prior `SettingsTest` cannot
  leave dummy `setting1` rows in the form.
  """
  use YscWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Ysc.AccountsFixtures

  import Ysc.SaunaTilesFixtures

  alias Ysc.PropertyOutages.OutageTracker
  alias Ysc.SaunaTiles
  alias Ysc.Repo

  @settings_async_timeout 5_000

  defp render_loaded_settings(view) do
    html = render_async(view, @settings_async_timeout)
    refute html =~ ~s|id="admin-settings-loading"|
    assert html =~ "Save"
    assert html =~ ~s|name="settings|
    assert has_element?(view, ~s(input[name="settings[facebook][value]"]))
    html
  end

  defp create_admin(%{conn: conn}) do
    user = user_fixture(%{role: "admin"})
    %{conn: log_in_user(conn, user), admin: user}
  end

  describe "Admin Settings" do
    setup [:create_admin]

    test "renders settings page", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/admin/settings")
      assert html =~ "Settings"
      assert html =~ "Recent Oban Jobs"
      assert has_element?(view, "#google-photos-integration")
    end

    test "links the sauna tile orders export and shows counts by status", %{
      conn: conn
    } do
      pending = tile_order_fixture()
      submitted = tile_order_fixture()
      {:ok, _} = SaunaTiles.submit_design(submitted, %{"line_1" => "HEJ"})
      assert pending.status == :pending_design

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_async(view, @settings_async_timeout)

      assert has_element?(
               view,
               ~s(#sauna-tile-export[href="/admin/sauna-tiles/export.xlsx"])
             )

      assert has_element?(view, "#sauna-tile-counts", "1 awaiting a design")
      assert has_element?(view, "#sauna-tile-counts", "1 submitted")
      assert has_element?(view, "#sauna-tile-counts", "0 finalized")
    end

    test "finalizes submitted sauna tile orders", %{conn: conn} do
      order = tile_order_fixture()
      {:ok, _} = SaunaTiles.submit_design(order, %{"line_1" => "HEJ"})

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_async(view, @settings_async_timeout)

      view |> element("#sauna-tile-finalize") |> render_click()

      assert SaunaTiles.get_order_by_token(order.token).status == :finalized
      assert has_element?(view, "#sauna-tile-counts", "1 finalized")
    end

    test "shows connect when not connected", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_loaded_settings(view)
      assert has_element?(view, "#google-photos-connect")
      refute has_element?(view, "#google-photos-disconnect")
    end

    test "shows disconnect when connected", %{conn: conn, admin: admin} do
      Ysc.GooglePhotos.connect!(
        %{
          access_token: "access",
          refresh_token: "refresh",
          expires_in: 3600,
          scope: Enum.join(Ysc.GooglePhotos.OAuth.photos_api_scopes(), " ")
        },
        admin.id,
        "photos@example.com"
      )

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_loaded_settings(view)

      assert has_element?(view, "#google-photos-disconnect")
      assert has_element?(view, "#google-photos-test-connection")
      refute has_element?(view, "#google-photos-connect")
    end

    test "warns when connected grant is missing required Photos scopes", %{
      conn: conn,
      admin: admin
    } do
      Ysc.GooglePhotos.connect!(
        %{
          access_token: "access",
          refresh_token: "refresh",
          expires_in: 3600,
          scope:
            "https://www.googleapis.com/auth/photoslibrary.readonly.appcreateddata"
        },
        admin.id,
        "photos@example.com"
      )

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      html = render_loaded_settings(view)

      assert html =~ "Missing upload, read, or edit permissions"
      assert html =~ "Disconnect and connect again"
    end

    test "updates settings", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_loaded_settings(view)

      view
      |> form("#admin-settings-form", %{settings: %{}})
      |> render_submit()

      assert_redirected(view, ~p"/admin/settings")
    end

    test "renders social fields after another test leaves dummy rows in Cachex",
         %{conn: conn} do
      Cachex.put(:ysc_cache, "all-site-settings", [
        %Ysc.SiteSettings.SiteSetting{
          name: "setting1",
          value: "value1",
          group: "group1"
        }
      ])

      assert "setting1" in Enum.map(Ysc.Settings.settings(), & &1.name)

      Ysc.DataCase.invalidate_shared_caches()

      names = Enum.map(Ysc.Settings.settings(), & &1.name)
      refute "setting1" in names
      assert "facebook" in names

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_loaded_settings(view)

      refute has_element?(view, ~s(input[name="settings[setting1][value]"]))
    end

    test "rejects a javascript facebook URL and leaves the stored footer href unchanged",
         %{conn: conn} do
      original = Ysc.Settings.get_social_url("facebook")
      assert original
      refute original =~ "javascript:"

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_loaded_settings(view)

      html =
        view
        |> form("#admin-settings-form", %{
          settings: %{"facebook" => %{"value" => "javascript:alert(1)"}}
        })
        |> render_submit()

      assert html =~ "facebook: must be an HTTPS URL on an allowed host"
      assert html =~ original
      refute html =~ "javascript:alert(1)"

      assert Ysc.Settings.get_social_url("facebook") == original
    end

    test "rejects a lookalike facebook host and does not redirect", %{
      conn: conn
    } do
      original = Ysc.Settings.get_social_url("facebook")

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_loaded_settings(view)

      html =
        view
        |> form("#admin-settings-form", %{
          settings: %{
            "facebook" => %{"value" => "https://evil-facebook.com/ysc"}
          }
        })
        |> render_submit()

      assert html =~ "facebook: must be an official facebook HTTPS URL"
      assert Ysc.Settings.get_social_url("facebook") == original
    end
  end

  describe "Reported Outages" do
    setup [:create_admin]

    test "shows the empty state when no outages have been recorded", %{
      conn: conn
    } do
      {:ok, view, html} = live(conn, ~p"/admin/settings")
      assert html =~ "Reported Outages"

      render_async(view, @settings_async_timeout)

      assert has_element?(view, "#reported-outages")
      assert has_element?(view, "#reported-outages-empty")
      refute has_element?(view, "#reported-outages-loading")
    end

    test "lists a reported outage with property, type, company, and date", %{
      conn: conn
    } do
      outage =
        insert_outage(%{
          incident_type: :internet_outage,
          property: :tahoe,
          company_name: "Optimum",
          description: "Fiber cut on Cedar Lane",
          incident_date: ~D[2026-08-20]
        })

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_async(view, @settings_async_timeout)

      assert has_element?(view, "#outage-row-#{outage.id}")
      assert has_element?(view, "#outage-time-#{outage.id}")
      html = render(view)
      assert html =~ "Tahoe"
      assert html =~ "internet outage"
      assert html =~ "Optimum"
      assert html =~ "Fiber cut on Cedar Lane"
      assert html =~ "August 20, 2026"
    end

    test "renders em dashes when company and description are missing", %{
      conn: conn
    } do
      outage =
        insert_outage(%{
          incident_type: :power_outage,
          property: :clear_lake,
          company_name: nil,
          description: nil
        })

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_async(view, @settings_async_timeout)

      row = element(view, "#outage-row-#{outage.id}")
      html = render(row)
      assert html =~ "Clear Lake"
      assert html =~ "power outage"
      assert html =~ "—"
    end

    test "lists the most recently reported outage first", %{conn: conn} do
      older = insert_outage(%{description: "Older reported outage"})
      newer = insert_outage(%{description: "Newer reported outage"})

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Repo.update_all(from(o in OutageTracker, where: o.id == ^older.id),
        set: [inserted_at: DateTime.add(now, -120, :second)]
      )

      Repo.update_all(from(o in OutageTracker, where: o.id == ^newer.id),
        set: [inserted_at: now]
      )

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      html = render_async(view, @settings_async_timeout)

      newer_idx = :binary.match(html, "outage-row-#{newer.id}") |> elem(0)
      older_idx = :binary.match(html, "outage-row-#{older.id}") |> elem(0)
      assert newer_idx < older_idx
    end
  end

  defp insert_outage(attrs) do
    defaults = %{
      incident_id: "settings-outage-#{System.unique_integer([:positive])}",
      incident_type: :power_outage,
      property: :tahoe,
      company_name: "Liberty Utilities",
      description: "Default outage description",
      incident_date: ~D[2026-08-01]
    }

    {:ok, outage} =
      %OutageTracker{}
      |> OutageTracker.changeset(Map.merge(defaults, attrs))
      |> Repo.insert()

    outage
  end

  describe "Oban jobs panel" do
    setup [:create_admin]

    defp insert_panel_job!(args) do
      args
      |> Oban.Job.new(
        worker: "Ysc.SettingsPanelTest.Worker",
        queue: "settings_panel"
      )
      |> Repo.insert!()
    end

    test "lists recent jobs and opens one's details", %{conn: conn} do
      job = insert_panel_job!(%{"marker" => "panel-details-marker"})

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      html = render_async(view, @settings_async_timeout)

      assert html =~ "Ysc.SettingsPanelTest.Worker"
      refute has_element?(view, "#job-details-modal")

      html = render_click(view, "show_job_details", %{"job_id" => "#{job.id}"})

      assert has_element?(view, "#job-details-modal")
      assert html =~ "panel-details-marker"
    end

    test "closes the details modal", %{conn: conn} do
      job = insert_panel_job!(%{})

      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_async(view, @settings_async_timeout)

      render_click(view, "show_job_details", %{"job_id" => "#{job.id}"})
      assert has_element?(view, "#job-details-modal")

      render_click(view, "close_job_modal", %{})
      refute has_element?(view, "#job-details-modal")
    end

    test "reports a job that no longer exists", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/settings")
      render_async(view, @settings_async_timeout)

      assert render_click(view, "show_job_details", %{"job_id" => "-1"}) =~
               "Job not found"

      refute has_element?(view, "#job-details-modal")
    end

    test "counts the jobs in each queue", %{conn: conn} do
      insert_panel_job!(%{})
      insert_panel_job!(%{})

      {:ok, view, _html} = live(conn, ~p"/admin/settings")

      assert render_async(view, @settings_async_timeout) =~ "settings_panel"
    end
  end
end
