defmodule Koba.Repo.Migrations.CreateReleaseHistoryAndQuality do
  use Ecto.Migration

  def change do
    # A release of a repository as GitHub or a tag shows it, with its changes. See `Koba.ReleaseHistory`.
    create table(:release_history) do
      add :repository, :text, null: false
      # The tag, or "" for the work on the default branch that waits for a release.
      add :tag, :text, null: false
      add :name, :text
      add :url, :text
      # "release" of GitHub, "tag", or "waits"
      add :source, :text, null: false
      add :commit, :text
      add :previous, :text
      add :published_at, :utc_datetime
      add :tickets, {:array, :map}, null: false, default: []
      add :pulls, {:array, :map}, null: false, default: []
      # The changes without a ticket.
      add :other, {:array, :map}, null: false, default: []
      # Why the read of the changes is not complete.
      add :incomplete, {:array, :text}, null: false, default: []
      add :read_at, :utc_datetime, null: false
    end

    create unique_index(:release_history, ["lower(repository)", :tag])
    create index(:release_history, [:published_at])

    # A fault that a person or a commit reports after a release. See `Koba.Delivery.Quality`.
    create table(:release_faults) do
      add :repository, :text, null: false
      add :version, :text
      add :text, :text, null: false
      # The number of the ticket that caused it, or nil for "not known".
      add :cause, :text
      # "form", "commit" for a revert, or "ticket"
      add :source, :text, null: false, default: "form"

      # The commit of a revert, or the number of the ticket that corrects the fault. One fault for each.
      add :reference, :text
      add :found_at, :utc_datetime, null: false
    end

    create unique_index(:release_faults, ["lower(repository)", :source, :reference],
             where: "reference is not null"
           )

    # What Koba itself saw at a destination of a release. See `Koba.Delivery.Verifier`.
    create table(:delivery_checks) do
      add :repository, :text, null: false
      add :version, :text, null: false
      add :destination, :text, null: false
      # "verified", "failed", or "pending"
      add :state, :text, null: false
      add :text, :text
      add :checked_at, :utc_datetime, null: false
    end

    create unique_index(:delivery_checks, ["lower(repository)", :version, :destination])
  end
end
