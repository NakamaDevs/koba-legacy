defmodule Koba.Api.Actions.Update do
  @moduledoc "The action that updates the local Koba to a release. See `docs/specs/k87-pause-and-update.md`."

  alias Koba.LocalUpdate

  def update(fields) do
    case LocalUpdate.start(fields["version"], fields["confirm"] == true) do
      {:ok, state} -> {:ok, %{state: "started", update: state}}
      {:done, state} -> {:ok, %{state: "done", update: state}}
      {:error, text} -> {:error, "not_done", text}
    end
  end
end
