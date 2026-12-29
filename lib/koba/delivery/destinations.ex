defmodule Koba.Delivery.Destinations do
  @moduledoc """
  The destinations of the releases of a repository, and what Koba sees at each one.

  The file `.koba/delivery.json` on the default branch of the server names them:

      {"checks": ["verify"],
       "destinations": [
         {"id": "github", "kind": "archive", "verify": "github-release"},
         {"id": "local", "kind": "server", "verify": "running"},
         {"id": "hex", "kind": "hex", "required": false, "reason": "This is not a package of Hex."}
       ]}

  A destination that does not apply has `"required": false` and its reason. `verify` says how Koba can look at the
  destination itself: `github-release` looks for the release of the version on GitHub, and `running` asks the
  command `Running:` of `.koba/release.md` for the version that answers. Without `verify`, only a receipt of a
  program can report the destination.

  After step 16 of a ticket, `record/0` saves the policy of the ticket with its evidence, so `Koba.Delivery.Targets`
  shows each destination. It then looks at each destination that waits, saves a receipt for what it saw, and never
  writes to a destination.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.{Command, ReleaseHistory, Repo, Work}
  alias Koba.Delivery.{Check, Targets}
  alias Koba.Delivery.Targets.Policy
  alias Koba.Releases.Commands
  alias Koba.Work.{Attempt, Run}

  @path ".koba/delivery.json"
  @verify ~w(github-release running)
  # Koba looks at the tickets that ended their release in this time.
  @days 30

  ## The file of the repository

  @doc "The checks and the destinations of a repository, or why Koba cannot use the file. `:none` without a file."
  def read(repository) do
    with {:ok, folder, ref} <- Commands.branch(repository) do
      case git(folder, ["show", "#{ref}:#{@path}"]) do
        {text, 0} -> parse(text)
        _ -> :none
      end
    end
  end

  @doc false
  def parse(text) do
    with {:ok, %{"destinations" => [_ | _] = list} = data} <- Jason.decode(text),
         checks = data["checks"] || ["verify"],
         true <- Enum.all?(list, &is_map/1) do
      destinations = Enum.map(list, &destination/1)
      methods = for item <- list, item["verify"], into: %{}, do: {item["id"], item["verify"]}

      probe = %{
        "repository" => "a/b",
        "number" => "1",
        "revision" => String.duplicate("0", 40),
        "version" => "0",
        "checks" => checks,
        "destinations" => destinations
      }

      cond do
        not Policy.valid?(probe) ->
          wrong(
            "has a destination or a check that Koba cannot use. A destination needs `id` and `kind`, and one that does not apply needs `\"required\": false` and a `reason`"
          )

        Enum.any?(methods, fn {_id, method} -> method not in @verify end) ->
          wrong("has a `verify` that Koba does not know. It can be #{Enum.join(@verify, " or ")}")

        true ->
          {:ok, %{checks: checks, destinations: destinations, verify: methods}}
      end
    else
      _ -> wrong("is not JSON with a list `destinations`")
    end
  end

  defp destination(item) do
    required = item["required"] != false
    row = %{"id" => item["id"], "kind" => item["kind"], "required" => required}
    row = Map.put(row, "signature", item["signature"] == true)
    if required, do: row, else: Map.put(row, "reason", item["reason"])
  end

  defp wrong(text), do: {:error, "The file #{@path} #{text}."}

  ## After step 16

  @doc "Saves the policy of each new release of a ticket, and looks at each destination that waits."
  def record do
    since = DateTime.add(DateTime.utc_now(:second), -@days, :day)

    rows =
      Repo.all(
        from(a in Attempt,
          join: r in Run,
          on: r.id == a.run_id,
          where:
            a.step == 16 and a.state == "done" and not a.old and a.kind in ["program", "claude"],
          where: a.finished_at >= ^since,
          order_by: a.finished_at,
          select: {a, r}
        )
      )

    for {attempt, run} <- rows, do: record(attempt, run)
    :ok
  end

  defp record(attempt, run) do
    proof = attempt.proof || %{}

    cond do
      is_map(proof["delivery_policy"]) -> look(attempt, run, proof)
      policy = policy(attempt, run, proof) -> save(attempt, run, proof, policy)
      true -> :ok
    end
  end

  # The version and the commit come from the release itself, and never from a text of an agent alone.
  defp policy(attempt, run, proof) do
    handoff = attempt.handoff || %{}
    revision = proof["commit"] || (handoff["release_task"] && handoff["commit"])
    version = handoff["version"]

    with true <- is_binary(revision) and is_binary(version),
         true <- proof["status"] in [0, nil],
         {:ok, config} <- read(run.repository) do
      policy = %{
        "repository" => run.repository,
        "number" => run.number,
        "revision" => revision,
        "version" => version,
        "checks" => config.checks,
        "destinations" => config.destinations
      }

      if Policy.valid?(policy), do: policy
    else
      _ -> nil
    end
  end

  defp save(attempt, run, proof, policy) do
    proof =
      Map.merge(proof, %{
        "status" => 0,
        "commit" => policy["revision"],
        "delivery_policy" => policy,
        "delivery_receipts" => []
      })

    # Only an attempt that did not change gets the policy.
    query = from(a in Attempt, where: a.id == ^attempt.id and a.state == "done")

    query =
      if is_nil(attempt.proof),
        do: from(a in query, where: is_nil(a.proof)),
        else: from(a in query, where: a.proof == ^attempt.proof)

    case Repo.update_all(query, set: [proof: proof]) do
      {1, _} -> look(%{attempt | proof: proof}, run, proof)
      _ -> :ok
    end
  end

  # Looks at each destination that has no receipt yet. `only` limits it to one destination.
  defp look(attempt, run, proof, only \\ nil) do
    policy = proof["delivery_policy"]
    receipts = proof["delivery_receipts"] || []
    reported = MapSet.new(receipts, & &1["destination"])

    methods =
      case read(run.repository) do
        {:ok, config} -> config.verify
        _ -> %{}
      end

    new =
      for %{"required" => true, "id" => id} = destination <- policy["destinations"],
          only in [nil, id],
          method = methods[id],
          destination["kind"] != "store",
          receipt =
            seen(run.repository, policy, destination, method, MapSet.member?(reported, id)),
          do: receipt

    if new != [] do
      proof = Map.put(proof, "delivery_receipts", receipts ++ new)

      Repo.update_all(
        from(a in Attempt, where: a.id == ^attempt.id and a.proof == ^attempt.proof),
        set: [proof: proof]
      )

      Work.broadcast()
    end

    :ok
  end

  # Gives a receipt when Koba sees the version at the destination for the first time, and saves each look.
  defp seen(repository, policy, destination, method, reported?) do
    version = policy["version"]
    old = check(repository, version, destination["id"])

    if old && old.state == "verified" do
      nil
    else
      {state, text} = verify(method, repository, version)
      put(old, repository, version, destination["id"], state, text)

      with "verified" <- state,
           false <- reported?,
           {:ok, digest} <- digest(repository, policy["revision"]) do
        %{
          "id" => "#{destination["id"]}-available-1",
          "repository" => policy["repository"],
          "number" => policy["number"],
          "revision" => policy["revision"],
          "version" => version,
          "destination" => destination["id"],
          "attempt" => 1,
          "stage" => "available",
          "digest" => digest,
          "proof" => evidence(repository, policy)
        }
      else
        _ -> nil
      end
    end
  end

  # Step 16 starts only after the checks of the ticket passed, see `priv/work/gate.pl`.
  defp evidence(repository, policy) do
    checks = Map.new(policy["checks"], &{&1, "passed"})

    with {:ok, folder} <- Work.folder(repository),
         {_, 0} <- git(folder, ["cat-file", "-e", "#{policy["revision"]}:CHANGELOG.md"]) do
      %{
        "checks" => checks,
        "changelog" => "https://github.com/#{repository}/blob/#{policy["revision"]}/CHANGELOG.md"
      }
    else
      _ -> %{"checks" => checks}
    end
  end

  # The archive of the source at this commit is the package that each destination gets.
  defp digest(repository, revision) do
    script = ~s(git -C "$1" archive --format=tar "$2" | shasum -a 256)

    with {:ok, folder} <- Work.folder(repository),
         {text, 0} <- Command.run(["sh", "-c", script, "sh", folder, revision], timeout: 120),
         [digest] <- Regex.run(~r/\A[0-9a-f]{64}/, text) do
      {:ok, digest}
    else
      _ -> :error
    end
  end

  defp verify("github-release", repository, version) do
    tags = ["v" <> version, version]

    found =
      Enum.find(
        ReleaseHistory.of_repository(repository),
        &(&1.source == "release" and &1.tag in tags)
      )

    if found,
      do: {"verified", "GitHub has the release #{found.tag}."},
      else: {"pending", "Koba did not see the release of version #{version} on GitHub yet."}
  end

  defp verify("running", repository, version) do
    with {:ok, folder} <- Work.folder(repository),
         {:ok, %{"running" => command}} <- Commands.read(repository),
         {text, 0} <-
           Command.run(["sh", "-c", command], cd: folder, timeout: 60, env: Work.environment()) do
      case String.trim(text) do
        ^version -> {"verified", "Version #{version} answers on this computer."}
        "" -> {"pending", "No version answers on this computer now."}
        other -> {"pending", "Version #{String.slice(other, 0, 40)} answers on this computer."}
      end
    else
      {:ok, _commands} -> {"pending", "The file .koba/release.md has no line `Running:`."}
      {:error, text} when is_binary(text) -> {"pending", text}
      _ -> {"failed", "The command `Running:` of the repository failed."}
    end
  end

  defp verify(_method, _repository, _version),
    do: {"pending", "Koba cannot look at this destination itself."}

  ## The looks of Koba

  @doc "The look of Koba at one destination of one version, or nil."
  def check(repository, version, destination) do
    key = String.downcase(repository)

    Repo.one(
      from(c in Check,
        where: fragment("lower(?)", c.repository) == ^key,
        where: c.version == ^version and c.destination == ^destination
      )
    )
  end

  @doc "The looks at the destinations of one version, by the ID of the destination."
  def checks(_repository, nil), do: %{}

  def checks(repository, version) do
    key = String.downcase(repository)

    from(c in Check, where: fragment("lower(?)", c.repository) == ^key and c.version == ^version)
    |> Repo.all()
    |> Map.new(&{&1.destination, &1})
  end

  defp put(old, repository, version, destination, state, text) do
    (old || %Check{repository: repository, version: version, destination: destination})
    |> Ecto.Changeset.change(state: state, text: text, checked_at: DateTime.utc_now(:second))
    |> Repo.insert_or_update!()
  end

  @doc """
  Looks again at one destination of the newest release of a ticket, and at no other one. Gives the look, or why
  Koba cannot look.
  """
  def again(repository, number, destination) do
    number = to_string(number)

    found =
      Repo.one(
        from(a in Attempt,
          join: r in Run,
          on: r.id == a.run_id,
          where: r.repository == ^repository and r.number == ^number,
          where: a.step == 16 and a.state == "done" and not a.old,
          where: not is_nil(fragment("?->'delivery_policy'", a.proof)),
          order_by: [desc: a.finished_at],
          limit: 1,
          select: {a, r}
        )
      )

    with {attempt, run} <- found,
         policy = attempt.proof["delivery_policy"],
         %{"required" => true} <- Enum.find(policy["destinations"], &(&1["id"] == destination)) do
      # A new look also after a failed one. A verified one stays.
      look(attempt, run, attempt.proof, destination)

      case check(repository, policy["version"], destination) do
        nil ->
          {:error,
           "Koba cannot look at this destination itself. Its file names no `verify` for it."}

        check ->
          {:ok,
           %{
             repository: repository,
             number: number,
             destination: destination,
             version: check.version,
             state: check.state,
             text: check.text
           }}
      end
    else
      nil -> {:error, "This ticket has no release with destinations."}
      _ -> {:error, "The release of this ticket does not have this destination."}
    end
  end

  @doc "For the view of a ticket: the rows of `Koba.Delivery.Targets` with what Koba itself saw."
  def with_checks(rows, repository) do
    for row <- rows do
      check = checks(repository, row["version"] || row["candidate_version"])[row["id"]]

      cond do
        check == nil ->
          row

        # Koba saw the version there, so this is more than a report.
        check.state == "verified" and row["status"] in ~w(available reported accepted) ->
          Map.merge(row, %{"verification" => "verified", "check" => check.text})

        true ->
          Map.put(row, "check", check.text)
      end
    end
  end

  @doc "The policy of the newest release of a ticket as `Koba.Delivery.Targets` reads it."
  def report(repository, number), do: Targets.read(repository, number)

  defp git(folder, arguments),
    do: Command.run(["git", "--no-optional-locks", "-C", folder | arguments], timeout: 60)
end
