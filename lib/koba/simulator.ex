defmodule Koba.Simulator do
  @moduledoc """
  The simulated outside world of a local pilot. `mise run pilot:local` starts Koba with `KOBA_SIMULATE=1`, and
  then:

  - `Koba.Outside` gives the addresses of `Koba.Simulator.Plug` in place of GitHub, Linear, Oshaberi and OSV,
    and it refuses each other address.
  - The programs `claude`, `codex`, `rex`, `gh` and `mise` are the scripts in `priv/simulator/bin`.
  - The keys of the real services leave the environment of this Koba, so no part can send one.

  The state is in `Koba.Simulator.World`. The page `/simulator` shows it, with each write of Koba. See
  `docs/local.md`.
  """

  alias Koba.Outside
  alias Koba.Simulator.World

  # No real key stays in a Koba that simulates.
  @keys ~w(GITHUB_TOKEN GH_TOKEN LINEAR_API_KEY OSHABERI_API_TOKEN ANTHROPIC_API_KEY OPENAI_API_KEY)

  @doc "The processes of the simulator for `Koba.Application`: none without the switch."
  def children,
    do: if(Outside.simulated?(), do: [__MODULE__, Koba.Simulator.Computer], else: [])

  def child_spec(_options),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, []}, type: :worker}

  @doc "Prepares the environment, and starts the state."
  def start_link do
    prepare()
    World.start_link([])
  end

  @doc "Puts the scripts first in the path, and replaces each real key."
  def prepare do
    bin = Outside.bin()
    path = System.get_env("PATH") || ""

    unless String.starts_with?(path, bin <> ":"),
      do: System.put_env("PATH", bin <> ":" <> path)

    for {name, _} <- System.get_env(),
        String.starts_with?(name, "LINEAR_API_KEY_"),
        do: System.delete_env(name)

    for name <- @keys, do: System.put_env(name, "simulated")

    # The scripts ask the simulator of this Koba.
    System.put_env("KOBA_SIMULATOR", Outside.base())

    if Application.get_env(:koba, :rex) == nil,
      do: Application.put_env(:koba, :rex, Path.join(bin, "rex"))

    # `Koba.Work.environment/0` takes the path of this process, so only the address is new.
    environment = Application.get_env(:koba, :work_environment, [])
    kept = Enum.reject(environment, fn {name, _} -> name == "KOBA_SIMULATOR" end)
    Application.put_env(:koba, :work_environment, kept ++ [{"KOBA_SIMULATOR", Outside.base()}])
    :ok
  end

  @doc "If this Koba simulates the outside world."
  defdelegate on?, to: Outside, as: :simulated?

  @doc "What the page shows: the state, without the parts that only the simulator needs."
  def state, do: World.get(& &1)

  defdelegate reset, to: World
end
