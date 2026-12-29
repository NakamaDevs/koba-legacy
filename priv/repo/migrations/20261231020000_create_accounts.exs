defmodule Koba.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  # The accounts of a server, their passkeys, the invites, and the list of GitHub accounts. See #57.
  def change do
    create table(:accounts) do
      # "owner" or "guest"
      add :role, :text, null: false
      add :name, :text, null: false
      # The random name of the account for a passkey. It says nothing about the person.
      add :handle, :binary, null: false
      # The numeric ID of GitHub, because a name can change its owner.
      add :github_id, :bigint
      add :github_login, :text
      add :recovery_hash, :text
      # The repositories that a guest sees.
      add :projects, {:array, :text}, null: false, default: []
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:accounts, [:handle])
    create unique_index(:accounts, [:github_id])

    create table(:account_passkeys) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :credential_id, :text, null: false
      # The public key, as the library gives it.
      add :key, :binary, null: false
      add :sign_count, :bigint, null: false, default: 0
      add :name, :text, null: false
      add :inserted_at, :utc_datetime, null: false
      add :used_at, :utc_datetime
    end

    create unique_index(:account_passkeys, [:credential_id])
    create index(:account_passkeys, [:account_id])

    create table(:account_invites) do
      add :code_hash, :text, null: false
      add :role, :text, null: false, default: "guest"
      add :ends_at, :utc_datetime, null: false
      add :used_at, :utc_datetime
      add :account_id, references(:accounts, on_delete: :delete_all)
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:account_invites, [:code_hash])

    # One row for each GitHub account, so the database permits one request for each numeric ID.
    create table(:account_people) do
      add :github_id, :bigint, null: false
      add :login, :text
      # "invited", "asked", "refused", or "blocked"
      add :state, :text, null: false
      add :asked_at, :utc_datetime
      add :answered_at, :utc_datetime
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:account_people, [:github_id])

    alter table(:sign_in_sessions) do
      # Nil for a session from before the accounts.
      add :account_id, references(:accounts, on_delete: :delete_all)
      add :started_at, :utc_datetime
      # The last time that the person used a passkey in this session.
      add :confirmed_at, :utc_datetime
    end

    alter table(:sign_ins) do
      # "service", "passkey", "github", "invite", "recovery", or "request"
      add :way, :text, null: false, default: "service"
    end
  end
end
