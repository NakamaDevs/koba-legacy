defmodule Koba.Outbox.Git do
  @moduledoc """
  Sends a push of `Koba.Outbox.Queue`. The payload has the folder of the clone or the worktree, the remote, the
  reference, and the commit. `expected` has the commit that the remote reference had when Koba made the entry,
  or nil when it did not exist.

  It never uses a force push. A reference that changed in another way is a conflict, and the owner decides.
  The rules of the server stay: a push that a rule refuses is blocked. The sign-in is the one of Git on this
  computer.
  """

  alias Koba.Command
  alias Koba.Outbox.Write

  @doc """
  Adds the push of a commit to the queue, and gives the entry. It reads the remote first for the expected
  state. When the remote does not answer, the expected state is not known, and the entry still waits.
  """
  def queue(repository, ticket, folder, reference, revision, run_id \\ nil) do
    payload = %{
      "folder" => folder,
      "remote" => "origin",
      "reference" => reference,
      "revision" => revision
    }

    expected =
      case remote(payload) do
        {:ok, now} -> %{"revision" => now}
        _ -> %{}
      end

    Koba.Outbox.Queue.add(%{
      key: "git:#{String.downcase(repository)}:#{reference}:#{revision}",
      kind: "git",
      repository: repository,
      ticket: ticket && to_string(ticket),
      action: "push",
      payload: payload,
      expected: expected,
      run_id: run_id
    })
  end

  @doc "If the remote has the commit: `{:done, result}`, `:missing`, a conflict, or no answer."
  def lookup(%Write{payload: payload, expected: expected}) do
    case remote(payload) do
      {:ok, now} ->
        cond do
          now == payload["revision"] ->
            {:done, %{"revision" => now}}

          now != nil and ancestor?(payload, payload["revision"], now) ->
            {:done, %{"revision" => now}}

          now == expected["revision"] ->
            :missing

          now == nil ->
            :missing

          ancestor?(payload, now, payload["revision"]) ->
            :missing

          true ->
            {:conflict,
             "The reference #{payload["reference"]} changed on the remote. It is at #{short(now)}."}
        end

      error ->
        error
    end
  end

  @doc "Pushes the commit, without force."
  def deliver(%Write{payload: payload} = write) do
    case lookup(write) do
      :missing ->
        target = "#{payload["revision"]}:#{payload["reference"]}"

        case git(payload, ["push", "--quiet", remote_name(payload), target], 600) do
          {_output, 0} ->
            {:ok, %{"revision" => payload["revision"]}}

          {output, _status} ->
            cond do
              output =~ ~r/non-fast-forward|fetch first|\[rejected\]/ ->
                {:conflict, "The remote has other commits on #{payload["reference"]}."}

              output =~ ~r/hook declined|protected branch|rule violations|\[remote rejected\]/ ->
                {:blocked, "A rule of the server does not permit this push: #{line(output)}"}

              output =~ ~r/[Pp]ermission denied|[Aa]uthentication failed|403/ ->
                {:blocked, "The server refuses the sign-in of Git: #{line(output)}"}

              # No connection, or an answer that did not arrive. The next look at the remote decides.
              true ->
                {:lost, "The push gave no result: #{line(output)}"}
            end
        end

      {:done, result} ->
        {:ok, result}

      other ->
        other
    end
  end

  @doc "The commit of a reference on the remote: `{:ok, sha}`, `{:ok, nil}` without it, or no answer."
  def remote(payload) do
    case git(payload, ["ls-remote", remote_name(payload), payload["reference"]], 60) do
      {output, 0} ->
        case String.split(output) do
          [sha | _] -> {:ok, sha}
          [] -> {:ok, nil}
        end

      {_output, 126} ->
        {:blocked, "This Koba is on a server and starts no program."}

      {output, _status} ->
        if File.dir?(payload["folder"] || ""),
          do: {:unavailable, "The remote did not answer: #{line(output)}"},
          else: {:blocked, "The folder #{payload["folder"]} is not there."}
    end
  end

  defp ancestor?(payload, older, newer) do
    match?({_, 0}, git(payload, ["merge-base", "--is-ancestor", older, newer], 30))
  end

  defp git(payload, arguments, timeout),
    do: Command.run(["git", "-C", payload["folder"] | arguments], timeout: timeout)

  defp remote_name(payload), do: payload["remote"] || "origin"
  defp short(sha), do: String.slice(sha || "", 0, 10)

  defp line(output),
    do:
      output
      |> String.split("\n", trim: true)
      |> List.last()
      |> to_string()
      |> String.slice(0, 300)
end
