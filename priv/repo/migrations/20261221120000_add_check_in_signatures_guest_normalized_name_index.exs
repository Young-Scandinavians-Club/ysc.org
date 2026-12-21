defmodule Ysc.Repo.Migrations.AddCheckInSignaturesGuestNormalizedNameIndex do
  @moduledoc """
  Speeds guest waiver-coverage lookups that match a returning adult by name.

  `Ysc.Bookings.find_waiver_coverage/3` (kiosk `/waivers/lookup` and
  `resolve_returning/4`) filters `check_in_signatures` with

      lower(regexp_replace(trim(full_name), '\\s+', ' ', 'g')) = $name

  plus an email or last-10-digits phone predicate. Those functions wrap the
  column, so `full_name` btree cannot be used and Postgres seq-scans as the
  sign-in book grows.

  The expression must stay in lockstep with `guest_match_dynamic/3`.
  """
  use Ecto.Migration

  def change do
    execute """
            CREATE INDEX check_in_signatures_guest_normalized_name_index
            ON check_in_signatures (
              (lower(regexp_replace(trim(full_name), '\\s+', ' ', 'g')))
            )
            """,
            "DROP INDEX check_in_signatures_guest_normalized_name_index"
  end
end
