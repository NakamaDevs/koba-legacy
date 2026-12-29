defmodule Koba.Dependabot do
  @moduledoc """
  Solves the open Dependabot pull requests of one repository together. It is an entry of `tasks` in `koba.json`
  with the kind "dependabot". Koba makes all updates on one branch in its own copy, runs the checks, halves a
  group that fails to find the bad update, and delivers one pull request or one push with the good ones.

  A dry run does all of this in the copy and writes nothing to GitHub. A model that corrects the code for an
  update is not here yet: an attempt is a new try of the update and of the checks.
  """

  alias Koba.{ServerMode, Tasks, Workspace}
  alias Koba.Dependabot.{Delivery, Pulls, Update}
  alias Koba.Tasks.{Checks, Lanes, Program, Trace}

  @attempts 3
  @check_minutes 20

  @steps [
    {"read", "Read the pull requests of Dependabot"},
    {"branch", "Make the branch, and check the default branch"},
    {"updates", "Make the updates, and run the checks"},
    {"deliver", "Deliver"}
  ]

  def tasks do
    for %{"kind" => "dependabot"} = entry <- Workspace.config()["tasks"] do
      mode =
        if entry["dry_run"],
          do: "It is a dry run: it writes nothing to GitHub.",
          else: "It delivers as the repository says."

      Map.merge(entry, %{
        "about" =>
          "Solves the Dependabot pull requests of #{entry["repository"]} with one pull request. #{mode}",
        "steps" => @steps,
        "source" => "lib/koba/dependabot.ex",
        "page" => "/dependabot/#{entry["id"]}"
      })
    end
  end

  def find(id), do: Enum.find(tasks(), &(&1["id"] == id))

  def folder, do: Path.join(to_string(:filename.basedir(:user_cache, "koba")), "dependabot")
  defp copy(repository), do: Path.join(folder(), String.replace(repository, "/", "--"))
  defp lane(repository), do: {:copy, "dependabot " <> repository}

  def dry?(task, run), do: task["dry_run"] == true or (run.choice || %{})["dry_run"] == true

  def run(run, task) do
    if ServerMode.on?(),
      do: {:error, ServerMode.text()},
      else: Lanes.run(lane(task["repository"]), fn -> work(run, task) end)
  end

  defp work(run, task) do
    repository = task["repository"]
    dry? = dry?(task, run)
    last = last(task["id"])

    with {:ok, _, {branch, updates}} <-
           Program.step(run, "read", fn _ -> read(task, last, dry?) end),
         name = "chore/dependabot-#{Date.to_iso8601(Date.utc_today())}",
         {:ok, _, checks} <-
           Program.step(run, "branch", fn _ -> branch(task, name) end),
         {:ok, _, updates} <-
           Program.step(run, "updates", fn _ -> updates(task, updates, checks) end) do
      folder = copy(repository)

      result = %{
        "signature" => signature(updates),
        "dry_run" => dry?,
        "repository" => repository,
        "default_branch" => branch,
        "branch" => name,
        "head" => Update.head(folder),
        "updates" => Enum.map(updates, &Map.drop(&1, ["files", "notes"])),
        "report" => report(updates),
        "commented" => last["commented"] || %{},
        "delivery" => "none"
      }

      Program.keep(run, result)

      case Program.step(run, "deliver", fn _ -> deliver_step(run, task, result, dry?) end) do
        {:error, text} -> {:error, text}
        _ -> :ok
      end
    else
      {:skip, text} ->
        Program.skip(run, ~w(branch updates deliver), text)
        :ok

      {:error, text} ->
        {:error, text}
    end
  end

  defp last(task_id) do
    case Program.last_result(task_id) do
      %{result: %{} = result} -> result
      _ -> %{}
    end
  end

  defp signature(updates),
    do: updates |> Enum.map(&"#{&1["number"]}:#{&1["head_sha"]}") |> Enum.sort()

  ## Read

  defp read(task, last, dry?) do
    with {:ok, branch, updates} <- Pulls.read(task["repository"]) do
      updates = Enum.map(updates, &young(&1, task["wait_days"]))
      # After a dry run, a real run has work with the same updates.
      same? = signature(updates) == last["signature"] and (dry? or last["dry_run"] != true)

      cond do
        updates == [] ->
          {:skip, "Dependabot has no open pull request"}

        same? and last["delivery"] != "failed" ->
          {:skip, "There is no new update since the last run"}

        true ->
          {:ok, "#{length(updates)} pull requests", {branch, updates}}
      end
    end
  end

  # A new version waits some days, because a bad release is often taken back. A security correction does not wait.
  defp young(%{"state" => "open", "security" => false} = update, days) when days > 0 do
    with {:ok, time, _} <- DateTime.from_iso8601(update["created_at"] || ""),
         true <- DateTime.diff(DateTime.utc_now(), time, :day) < days do
      %{update | "state" => "waits", "reason" => "The update is younger than #{days} days"}
    else
      _ -> update
    end
  end

  defp young(update, _days), do: update

  ## Branch

  # `Checks.run/5` gets the newest default branch into the copy, gets the packages, and runs the checks one time
  # without an update. A failure there is not the failure of an update.
  defp branch(task, name) do
    repository = task["repository"]
    folder = copy(repository)

    result =
      Checks.run(repository, task["checks"], DateTime.utc_now(), fn _ -> :ok end,
        folder: folder()
      )

    failed = Enum.find(result["results"] || [], &(&1["state"] == "failed"))

    cond do
      result["error"] ->
        {:error, result["error"]}

      failed ->
        {:error, "The check #{failed["name"]} fails on the default branch without an update"}

      true ->
        case Update.git(folder, ["checkout", "--quiet", "--force", "-B", name]) do
          {_, 0} ->
            checks = for check <- result["results"] || [], do: check["name"]

            text =
              if checks == [],
                do: "The repository has none of these checks",
                else: "#{length(checks)} checks pass"

            {:ok, text, checks}

          {output, _} ->
            {:error, "Koba could not make the branch: " <> Checks.short(output)}
        end
    end
  end

  ## Updates

  defp updates(task, updates, checks) do
    context = %{folder: copy(task["repository"]), checks: checks}
    {open, others} = Enum.split_with(updates, &(&1["state"] == "open"))
    {majors, small} = Enum.split_with(open, & &1["major"])
    {urgent, usual} = Enum.split_with(small, & &1["security"])

    # A security correction is first. A change of the first number goes alone, after the others.
    done =
      try_group(urgent, context) ++
        try_group(usual, context) ++
        Enum.flat_map(Enum.sort_by(majors, &(!&1["security"])), &try_group([&1], context))

    all = Enum.sort_by(done ++ others, & &1["number"])
    good = Enum.count(all, &(&1["state"] == "updated"))
    {:ok, "#{good} of #{length(all)} updated", all}
  end

  defp try_group([], _context), do: []

  defp try_group(group, context) do
    base = Update.head(context.folder)
    {applied, refused} = make(group, context)

    case applied != [] && checks(context) do
      false ->
        refused

      :ok ->
        Enum.map(applied, &%{&1 | "state" => "updated", "reason" => nil}) ++ refused

      {:failed, name} when length(applied) == 1 ->
        again(hd(applied), base, context, name, 2) ++ refused

      {:failed, _name} ->
        # One half at a time finds the update that breaks the checks.
        reset(context, base)
        {first, second} = Enum.split(applied, div(length(applied), 2))
        try_group(first, context) ++ try_group(second, context) ++ refused
    end
  end

  defp make(group, context) do
    {applied, refused} =
      Enum.reduce(group, {[], []}, fn update, {applied, refused} ->
        case Update.apply(update, context.folder) do
          :ok ->
            {[update | applied], refused}

          {:error, reason} ->
            {applied, [%{update | "state" => "not_updated", "reason" => reason} | refused]}
        end
      end)

    {Enum.reverse(applied), Enum.reverse(refused)}
  end

  defp again(update, base, context, name, attempt) when attempt > @attempts do
    reset(context, base)
    reason = "The check #{name} fails with this update, after #{@attempts} attempts"
    [%{update | "state" => "not_updated", "reason" => reason}]
  end

  defp again(update, base, context, name, attempt) do
    reset(context, base)

    with {[_], []} <- make([update], context), :ok <- checks(context) do
      [%{update | "state" => "updated", "reason" => nil}]
    else
      {:failed, name} -> again(update, base, context, name, attempt + 1)
      {[], [refused]} -> [refused]
      _ -> again(update, base, context, name, attempt + 1)
    end
  end

  defp reset(context, base) do
    Update.git(context.folder, ["reset", "--quiet", "--hard", base])
    Update.clean(context.folder)
  end

  # The failure of a check is a result here, and no error of the task, so its piece is not a failure.
  defp checks(context) do
    Enum.find_value(context.checks, :ok, fn name ->
      Lanes.run("checks", fn ->
        Trace.span("try", "mise run " <> name, fn log ->
          {output, status} =
            Checks.mise(context.folder, ["mise", "run", name], @check_minutes * 60, nil, log)

          value = if status == 0, do: nil, else: {:failed, name}
          {value, log: output, attributes: %{"exit status" => status}}
        end)
      end)
    end)
  end

  ## Delivery

  defp deliver_step(run, task, result, dry?) do
    rules = Delivery.rules(copy(task["repository"]), result["default_branch"])
    work? = Enum.any?(result["updates"], &(&1["state"] in ~w(updated not_updated replaced)))

    cond do
      dry? ->
        Program.keep(run, %{"delivery" => "dry_run"})
        {:skip, "Dry run: Koba wrote nothing to GitHub. The branch is in the copy of Koba"}

      not work? ->
        Program.keep(run, %{"delivery" => "nothing"})
        {:skip, "There is nothing to deliver"}

      rules.deploys? ->
        Program.keep(run, %{"delivery" => "waits"})

        {:skip,
         "A merge starts a deployment in this repository. Press Deliver on the page of the task"}

      true ->
        sent = Delivery.deliver(task["repository"], copy(task["repository"]), result)
        Program.keep(run, sent)

        if sent["delivery"] == "failed",
          do: {:error, sent["delivery_error"]},
          else: {:ok, delivered(sent)}
    end
  end

  defp delivered(%{"delivery" => "pull_request", "pull_request" => url}),
    do: "Pull request: #{url}"

  defp delivered(%{"delivery" => "pushed"}), do: "Pushed to the default branch"
  defp delivered(_sent), do: "No update to deliver. The reasons are on the pull requests"

  @doc """
  Delivers the branch of the last run, after the owner pressed the button. It is only for a run that waits,
  because a merge starts a deployment. Gives `{:ok, :started}` or `{:error, text}`.
  """
  def deliver(task) do
    case Program.last_result(task["id"]) do
      %{result: %{"delivery" => "waits"} = result} = run ->
        Program.keep(run, %{"delivery" => "delivers"})

        Task.Supervisor.start_child(Koba.Tasks.Runs, fn ->
          Lanes.run(lane(task["repository"]), fn ->
            Program.keep(run, send_branch(task, result))
          end)
        end)

        {:ok, :started}

      _ ->
        {:error, "No run of this task waits for a delivery"}
    end
  end

  # The copy must still have the commits that the checks saw.
  defp send_branch(task, result) do
    folder = copy(task["repository"])

    with {_, 0} <- Update.git(folder, ["checkout", "--quiet", "--force", result["branch"]]),
         true <- Update.head(folder) == result["head"] do
      Delivery.deliver(task["repository"], folder, result)
    else
      _ ->
        %{
          "delivery" => "failed",
          "delivery_error" =>
            "The copy of Koba does not have the branch of this run any more. Run the task again"
        }
    end
  end

  ## Report

  @doc "The text of the pull request: what is updated, what is not with the reason, and what a person decides."
  def report(updates) do
    by = Enum.group_by(updates, & &1["state"])
    decide = Enum.filter(by["not_updated"] || [], & &1["major"])

    [
      section("Updated", by["updated"], fn _ -> nil end),
      section("Not updated", (by["not_updated"] || []) ++ (by["waits"] || []), & &1["reason"]),
      section("Replaced by a newer update", by["replaced"], & &1["reason"]),
      section("A person must decide", decide, fn _ ->
        "The first number of the version changes, and the checks fail"
      end),
      "Koba made each update itself on one branch and ran the checks of the repository."
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp section(_title, empty, _reason) when empty in [nil, []], do: nil

  defp section(title, updates, reason) do
    lines =
      for update <- updates do
        name =
          if update["package"],
            do: "#{update["package"]} from #{update["from"]} to #{update["to"]}",
            else: "pull request"

        notice = if update["advisory"], do: " Security correction: #{update["advisory"]}."
        about = if text = reason.(update), do: " #{text}."
        "- #{name} (##{update["number"]}).#{notice}#{about}"
      end

    "## #{title}\n\n#{Enum.join(lines, "\n")}"
  end

  ## For the page

  @doc "The newest result of a task with its run, or nil."
  def view(task_id) do
    with %{} = run <- Program.last_result(task_id), do: %{run: run, result: run.result}
  end

  def start(task, dry?), do: Tasks.start(task, if(dry?, do: %{"dry_run" => true}))

  def code(task, "read"),
    do: "GraphQL: the open pull requests of dependabot in #{task["repository"]}"

  def code(task, "branch"),
    do:
      "git fetch https://github.com/#{task["repository"]}.git HEAD\ngit checkout -B chore/dependabot-<date>\nmise run <each check>"

  def code(_task, "updates"),
    do:
      "# For each update, by its ecosystem, for example:\nmix deps.update <package>\nnpm install <package>@<version> --package-lock-only\ngit commit\n# Then: mise run <each check>. After a failure, one half at a time."

  def code(_task, "deliver"),
    do:
      "# As .nakama/delivery.json says:\ngit push origin HEAD:refs/heads/chore/dependabot-<date>\nPOST /repos/<owner>/<name>/pulls"

  def code(_task, _key), do: nil
end
