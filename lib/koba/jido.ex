defmodule Koba.Jido do
  @moduledoc "The Jido instance. PostgreSQL holds the state of every ticket agent."
  use Jido,
    otp_app: :koba,
    namespace: "koba/tickets",
    persistence: {Jido.Persistence.Ecto, repo: Koba.Repo}

  @doc "The minutes that an agent without work stays in memory, from the setting."
  def idle_minutes, do: div(config()[:activation][:idle_residency_timeout], 60_000)
end
