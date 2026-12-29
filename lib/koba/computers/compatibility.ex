defmodule Koba.Computers.Compatibility do
  @moduledoc """
  If this Koba and the connector of a computer can work together. The connector sends its version with
  each complete state, and the server keeps it.

  Two versions are compatible when they have the same major number. Before 1.0.0, a new minor number can
  change the messages, so the minor number must be the same too. A patch never changes them.

  Koba refuses only the work that needs the same messages. A complete read is always possible, because
  it is how the server learns the version after an update of the connector.
  """

  alias Koba.Computers.Connections

  # The requests that work with each version, because they bring the new version.
  @always ~w(read)

  @doc "The version of this Koba."
  def here, do: to_string(Application.spec(:koba, :vsn))

  @doc """
  `:ok`, `:unknown` when the computer sent no state yet, or `{:incompatible, text}` with the reason and
  what the owner must do.
  """
  def check(version, here \\ here())
  def check(nil, _here), do: :unknown
  def check(version, version), do: :ok

  def check(version, here) do
    with {:ok, theirs} <- Version.parse(version),
         {:ok, ours} <- Version.parse(here) do
      cond do
        same?(theirs, ours) ->
          :ok

        Version.compare(theirs, ours) == :gt ->
          {:incompatible,
           "The connector has Koba #{version}, and this Koba has the older #{here}. Koba sends it no work " <>
             "that depends on the version. Update this Koba, because an older connector is not safe."}

        true ->
          {:incompatible,
           "The connector has Koba #{version}, and this Koba has #{here}. Koba sends it no work that " <>
             "depends on the version. Update the connector on that computer."}
      end
    else
      # A version that is not a number of a release is compatible only with itself.
      :error ->
        {:incompatible,
         "The connector has Koba #{version}, and this Koba has #{here}. Koba cannot compare them, so it " <>
           "sends no work that depends on the version. Use the same version on both."}
    end
  end

  defp same?(%{major: 0} = one, other), do: other.major == 0 and one.minor == other.minor
  defp same?(one, other), do: one.major == other.major

  @doc "The check for a computer with its state."
  def of(%{state: %{version: version}}), do: check(version)
  def of(_computer), do: :unknown

  @doc "The reason for a page, or nil when the computer can get all work."
  def text(computer) do
    case of(computer) do
      {:incompatible, text} -> text
      _ -> nil
    end
  end

  @doc "If the computer can get this request now."
  def allows?(_computer, name) when name in @always, do: true
  def allows?(computer, _name), do: not match?({:incompatible, _}, of(computer))

  @doc """
  Sends a request to the connector of a computer, as `Koba.Computers.Connections.ask/3` does. It gives
  `{:error, {:incompatible, text}}` and sends nothing when the request needs a compatible version.
  """
  def ask(computer, name, fields) do
    if allows?(computer, name),
      do: Connections.ask(computer.id, name, fields),
      else: {:error, {:incompatible, text(computer)}}
  end
end
