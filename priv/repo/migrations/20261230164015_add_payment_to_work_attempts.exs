defmodule Koba.Repo.Migrations.AddPaymentToWorkAttempts do
  use Ecto.Migration

  # What pays for the session of an attempt: "subscription" or "API key". It is nil when the session did not
  # say it. See #168.
  def change do
    alter table(:work_attempts) do
      add :payment, :text
    end
  end
end
