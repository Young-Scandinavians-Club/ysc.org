defmodule Ysc.Repo.Migrations.DiscardUnrunTicketTimeoutJobs do
  use Ecto.Migration

  # The `tickets` Oban queue was never configured, so every TimeoutWorker job
  # piled up as `available` without running. Drop the backlog instead of
  # replaying it: the periodic TimeoutWorker run expires every overdue order.
  def up do
    execute """
    DELETE FROM oban_jobs
    WHERE queue = 'tickets'
      AND state = 'available'
      AND worker = 'Ysc.Tickets.TimeoutWorker'
    """
  end

  def down do
    :ok
  end
end
