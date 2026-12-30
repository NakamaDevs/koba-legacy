defmodule Koba.Inspection.Live do
  @moduledoc """
  One check of the Rex location of a run, when a person asks for it on the page of the ticket (#146).

  It only reads. `Koba.Inspection.Rex.probe/5` confirms the session, the tab and the pane first. Only then
  this module reads the last lines of that pane, and it gives them as plain text. It sends no input, it
  changes no tab, and it never gives a terminal escape sequence to the browser.
  """
  alias Koba.Inspection.Rex
  alias Koba.Work.{Attempts, Run}
  alias Koba.Workspaces.Registry

  @lines 45
  @columns 240
  @wait 4_000

  # CSI, OSC (to BEL or ST), DCS/SOS/PM/APC (to ST), and the escape sequences of two or three characters.
  @escapes ~r/\e\[[0-?]*[ -\/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)?|\e[PX^_][^\e]*(?:\e\\)?|\e[ -\/]*[0-~]?/u
  # The C0 and C1 controls without the line feed and the tab, and the characters that change the direction
  # of a text.
  @controls ~r/[\x{00}-\x{08}\x{0B}-\x{1F}\x{7F}-\x{9F}\x{200E}\x{200F}\x{202A}-\x{202E}\x{2066}-\x{2069}]/u

  @doc """
  Checks the location of the newest tab of this run now. The caller must load the run from the ticket.

  The result has `state`: `:confirmed` when Rex has the session, the tab and the pane, `:missing` when one
  of them is gone, and `:unknown` when Koba cannot check. `text` has the last lines of the pane, or nil.
  """
  def check(%Run{} = run, adapter \\ Koba.Work.Rex, now \\ DateTime.utc_now()) do
    attempts = Attempts.list(run)
    attempt = Attempts.tab(attempts)

    with %{} = attempt <- attempt,
         {:ok, found} <- probe(run, attempt, adapter) do
      state = state(found)

      %{
        at: now,
        state: state,
        note: note(state, found),
        session: found.session,
        tab: found.tab,
        pane: found.pane,
        attempt: Attempts.label(attempts, attempt),
        text: if(state == :confirmed, do: screen(run, attempt, adapter))
      }
    else
      nil ->
        none(now, "This run has no saved Rex tab, so Koba has nothing to check.")

      _ ->
        none(
          now,
          "Koba cannot confirm that the saved location is of this ticket. It read nothing."
        )
    end
  end

  defp none(now, note),
    do: %{
      at: now,
      state: :unknown,
      note: note,
      session: "unknown",
      tab: "unknown",
      pane: "unknown",
      attempt: nil,
      text: nil
    }

  # A run of a workspace without a registry entry has no saved list of actions. Its saved location is
  # then the authority, and a missing registry file must not hide it (#146).
  defp probe(run, attempt, adapter) do
    if is_map(run.rex_scope) and is_nil(run.rex_scope["actions"]) do
      Rex.probe_legacy(run, attempt, adapter)
    else
      with %{} = scope <- scope(run),
           {:ok, registry} <- registry(),
           do: Rex.probe(registry, scope, run, attempt, adapter)
    end
  end

  defp scope(%{rex_scope: %{"workspace_id" => id, "version" => version, "node" => node}}),
    do: %{workspace_id: id, version: version, node: node}

  defp scope(_run), do: nil

  defp state(%{session: "present", tab: "present", pane: pane}) when pane in ~w(running ended),
    do: :confirmed

  defp state(%{session: "unknown"}), do: :unknown
  defp state(%{tab: "present", pane: "unknown"}), do: :unknown
  defp state(_found), do: :missing

  defp note(:confirmed, %{pane: "running"}), do: "Rex has this pane, and its program works."
  defp note(:confirmed, _found), do: "Rex has this pane. Its program ended."
  defp note(:missing, %{tab: "missing"}), do: "Rex does not have the saved tab any more."
  defp note(:missing, _found), do: "Rex does not have the saved pane any more."
  defp note(:unknown, _found), do: "Rex gave no answer in time, so the location is not known."

  # The pane of the attempt, and not the one that the run has now.
  defp screen(run, attempt, adapter) do
    target = %{session: run.session, server: run.server, block: attempt.block}

    task =
      Task.async(fn ->
        try do
          adapter.screen(target)
        rescue
          _ -> :unknown
        catch
          _, _ -> :unknown
        end
      end)

    case Task.yield(task, @wait) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, "" <> text}} -> plain(text)
      _ -> nil
    end
  end

  @doc """
  Makes plain text from the text of a terminal: no escape sequence, no control character, at most
  #{@lines} lines, and at most #{@columns} characters in a line.
  """
  def plain(text) when is_binary(text) do
    text
    |> valid()
    |> String.replace("\r\n", "\n")
    |> String.replace(@escapes, "")
    |> String.replace("\r", "\n")
    |> String.replace(@controls, "")
    |> String.split("\n")
    |> Enum.take(-@lines)
    |> Enum.map_join("\n", &String.slice(&1, 0, @columns))
    |> String.trim_trailing()
  end

  def plain(_text), do: ""

  # Bytes that are not UTF-8 become the replacement character.
  defp valid(text) do
    if String.valid?(text),
      do: text,
      else:
        text |> String.chunk(:valid) |> Enum.map_join(&if(String.valid?(&1), do: &1, else: "�"))
  end

  defp registry do
    Application.fetch_env!(:koba, :workspace)
    |> Path.expand()
    |> Registry.path()
    |> Registry.load()
  end
end
