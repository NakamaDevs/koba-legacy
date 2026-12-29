defmodule Koba.Repo.Migrations.CreateSecurityFindings do
  use Ecto.Migration

  # The advisories for the packages of each repository, and the last read of each source. See issue 89.
  def change do
    create table(:security_findings) do
      add :repository, :text, null: false
      add :ecosystem, :text, null: false
      add :package, :text, null: false
      add :version, :text, null: false
      add :file, :text
      # The CVE number, or the GHSA number, or the first ID of the source.
      add :advisory, :text, null: false
      add :ids, {:array, :text}, null: false, default: []
      add :summary, :text
      # "critical", "high", "medium", "low", or "unknown"
      add :severity, :text, null: false, default: "unknown"
      add :malicious, :boolean, null: false, default: false
      # The list of CISA has it: somebody uses this vulnerability now.
      add :exploited, :boolean, null: false, default: false
      add :fixed, :text
      add :sources, {:array, :text}, null: false, default: []
      add :url, :text
      # "open", or "gone" when the last good read of all its sources did not have it.
      add :state, :text, null: false, default: "open"
      add :first_at, :utc_datetime, null: false
      add :last_at, :utc_datetime, null: false
    end

    create unique_index(
             :security_findings,
             [:repository, :ecosystem, :package, :version, :advisory],
             name: :security_findings_one
           )

    create table(:security_reads, primary_key: false) do
      add :source, :text, primary_key: true
      add :repository, :text, primary_key: true
      add :tried_at, :utc_datetime, null: false
      add :good_at, :utc_datetime
      add :error, :text
      add :checked, :integer, null: false, default: 0
      add :left_out, :integer, null: false, default: 0
    end
  end
end
