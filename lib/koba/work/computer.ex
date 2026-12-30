defmodule Koba.Work.Computer do
  @moduledoc """
  The computer of a run, for a name on a row and for a filter (#111).

  A run in Rex on another computer has the name of its Rex server. On the Koba of a computer, each other run
  is on this computer.

  A Koba on a server starts no agent (`Koba.ServerMode`), so each run in its database came with the move of
  the history (`Koba.History`), from the Koba of a computer. Such a run without a Rex server was on that
  computer, and not on the server. The run does not keep the name of that computer, so its name here says
  only that it is another one.

  `Koba.Inspection.Location` uses the same rule on the page of a ticket.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Repo
  alias Koba.Work.Run

  @here "This computer"
  @other "Another computer"

  @doc "The name of this computer on a page."
  def here, do: @here

  @doc "The name of the computer of a run."
  def name(%{server: "" <> server}) when server != "", do: server
  def name(_run), do: local()

  # The computer of a run without a Rex server.
  defp local, do: if(Koba.ServerMode.on?(), do: @other, else: @here)

  @doc "All computers that a run names. The computer of a run without a Rex server is first."
  def names do
    servers =
      Repo.all(
        from(r in Run,
          where: not is_nil(r.server) and r.server != "",
          distinct: true,
          select: r.server,
          order_by: r.server
        )
      )

    [local() | servers]
  end

  @doc "The computer of the newest run of each ticket. The key is the repository in small letters and the number."
  def of_tickets do
    Repo.all(
      from(r in Run,
        distinct: [fragment("lower(?)", r.repository), r.number],
        order_by: [
          fragment("lower(?)", r.repository),
          r.number,
          desc: is_nil(r.finished_at),
          desc: r.started_at
        ],
        select: {fragment("lower(?)", r.repository), r.number, r.server}
      )
    )
    |> Map.new(fn {repository, number, server} ->
      {{repository, number}, name(%{server: server})}
    end)
  end

  @doc "The computer of one ticket in the result of `of_tickets/0`, or nil when the ticket has no run."
  def of(computers, %{repository: repository, number: number}),
    do: computers[{String.downcase(repository), to_string(number)}]

  @doc "The selection of a form: a known name, or nil for all computers."
  def selection(value, names), do: if(value in names, do: value)

  @doc "If a run is on the selected computer. No selection takes all runs."
  def on?(_run, nil), do: true
  def on?(run, selected), do: name(run) == selected

  @doc "Only the runs on the selected computer."
  def only(runs, selected), do: Enum.filter(runs, &on?(&1, selected))
end
