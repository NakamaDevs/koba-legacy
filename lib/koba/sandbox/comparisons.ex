defmodule Koba.Sandbox.Comparisons do
  @moduledoc """
  Compares solutions for one ticket and keeps the evidence. See `docs/specs/k72-sandbox-comparison.md`.

  A comparison starts from one ticket, one test plan, and the revision of each candidate. The first candidate
  is the control: the solution of today. `Koba.Sandbox.plan/3` gives each trial its own disk, database, port,
  and identity, and reverses the order in each second round. Koba saves each result at once, so a comparison
  goes on after a restart and no trial runs two times.

  Koba never selects a winner. The owner selects a candidate, and only one that passed each check of a
  comparison with the same conditions. The speed alone selects nothing. The selected patch and the report stay
  after the clean-up. The clean-up removes only the folders that Koba made, keeps a folder with work that is in
  no commit, and reports only the bytes that it measured.

  The engine `worktree` is a measured run on this computer, without a guest. The engine `synthetic` is a
  demonstration, and each page that shows it says so. When this computer has a virtual machine engine, its
  name is a third engine: each trial then has its own machine. See `Koba.Sandbox.MachineTrial`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, Repo, Sandbox, Work, Workspace}
  alias Koba.Sandbox.{Comparison, Machines, MachineTrial, Synthetic, Worktree}
  alias Koba.Work.StepsFile

  @topic "sandbox"
  @engines ~w(worktree synthetic)
  @patch 200_000

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :sandbox_changed)

  @doc "The engines of this computer. The virtual machine engine is there only when it is installed."
  def engines, do: @engines ++ List.wrap(Machines.engine())

  def list(limit \\ 20),
    do: Repo.all(from c in Comparison, order_by: [desc: c.started_at], limit: ^limit)

  def get(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(Comparison, id)
      :error -> nil
    end
  end

  ## Start

  @doc """
  Makes a comparison and starts it. `fields` has `"repository"`, `"ticket"`, `"engine"`, `"task"`,
  `"candidates"` with one revision in each line, and optionally `"control"`, `"rounds"`, `"minutes"`,
  `"memory"` in MiB, and `"storage"` in MiB. Without `"control"`, the control is the default branch of the
  server.
  """
  def start(fields) do
    engine = if fields["engine"] in engines(), do: fields["engine"], else: "worktree"
    ticket = String.trim(to_string(fields["ticket"] || ""))

    with true <-
           ticket =~ ~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,39}\z/ ||
             {:error, "Write the number of the ticket, such as 7 or APP-7."},
         {:ok, input} <- input(engine, fields, ticket),
         {:ok, plan} <- Sandbox.plan(:solutions, input.spec, input.candidates) do
      now = DateTime.utc_now()

      comparison =
        Repo.insert!(%Comparison{
          repository: to_string(fields["repository"] || ""),
          ticket: ticket,
          mode: "solutions",
          engine: engine,
          task: input.task,
          spec: :erlang.term_to_binary(input.spec),
          candidates: :erlang.term_to_binary(input.candidates),
          rows: :erlang.term_to_binary([]),
          sources: input.sources,
          state: "running",
          started_at: now,
          changed_at: now
        })

      go(comparison, plan)
      broadcast()
      {:ok, comparison}
    end
  end

  # The synthetic fixture of K72, with the ticket of the owner. Its data is invented.
  defp input("synthetic", _fields, ticket) do
    {:ok,
     %{
       spec: %{Sandbox.fixture() | ticket: ticket},
       candidates: [
         %{id: "control", patch: "original", engine: "synthetic"},
         %{id: "second", patch: "candidate", engine: "synthetic"}
       ],
       sources: %{},
       task: nil
     }}
  end

  defp input(engine, fields, ticket) do
    repository = to_string(fields["repository"] || "")
    task = String.trim(to_string(fields["task"] || ""))
    names = fields["candidates"] |> to_string() |> String.split(~r/[\s,]+/, trim: true)

    with {:ok, clone} <- Work.folder(repository),
         true <-
           StepsFile.task?(task) ||
             {:error, "The test plan is one task of mise, such as `mise run verify`."},
         true <-
           length(names) in 1..7 ||
             {:error, "Write the revision of 1 to 7 candidates, one in each line."},
         default = "refs/remotes/origin/#{Workspace.default_branch(repository, clone)}",
         {:ok, control} <- revision(clone, blank(fields["control"]) || default),
         {:ok, revisions} <- revisions(clone, names) do
      candidates =
        [%{id: "control", patch: "control", engine: engine}] ++
          for {_revision, index} <- Enum.with_index(revisions, 1),
              do: %{id: "candidate-#{index}", patch: "candidate-#{index}", engine: engine}

      sources =
        Map.new([
          {"control", control}
          | Enum.with_index(revisions, 1) |> Enum.map(fn {r, i} -> {"candidate-#{i}", r} end)
        ])

      {:ok,
       %{
         spec: %{
           ticket: ticket,
           revision: control,
           fixture: "the tests of #{String.slice(repository, 0, 100)}",
           image: "sha256:" <> if(engine == "worktree", do: host_digest(), else: image_digest()),
           seed: number(fields["seed"], 1..100_000, 1_000),
           plan: task,
           host: host(),
           architecture: to_string(:erlang.system_info(:system_architecture)),
           cpu: System.schedulers_online(),
           memory_bytes: number(fields["memory"], 64..1_048_576, 8_192) * 1_048_576,
           storage_bytes: number(fields["storage"], 16..1_048_576, 4_096) * 1_048_576,
           network: if(engine == "worktree", do: "host", else: "guest"),
           cache: "cold then warm",
           timeout_ms: number(fields["minutes"], 1..60, 20) * 60_000,
           rounds: number(fields["rounds"], 2..10, 2)
         },
         candidates: candidates,
         sources: sources,
         task: task
       }}
    end
  end

  defp revisions(clone, names) do
    Enum.reduce_while(names, {:ok, []}, fn name, {:ok, found} ->
      case revision(clone, name) do
        {:ok, revision} -> {:cont, {:ok, found ++ [revision]}}
        error -> {:halt, error}
      end
    end)
  end

  # A name of the owner is never an option of Git.
  defp revision(clone, name) do
    with true <- name =~ ~r"\A[A-Za-z0-9][A-Za-z0-9/_.-]{0,199}\z",
         {text, 0} <- git(clone, ["rev-parse", "--verify", "--quiet", name <> "^{commit}"]) do
      {:ok, String.trim(text)}
    else
      _ -> {:error, "The clone has no revision #{String.slice(name, 0, 60)}. Fetch it first."}
    end
  end

  # The host class: the same system and processor give the same class.
  defp host do
    {family, name} = :os.type()
    "#{family}-#{name}-#{System.schedulers_online()}cpu"
  end

  # The digest of what the host uses to run the plan: the system, and the version of mise.
  defp host_digest do
    mise =
      case Command.run(["mise", "--version"], timeout: 30) do
        {text, 0} -> String.trim(text)
        _ -> "no mise"
      end

    :crypto.hash(:sha256, "#{:erlang.system_info(:system_architecture)} #{mise}")
    |> Base.encode16(case: :lower)
  end

  # The digest of the image of the guests. Tart keeps a pulled image in a folder with the name of its digest.
  # For another engine, the digest is the one of the names of the engine and of its image.
  defp image_digest do
    engine = Koba.Sandbox.Engine.current()

    image =
      if engine == Koba.Sandbox.Tart,
        do: engine.image(),
        else: "#{engine.name()} #{engine.image()}"

    path = Path.join([Work.home(), ".tart", "cache", "OCIs", String.replace(image, ":", "/")])

    with {:ok, target} <- File.read_link(path),
         [_, digest] <- Regex.run(~r/sha256:([0-9a-f]{64})\z/, target) do
      digest
    else
      _ -> :crypto.hash(:sha256, image) |> Base.encode16(case: :lower)
    end
  end

  defp number(text, range, default) do
    case Integer.parse(to_string(text || "")) do
      {number, ""} -> if number in range, do: number, else: default
      _ -> default
    end
  end

  ## Work

  @doc "The plan of a comparison, as `Koba.Sandbox.plan/3` made it at the start."
  def plan(%Comparison{} = comparison) do
    Sandbox.plan(
      String.to_existing_atom(comparison.mode),
      term(comparison.spec),
      term(comparison.candidates)
    )
  end

  @doc "The saved results, in the order of their end."
  def rows(%Comparison{rows: nil}), do: []
  def rows(%Comparison{rows: rows}), do: term(rows)

  @doc "The report: correctness first, then each measurement by itself. It never has a winner."
  def report(%Comparison{} = comparison) do
    with {:ok, plan} <- plan(comparison), do: {:ok, plan, Sandbox.report(plan, rows(comparison))}
  end

  @doc "If the trials of this comparison work now in this Koba."
  def working?(%Comparison{id: id}), do: :global.whereis_name({__MODULE__, id}) != :undefined

  @doc "Goes on with a comparison that a restart stopped. A trial with a result does not run again."
  def continue(%Comparison{state: state} = comparison) when state in ~w(running stopped) do
    with {:ok, plan} <- plan(comparison) do
      if working?(comparison) do
        {:error, "This comparison works already."}
      else
        go(change(comparison, state: "running", message: nil), plan)
        :ok
      end
    end
  end

  def continue(_comparison), do: {:error, "This comparison ended."}

  @doc "Stops after the trial that works now. Its results stay."
  def stop(%Comparison{state: "running"} = comparison) do
    change(comparison, state: "stopped", message: "The owner stopped the comparison.")
    :ok
  end

  def stop(_comparison), do: {:error, "This comparison does not work now."}

  defp go(comparison, plan) do
    Task.Supervisor.start_child(Koba.Work.Programs, fn ->
      # One process for one comparison. A second one ends at once.
      if :global.register_name({__MODULE__, comparison.id}, self()) == :yes do
        if comparison.engine != "synthetic" do
          {:ok, clone} = Work.folder(comparison.repository)
          input = %{clone: clone, sources: comparison.sources, task: comparison.task}

          if comparison.engine == "worktree",
            do: Worktree.prepare(plan.key, input),
            else:
              MachineTrial.prepare(plan.key, Map.put(input, :repository, comparison.repository))
        end

        trials(comparison.id, plan, provider(comparison.engine))
      end
    end)
  end

  defp provider("synthetic"), do: Synthetic
  defp provider("worktree"), do: Worktree
  defp provider(_machine_engine), do: MachineTrial

  # One trial at a time, and each result goes to the database before the next trial starts. One failure
  # does not stop the others.
  defp trials(id, plan, provider) do
    comparison = Repo.get(Comparison, id)
    saved = rows(comparison)
    done = MapSet.new(saved, & &1.id)

    case Enum.find(plan.trials, &(&1.id not in done)) do
      _ when comparison.state != "running" ->
        :ok

      nil ->
        change(comparison, state: "done", finished_at: DateTime.utc_now())

      trial ->
        # The limits are in the trial, so they are set before it starts.
        {:ok, [row]} = one(plan, trial, provider)
        fresh = Repo.get(Comparison, id)

        fresh
        |> Ecto.Changeset.change(
          rows: :erlang.term_to_binary(rows(fresh) ++ [row]),
          changed_at: DateTime.utc_now()
        )
        |> Repo.update!()

        broadcast()
        trials(id, plan, provider)
    end
  end

  defp one(plan, trial, provider) do
    case Sandbox.run(%{plan | trials: [trial]}, provider, []) do
      %{rows: rows} -> {:ok, rows}
      {:error, _} = error -> error
    end
  end

  ## Select and clean

  @doc """
  The owner selects a candidate. Koba refuses a comparison with different conditions, a candidate with a
  failed check, and each selection before the last trial. Koba keeps the difference from the control, and
  then removes the disposable folders.
  """
  def select(%Comparison{state: "done"} = comparison, candidate) do
    with {:ok, _plan, report} <- report(comparison),
         summary when summary != nil <-
           Enum.find(report.summaries, &(&1.candidate.id == candidate)) do
      cond do
        report.reason == :mismatch ->
          {:error,
           "The trials did not have the same conditions, so no candidate can be selected."}

        summary.passed != summary.trials or summary.trials == 0 ->
          {:error,
           "This candidate passed #{summary.passed} of #{summary.trials} trials. Koba selects no candidate " <>
             "with a failed check, also when it is faster."}

        true ->
          comparison =
            change(comparison, selected: candidate, patch: patch(comparison, candidate))

          clean(comparison)
          {:ok, get(comparison.id)}
      end
    else
      nil -> {:error, "This comparison has no such candidate."}
      error -> error
    end
  end

  def select(_comparison, _candidate),
    do: {:error, "Select a candidate after the last trial of the comparison."}

  # The difference of the candidate from the control, as a text that stays after the clean-up.
  defp patch(%Comparison{engine: engine} = comparison, candidate) when engine != "synthetic" do
    with {:ok, clone} <- Work.folder(comparison.repository),
         {text, 0} <-
           git(clone, ["diff", comparison.sources["control"], comparison.sources[candidate]]) do
      if byte_size(text) > @patch,
        do:
          "The difference has #{byte_size(text)} bytes. Its revision is #{comparison.sources[candidate]}.",
        else: text
    else
      _ -> "Koba could not read the difference. Its revision is #{comparison.sources[candidate]}."
    end
  end

  defp patch(_comparison, candidate),
    do: "Synthetic data. The candidate #{candidate} has no real patch."

  @doc "The difference of a candidate from the control now, for the page. Nil for the control."
  def difference(%Comparison{engine: engine} = comparison, candidate)
      when candidate != "control" and engine != "synthetic" do
    with {:ok, clone} <- Work.folder(comparison.repository),
         {text, 0} <-
           git(clone, [
             "diff",
             "--stat",
             comparison.sources["control"],
             comparison.sources[candidate]
           ]) do
      String.trim_trailing(text)
    else
      _ -> nil
    end
  end

  def difference(_comparison, _candidate), do: nil

  @doc """
  Removes the folders of the trials. A folder stays when it has work that is in no commit, when a trial
  still works, and when Koba did not make it. `retained` then says what stayed and why. The recovered bytes
  are the difference of two measurements.
  """
  def clean(%Comparison{} = comparison) do
    with {:ok, plan} <- plan(comparison) do
      active? = working?(comparison)
      clone = clone(comparison)

      results =
        for trial <- plan.trials, comparison.engine == "worktree" do
          folder = Worktree.folder(trial.id)
          remove(folder, clone, active?, trial, comparison.selected)
        end

      if clone, do: git(clone, ~w(worktree prune))
      Worktree.forget(plan.key)
      File.rmdir(Path.dirname(Worktree.folder(hd(plan.trials).id)))

      recovered = results |> Enum.map(& &1["recovered_bytes"]) |> Enum.filter(&is_integer/1)

      change(comparison,
        retained: Enum.filter(results, &(&1["action"] == "keep")),
        recovered_bytes: if(recovered == [], do: nil, else: Enum.sum(recovered)),
        cleaned_at: DateTime.utc_now()
      )

      :ok
    end
  end

  defp clone(%Comparison{engine: "worktree", repository: repository}) do
    case Work.folder(repository) do
      {:ok, clone} -> clone
      _ -> nil
    end
  end

  defp clone(_comparison), do: nil

  defp remove(folder, clone, active?, trial, selected) do
    exists? = File.dir?(folder)
    # Only a folder below the folder of Koba is one that Koba made.
    owned? = String.starts_with?(Path.expand(folder), Worktree.root() <> "/")
    unique? = exists? and changed?(folder)
    before = if exists?, do: Worktree.disk(folder)

    decision =
      Sandbox.retention(%{
        owned: owned?,
        active: active?,
        unique: unique?,
        # The revision of a trial is a commit of the clone, and the report is in the database.
        transferred: clone != nil,
        archived: true,
        selected: trial.candidate.id == selected
      })

    base = %{"trial" => trial.id, "candidate" => trial.candidate.id, "folder" => folder}

    cond do
      not exists? ->
        Map.merge(base, %{"action" => "gone", "reason" => nil, "recovered_bytes" => nil})

      decision.action == :keep ->
        Map.merge(base, %{
          "action" => "keep",
          "reason" => to_string(decision.reason),
          "recovered_bytes" => nil
        })

      true ->
        git(clone, ["worktree", "remove", "--force", folder])
        gone? = not File.dir?(folder)

        measured =
          Sandbox.retention(%{
            owned: true,
            active: false,
            unique: false,
            transferred: true,
            archived: true,
            deleted: gone?,
            before_bytes: before,
            after_bytes: if(gone?, do: 0)
          })

        Map.merge(base, %{
          "action" => if(gone?, do: "collected", else: "keep"),
          "reason" => if(gone?, do: nil, else: "remove_failed"),
          "recovered_bytes" => measured.recovered_bytes
        })
    end
  end

  # A changed or new file that Git does not ignore is work that is in no commit.
  defp changed?(folder) do
    case git(folder, ~w(status --porcelain)) do
      {"", 0} -> false
      _ -> true
    end
  end

  @doc "The words for the reason of a folder that stayed."
  def reason_text("unknown_owner"), do: "Koba did not make this folder."
  def reason_text("active"), do: "A trial still works."
  def reason_text("unpublished"), do: "It has a changed or new file that is in no commit."

  def reason_text("unconfirmed_transfer"),
    do: "Koba does not know the clone that has its revision."

  def reason_text("missing_archive"), do: "The report is not saved."
  def reason_text("remove_failed"), do: "Git could not remove it."
  def reason_text(_), do: "Not known."

  defp change(comparison, changes) do
    comparison =
      comparison
      |> Ecto.Changeset.change(Keyword.put(changes, :changed_at, DateTime.utc_now()))
      |> Repo.update!()

    broadcast()
    comparison
  end

  defp term(binary), do: :erlang.binary_to_term(binary)

  defp blank(nil), do: nil

  defp blank(text) do
    case String.trim(to_string(text)) do
      "" -> nil
      text -> text
    end
  end

  defp git(folder, arguments),
    do: Command.run(["git", "--no-optional-locks", "-C", folder | arguments], timeout: 300)
end
