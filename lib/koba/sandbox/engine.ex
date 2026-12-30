defmodule Koba.Sandbox.Engine do
  @moduledoc """
  The small interface of a virtual machine engine. See `docs/specs/k118-machine-for-each-ticket.md`.

  Koba uses one engine behind this interface, so another engine can take its place. The messages are fixed:
  create, command, sleep, wake, and remove. A name of a machine has only small letters, digits, and `-`, and
  it starts with `koba-`.

  Koba has two engines, in the order of preference: `Koba.Sandbox.Smolvm`, a light machine, and then
  `Koba.Sandbox.Tart`, which is larger and can also give a macOS guest. The engine of this computer is the
  first one that is installed. `config :koba, :machine_engine` selects one engine in place of this order.
  A machine stays with the engine that made it.
  """

  @doc "The name of the engine, as the pages and the records show it."
  @callback name() :: String.t()

  @doc "True when the program of the engine is on this computer."
  @callback installed?() :: boolean()

  @doc "Makes a machine from the image, starts it, and waits until it runs a command."
  @callback create(name :: String.t(), limits :: map()) :: :ok | {:error, String.t()}

  @doc "Runs a command in the machine. Gives the output and the status, as `Koba.Command.run/2` does."
  @callback command(name :: String.t(), words :: [String.t()], options :: keyword()) ::
              {String.t(), integer()}

  @doc "Stops the processor time and the memory of the machine. The disk stays."
  @callback sleep(name :: String.t()) :: :ok | {:error, String.t()}

  @doc "Starts a machine that sleeps, and waits until it runs a command."
  @callback wake(name :: String.t()) :: :ok | {:error, String.t()}

  @doc "Stops the machine and removes it with its disk."
  @callback remove(name :: String.t()) :: :ok | {:error, String.t()}

  @doc "The machines of Koba that the engine has now, with their state and the bytes of their disk."
  @callback list() :: [%{name: String.t(), running: boolean(), disk_bytes: integer() | nil}]

  @engines [Koba.Sandbox.Smolvm, Koba.Sandbox.Tart]

  @doc "All engines, in the order of preference."
  def all, do: @engines

  @doc "The engine for a new machine: the setting, or the first engine that is installed."
  def current do
    Application.get_env(:koba, :machine_engine) || List.first(present()) || hd(@engines)
  end

  @doc "The engines with a program on this computer, in the order of preference."
  def present, do: Enum.filter(@engines, & &1.installed?())

  @doc "The engine with this name when its program is on this computer, or nil."
  def named(name),
    do: Enum.find(Enum.uniq([current() | @engines]), &(&1.name() == name and &1.installed?()))

  @doc "The name of the engine when its program is on this computer, or nil."
  def installed do
    engine = current()
    if engine.installed?(), do: engine.name()
  end

  def name?(name), do: is_binary(name) and name =~ ~r/\Akoba-[a-z0-9][a-z0-9-]{0,80}\z/
end
