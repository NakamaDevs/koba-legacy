defmodule Koba.Repo.Migrations.CreateMadoConversations do
  use Ecto.Migration

  # The conversations of the owner with Koba in the interface Mado, and what each one has in its order.
  # See `docs/specs/k102-mado-a2ui.md`.
  def change do
    create table(:mado_conversations) do
      add :title, :text, null: false
      # open or closed
      add :state, :string, null: false, default: "open"
      # The ticket, the run, and the plan of the work, when the conversation has one.
      add :repository, :string
      add :number, :string
      add :run_id, :binary_id
      add :plan_id, :bigint
      add :created_at, :utc_datetime_usec, null: false
      add :changed_at, :utc_datetime_usec, null: false
    end

    create index(:mado_conversations, [:changed_at])
    create index(:mado_conversations, [:repository, :number])

    create table(:mado_entries) do
      add :conversation_id, references(:mado_conversations, on_delete: :delete_all), null: false
      # words, proposal, candidates, question, press, result, refused, or end
      add :kind, :string, null: false
      add :text, :text, null: false, default: ""
      add :data, :map, null: false, default: %{}
      add :at, :utc_datetime_usec, null: false
    end

    create index(:mado_entries, [:conversation_id])
  end
end
