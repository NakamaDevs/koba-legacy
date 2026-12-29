defmodule Koba.Security.Finding do
  @moduledoc "One advisory for one package of one repository. See `Koba.Security`."
  use Ecto.Schema

  schema "security_findings" do
    field :repository, :string
    field :ecosystem, :string
    field :package, :string
    field :version, :string
    field :file, :string
    # The CVE number, or the GHSA number, or the first ID of the source.
    field :advisory, :string
    field :ids, {:array, :string}, default: []
    field :summary, :string
    # "critical", "high", "medium", "low", or "unknown"
    field :severity, :string, default: "unknown"
    field :malicious, :boolean, default: false
    field :exploited, :boolean, default: false
    # The first version with the correction.
    field :fixed, :string
    # "osv", "dependabot"
    field :sources, {:array, :string}, default: []
    field :url, :string
    # "open" or "gone"
    field :state, :string, default: "open"
    field :first_at, :utc_datetime
    field :last_at, :utc_datetime
  end
end
