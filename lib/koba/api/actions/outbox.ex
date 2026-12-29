defmodule Koba.Api.Actions.Outbox do
  @moduledoc "The actions of the page Outbox. See `Koba.Outbox.Queue`."

  alias Koba.Outbox.{Queue, Sender}

  def send_now(_fields) do
    Sender.kick()
    {:ok, %{pending: Queue.summary().pending}}
  end

  def finish(fields), do: answer(Queue.finish(fields["item"]))

  def again(fields) do
    result = Queue.again(fields["item"])
    Sender.kick()
    answer(result)
  end

  @doc "A run of `Koba.Upkeep.Fill`. Only the page accepts the first list of a repository."
  def fields_run(fields) do
    repository = Koba.Observer.known(fields["repository"] || "")

    if repository in Koba.Upkeep.Fill.repositories() do
      case Koba.Upkeep.Fill.run(repository, dry: fields["confirm"] != true) do
        {:ok, run} ->
          {:ok,
           %{
             run: run.id,
             state: run.state,
             dry: run.dry,
             changes:
               for(
                 c <- run.changes,
                 do: Map.take(c, ~w(id number field value sure state reason)a)
               )
           }}

        {:error, text, _run} ->
          {:error, "not_done", text}
      end
    else
      {:error, "not_found", "Koba does not know this repository, or it has no issues on GitHub."}
    end
  end

  defp answer({:ok, write}),
    do:
      {:ok, %{entry: Map.take(write, ~w(id key repository ticket action state reason attempts)a)}}

  defp answer({:error, text}), do: {:error, "not_done", text}
end
