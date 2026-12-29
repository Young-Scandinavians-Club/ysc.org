defmodule Ysc.Repo.Migrations.AddEventToSocialShares do
  use Ecto.Migration

  def change do
    alter table(:social_shares) do
      add :event_id,
          references(:events, column: :id, type: :binary_id, on_delete: :delete_all)

      modify :post_id, :binary_id, null: true, from: {:binary_id, null: false}
    end

    # One share per network, so an event can never be shared twice.
    create unique_index(:social_shares, [:event_id, :platform])

    create constraint(:social_shares, :social_shares_one_subject,
             check: "num_nonnulls(post_id, event_id) = 1"
           )
  end
end
