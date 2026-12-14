defmodule Ysc.Repo.Migrations.AddSubjectToAnalyticsActions do
  use Ecto.Migration

  def change do
    # The event an action was about, such as opening its ticket modal.
    alter table(:analytics_actions) do
      add :subject_id, :binary_id
    end

    create index(:analytics_actions, [:subject_id, :name], where: "subject_id IS NOT NULL")

    # Newsletter links carry the edition in `utm_campaign`.
    create index(:analytics_page_views, [:utm_campaign], where: "utm_campaign IS NOT NULL")
  end
end
