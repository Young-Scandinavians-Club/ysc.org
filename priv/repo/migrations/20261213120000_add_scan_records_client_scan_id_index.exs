defmodule Ysc.Repo.Migrations.AddScanRecordsClientScanIdIndex do
  @moduledoc """
  Index for idempotent scan replay.

  The check-in scanner re-sends scans from an on-device outbox until the server
  acknowledges them, tagging each with a client-generated `client_scan_id`
  stored in `scan_records.metadata`. `Ysc.Scanning.process_scan/3` looks that id
  up on every tagged scan, so the lookup must not scan the table.

  Partial so only tagged rows are indexed.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:scan_records, [:scan_session_id, "(metadata->>'client_scan_id')"],
             where: "metadata ? 'client_scan_id'",
             name: :scan_records_client_scan_id_index,
             concurrently: true
           )
  end
end
