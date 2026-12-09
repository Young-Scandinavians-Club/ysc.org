defmodule Ysc.Repo.Migrations.AddNoticesTextToNewsletterEditions do
  use Ecto.Migration

  def change do
    alter table(:newsletter_editions) do
      add :notices_text, :text
    end
  end
end
