defmodule Ysc.Repo.Migrations.AddFailedAttemptsToVerificationCodes do
  use Ecto.Migration

  def change do
    alter table(:verification_codes) do
      add :failed_attempts, :integer, null: false, default: 0
      add :sent_to, :string
    end
  end
end
