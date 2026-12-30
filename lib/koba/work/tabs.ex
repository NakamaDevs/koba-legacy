defmodule Koba.Work.Tabs do
  @moduledoc """
  The other tabs of a ticket, such as `server` and `e2e`, which an agent starts with the program `tab`
  (`priv/work/tab.pl`). This module reads them, stops one, and closes all tabs that Koba opened for a run.

  Koba closes each tab by the ID that it saved. A name is never enough to close something. It ends the session
  only when no pane is left in it, so a tab of the owner and its session stay.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, Repo, Work}
  alias Koba.Work.{Attempt, Rex, RexScope, Run}

  @tasks Koba.Work.Programs

  @doc "The tabs in the file of the run: the newest start of each name, with `ended` when its end is there."
  def read(run) do
    case Work.file(run, ".koba/runs/#{run.id}/tabs.jsonl") do
      {:ok, text} -> {:ok, parse(text)}
      _ -> :unknown
    end
  end

  # A broken line is not a tab.
  defp parse(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.reduce(%{}, fn line, tabs ->
      case Jason.decode(line) do
        {:ok, %{"event" => "start", "name" => "" <> name} = tab} ->
          Map.put(tabs, name, Map.drop(tab, ~w(event hash)))

        {:ok, %{"event" => "end", "name" => name, "id" => id} = tab} ->
          case tabs[name] do
            %{"id" => ^id} = known -> Map.put(tabs, name, Map.put(known, "ended", tab["at"]))
            _ -> tabs
          end

        _ ->
          tabs
      end
    end)
    |> Map.values()
    |> Enum.sort_by(& &1["at"])
  end

  @doc """
  Reads the tabs and their state now, and saves the list on the run, so that a page needs no call to Rex. The
  state is `works`, `ended`, `closed`, or `not_known`. When nobody can read the file, the saved list stays.
  """
  def refresh(run) do
    with {:ok, tabs} <- read(run) do
      closed = for %{"state" => "closed", "id" => id} <- run.tabs || [], do: id

      tabs =
        for tab <- tabs do
          state = if tab["id"] in closed, do: "closed", else: state(run, tab)
          Map.put(tab, "state", state)
        end

      if tabs != run.tabs do
        Repo.update_all(from(r in Run, where: r.id == ^run.id), set: [tabs: tabs])
        Work.broadcast()
      end

      %{run | tabs: tabs}
    else
      _ -> run
    end
  end

  defp state(_run, %{"ended" => at}) when at != nil, do: "ended"

  defp state(run, %{"kind" => "rex"} = tab) do
    case Rex.state(pane(run, tab)) do
      :yes -> "works"
      :ended -> "ended"
      :gone -> "closed"
      :unknown -> "not_known"
    end
  end

  # A number of a process can come again, and its start time does not.
  defp state(%{server: nil}, %{"pid" => pid, "began" => began}) when is_integer(pid) do
    case Command.run(["ps", "-o", "lstart=", "-p", to_string(pid)], timeout: 5) do
      {text, 0} -> if String.trim(text) == began and began != "", do: "works", else: "ended"
      _ -> "ended"
    end
  end

  defp state(_run, _tab), do: "not_known"

  defp pane(run, tab), do: %{run | session: tab["session"] || run.session, block: tab["id"]}

  @doc "The last lines of a tab that is a process without Rex, for the page."
  def lines(%{server: nil} = run, %{"kind" => "process", "name" => name, "id" => id}) do
    path = Path.join([Work.home(), ".koba/runs", run.id, "tabs", "#{name}-#{id}.log"])

    case File.read(path) do
      {:ok, text} ->
        text
        |> String.split("\n")
        |> Enum.take(-20)
        |> Enum.join("\n")
        |> String.slice(-4000, 4000)

      _ ->
        nil
    end
  end

  def lines(_run, _tab), do: nil

  @doc "Stops one tab of the run by its name. Koba finds the ID in its own list, and never takes it from a page."
  def stop(run, name) do
    run = refresh(Work.get(run.id))

    case Enum.find(run.tabs, &(&1["name"] == name)) do
      nil ->
        {:error, "Koba does not know a tab with this name"}

      tab ->
        with :ok <- end_tab(run, tab) do
          mark(run, [tab["id"]])
          :ok
        end
    end
  end

  defp end_tab(_run, %{"state" => state}) when state in ~w(closed), do: :ok

  defp end_tab(run, %{"kind" => "rex"} = tab) do
    with :ok <- RexScope.check(run), do: Rex.close_block(pane(run, tab), tab["id"])
  end

  defp end_tab(%{server: nil} = run, %{"name" => name}) do
    folder = Path.join([Work.home(), ".koba/runs", run.id])
    script = Application.app_dir(:koba, "priv/work/tab.pl")

    case Command.run(["perl", script, "stop", name],
           timeout: 20,
           env: [{"KOBA_TAB_HOME", folder}]
         ) do
      {_text, 0} -> :ok
      {text, _} -> {:error, String.trim(text)}
    end
  end

  defp end_tab(run, _tab),
    do: {:error, "Koba cannot end a process on #{run.server}. Use `tab stop` there."}

  defp mark(run, ids) do
    run = Work.get(run.id)

    tabs =
      for tab <- run.tabs,
          do: if(tab["id"] in ids, do: Map.put(tab, "state", "closed"), else: tab)

    Work.update(run, tabs: tabs)
  end

  @doc "If the run still has a tab or a session that Koba opened and did not close."
  def open?(run) do
    Enum.any?(run.tabs || [], &(&1["state"] != "closed")) or
      (run.place == "rex" and run.session != nil) or
      Repo.exists?(from(a in Attempt, where: a.run_id == ^run.id and not is_nil(a.block)))
  end

  @doc """
  Closes the tabs of the steps and the other tabs of the run, by their saved IDs. Then it ends the session, but
  only when no pane is left in it. Each closed tab gets its mark, so a second call is safe. When Rex does not
  answer, the IDs stay, the run says why, and a later look tries again. When Rex says that it does not have the
  session, its tabs are closed, so Koba records that and removes the message.
  """
  def close(run) do
    run = refresh(Work.get(run.id))

    with :ok <- RexScope.check(run),
         :ok <- close_steps(run),
         :ok <- close_others(run),
         :ok <- end_session(Work.get(run.id)) do
      Work.update(Work.get(run.id), tabs_closed_at: DateTime.utc_now(), tabs_problem: nil)
      :ok
    else
      {:error, text} ->
        # Koba cannot close a tab in a session that Rex no longer has, and nothing is open there.
        with true <- session_gone?(run),
             :ok <- close_others(forget_session(run)) do
          Work.update(Work.get(run.id), tabs_closed_at: DateTime.utc_now(), tabs_problem: nil)
          :ok
        else
          _ ->
            text = "Koba could not close all tabs. It tries again later. #{text}"
            now = Work.get(run.id)
            if now.tabs_problem != text, do: Work.update(now, tabs_problem: text)
            {:error, text}
        end
    end
  end

  defp session_gone?(%{place: "rex", session: "" <> _} = run), do: Rex.session(run) == :gone
  defp session_gone?(_run), do: false

  # Rex closed the panes with the session. So Koba records each tab of this session as closed, and the run
  # has no session. A process without Rex is not in the session, and it stays open in the list.
  defp forget_session(run) do
    Repo.update_all(from(a in Attempt, where: a.run_id == ^run.id and not is_nil(a.block)),
      set: [window: nil, block: nil]
    )

    ids =
      for %{"kind" => "rex"} = tab <- run.tabs || [],
          (tab["session"] || run.session) == run.session,
          do: tab["id"]

    mark(run, ids)
    Work.update(Work.get(run.id), RexScope.location(run, nil, nil, nil, nil))
  end

  @doc "The same without a wait of the caller."
  def close_later(run) do
    Task.Supervisor.start_child(@tasks, fn -> close(run) end)
    :ok
  end

  defp close_steps(%{place: "rex", session: "" <> _} = run) do
    # The tab of a step that works now stays, and so does its session.
    attempts =
      Repo.all(
        from(a in Attempt,
          where: a.run_id == ^run.id and not is_nil(a.block),
          where: a.state not in ["starting", "working", "waits"]
        )
      )

    Enum.reduce_while(attempts, :ok, fn attempt, :ok ->
      case Rex.close_block(run, attempt.block) do
        :ok ->
          Repo.update_all(from(a in Attempt, where: a.id == ^attempt.id),
            set: [window: nil, block: nil]
          )

          {:cont, :ok}

        error ->
          {:halt, error}
      end
    end)
  end

  defp close_steps(_run), do: :ok

  defp close_others(run) do
    open = Enum.filter(run.tabs, &(&1["state"] in ~w(works ended not_known)))

    Enum.reduce_while(open, :ok, fn tab, :ok ->
      case end_tab(run, tab) do
        :ok ->
          mark(run, [tab["id"]])
          {:cont, :ok}

        error ->
          {:halt, error}
      end
    end)
  end

  defp end_session(%{place: "rex", session: "" <> _} = run) do
    case Rex.end_empty(run) do
      :ok ->
        Work.update(run, RexScope.location(run, nil, nil, nil, nil))
        :ok

      # A pane of the owner is in the session, so it stays.
      :kept ->
        :ok

      error ->
        error
    end
  end

  defp end_session(_run), do: :ok

  @doc "The runs of closed tickets, with no step to do, whose tabs Koba did not close until now."
  def left do
    Repo.all(
      from(r in Run,
        where: not is_nil(r.ticket_closed_at) and is_nil(r.tabs_closed_at),
        where: not is_nil(r.finished_at) or (r.state == "waits" and r.step == 20),
        order_by: [desc: r.started_at],
        limit: 20
      )
    )
    |> Enum.filter(&open?/1)
  end
end
