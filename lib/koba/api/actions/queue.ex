defmodule Koba.Api.Actions.Queue do
  @moduledoc "The actions of the queue of tickets. See `docs/specs/k84-act-through-mcp.md`."

  alias Koba.Api.{Act, Answer}
  alias Koba.Work
  alias Koba.Work.Queue

  def add(%{"repository" => repository, "number" => number} = fields) do
    with {:ok, name, ticket, numbers} <- Act.find(repository, number),
         # The queue starts it later, so the rule for a start applies now.
         :ok <- Act.permitted(name, numbers) do
      form = fields |> Map.drop(~w(repository number)) |> Act.form()

      case waiting(ticket) || Queue.add(ticket, form) do
        {:ok, line} -> {:ok, line |> about() |> Map.put(:added, true)}
        {:error, text} -> added_before(ticket, text)
        line -> {:ok, line |> about() |> Map.put(:added, false)}
      end
    end
  end

  # Another request can be first.
  defp added_before(ticket, text) do
    case waiting(ticket) do
      nil -> {:error, "not_done", Answer.clean(text)}
      line -> {:ok, line |> about() |> Map.put(:added, false)}
    end
  end

  def start(_fields), do: with(:ok <- Queue.start(), do: {:ok, state()})
  def pause(_fields), do: with(:ok <- Queue.pause(), do: {:ok, state()})

  def move(%{"to" => to} = fields),
    do: change(fields, &Queue.move(&1, String.to_existing_atom(to)))

  def due(%{"due" => due} = fields), do: change(fields, &Queue.due(&1, due))
  def again(fields), do: change(fields, &Queue.again/1)
  def remove(fields), do: change(fields, &Queue.remove/1)

  def cost(%{"dollars" => dollars}) do
    :ok = Work.save_setting(day_cost: if(dollars > 0, do: dollars))
    {:ok, state()}
  end

  # The ticket can be closed, so only the queue must know it.
  defp change(fields, work) do
    case waiting(%{repository: fields["repository"], number: fields["number"]}) do
      nil ->
        {:error, "not_found", "This ticket does not wait in the queue now."}

      line ->
        case work.(line.id) do
          :ok -> {:ok, state()}
          {:error, text} -> {:error, "not_done", text}
        end
    end
  end

  defp waiting(ticket), do: Work.of(Queue.waiting(), ticket)

  defp about(line) do
    Map.merge(state(), %{
      repository: line.repository,
      number: Answer.number(line.number),
      due: line.due,
      after: line.after && Answer.number(line.after)
    })
  end

  defp state do
    view = Queue.view()

    %{
      queue: view.state,
      text: Queue.state_text(view),
      cost_today_at_api_prices: view.cost,
      use_today: view.use,
      cost_limit: view.limit,
      waits:
        for(
          wait <- view.waits,
          do: %{
            repository: wait.line.repository,
            number: Answer.number(wait.line.number),
            due: wait.line.due,
            text: wait.text
          }
        )
    }
  end
end
