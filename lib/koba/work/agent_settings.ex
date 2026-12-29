defmodule Koba.Work.AgentSettings do
  @moduledoc "Profile settings for one local workspace. The empty scope is the workspace policy."
  use Ecto.Schema

  @primary_key {:workspace, :string, autogenerate: false}
  schema "work_agent_settings" do
    field :profiles, :map, default: %{}
    field :policies, :map, default: %{}
  end
end
