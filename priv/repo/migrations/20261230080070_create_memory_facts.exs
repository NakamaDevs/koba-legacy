defmodule Koba.Repo.Migrations.CreateMemoryFacts do
  use Ecto.Migration

  def change do
    create table(:memory_facts) do
      add :repository, :text, null: false
      add :text, :text, null: false

      # "step" for the handoff of a step, "owner" for a fact that the owner wrote or corrected, or "api"
      # for a fact that a program with the key of the API corrected.
      add :source, :text, null: false
      add :trusted, :boolean, null: false, default: true
      # A fact stays when its run goes away.
      add :run_id, references(:work_runs, type: :binary_id, on_delete: :nilify_all)
      add :attempt_id, references(:work_attempts, type: :binary_id, on_delete: :nilify_all)
      add :number, :text
      add :step, :integer
      add :parts, {:array, :text}, null: false, default: []
      # "kept" or "deleted". A deleted fact stays in the table, so that no step saves it again.
      add :state, :text, null: false, default: "kept"
      add :inserted_at, :utc_datetime, null: false
      add :updated_at, :utc_datetime, null: false
    end

    create unique_index(:memory_facts, ["lower(repository)", "lower(text)"],
             name: :memory_facts_repository_text_index
           )
  end
end
