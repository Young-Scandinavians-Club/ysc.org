defmodule Ysc.Repo.Migrations.CreateSocialShares do
  use Ecto.Migration

  def change do
    create table(:social_shares, primary_key: false) do
      add :id, :binary_id, null: false, primary_key: true

      add :post_id,
          references(:posts, column: :id, type: :binary_id, on_delete: :delete_all),
          null: false

      add :requested_by_id,
          references(:users, column: :id, type: :binary_id, on_delete: :nilify_all)

      add :platform, :string, null: false
      add :status, :string, null: false, default: "pending"
      add :caption, :text, null: false

      # Instagram's draft of the post, made before it can be published.
      add :container_id, :string
      # The post's id and address on the network.
      add :remote_id, :string
      add :permalink, :text
      add :error_message, :text
      add :posted_at, :utc_datetime

      timestamps()
    end

    # One share per network, so a post can never be shared twice.
    create unique_index(:social_shares, [:post_id, :platform])
    create index(:social_shares, [:requested_by_id])
  end
end
