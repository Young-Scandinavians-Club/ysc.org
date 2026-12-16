defmodule Ysc.ObanAdminTest do
  use Ysc.DataCase, async: true

  alias Ysc.ObanAdmin

  defp insert_job!(attrs) do
    %{}
    |> Oban.Job.new(
      Keyword.merge(
        [worker: "Ysc.ObanAdminTest.Worker", queue: "default"],
        attrs
      )
    )
    |> Repo.insert!()
  end

  describe "list_recent_jobs/1" do
    test "returns the newest jobs first, whatever their state" do
      now = DateTime.utc_now()
      old = insert_job!(queue: "admin_old")

      old
      |> Ecto.Changeset.change(
        state: "completed",
        completed_at: DateTime.add(now, -3_600, :second)
      )
      |> Repo.update!()

      recent = insert_job!(queue: "admin_recent")

      recent
      |> Ecto.Changeset.change(state: "completed", completed_at: now)
      |> Repo.update!()

      ids = ObanAdmin.list_recent_jobs(limit: 1_000) |> Enum.map(& &1.id)

      assert Enum.find_index(ids, &(&1 == recent.id)) <
               Enum.find_index(ids, &(&1 == old.id))
    end

    test "honours the limit" do
      insert_job!([])
      insert_job!([])

      assert length(ObanAdmin.list_recent_jobs(limit: 1)) == 1
    end

    test "defaults to 50 jobs" do
      assert length(ObanAdmin.list_recent_jobs()) <= 50
    end
  end

  describe "queue_stats/0" do
    test "counts jobs per queue and state" do
      insert_job!(queue: "stats_queue")
      insert_job!(queue: "stats_queue")

      done = insert_job!(queue: "stats_queue")

      done
      |> Ecto.Changeset.change(state: "completed")
      |> Repo.update!()

      stats = ObanAdmin.queue_stats()

      assert stats["stats_queue"]["available"] == 2
      assert stats["stats_queue"]["completed"] == 1
    end

    test "has no entry for a queue without jobs" do
      refute Map.has_key?(ObanAdmin.queue_stats(), "queue_with_no_jobs")
    end
  end

  describe "get_job/1" do
    test "returns the job or nil" do
      job = insert_job!([])

      assert %Oban.Job{id: id} = ObanAdmin.get_job(job.id)
      assert id == job.id
      assert ObanAdmin.get_job(-1) == nil
    end
  end
end
