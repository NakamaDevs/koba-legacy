defmodule Koba.Dependabot.Delivery do
  @moduledoc """
  Delivers the branch with the good updates as the repository says in `.nakama/delivery.json`: a push to the
  default branch, or one pull request. It then writes the reason on each Dependabot pull request that stays
  open, and closes the ones that a newer update replaces. A dry run never comes here.
  """

  alias Koba.Dependabot.{Http, Update}
  alias Koba.Tasks.Checks

  @doc """
  How the repository wants a change: `%{push?: boolean, deploys?: boolean, route: text}`. Without the file,
  the route is a pull request.
  """
  def rules(folder, default_branch) do
    file =
      with {:ok, text} <- File.read(Path.join(folder, ".nakama/delivery.json")),
           {:ok, %{} = map} <- Jason.decode(text) do
        map
      else
        _ -> %{}
      end

    route = Enum.find_value(~w(route profile delivery mode), &(is_binary(file[&1]) && file[&1]))
    said = Enum.find_value(~w(deploys_on_merge deploy_on_merge merge_deploys), &file[&1])

    %{
      route: route || "pull request",
      push?: route == "solo" or file["push_to_default"] == true,
      deploys?: said == true or (said == nil and deploy_workflow?(folder, default_branch))
    }
  end

  # A workflow with "deploy" in its name that starts at a push to the default branch.
  defp deploy_workflow?(folder, default_branch) do
    Path.join(folder, ".github/workflows/*.{yml,yaml}")
    |> Path.wildcard(match_dot: true)
    |> Enum.any?(fn file ->
      text = File.read!(file)
      named? = Path.basename(file) =~ ~r/deploy/i or text =~ ~r/^name:.*deploy/im
      pushes? = text =~ ~r/^\s*push:/m and (text =~ default_branch or not (text =~ ~r/branches:/))
      named? and pushes?
    end)
  end

  @doc "Gives the changes of the result: `delivery`, `pull_request`, and `delivery_error`."
  def deliver(repository, folder, result) do
    rules = rules(folder, result["default_branch"])
    updated = Enum.filter(result["updates"], &(&1["state"] == "updated"))

    sent =
      cond do
        updated == [] -> %{"delivery" => "nothing"}
        rules.push? -> push(folder, result["default_branch"], "pushed")
        true -> pull_request(repository, folder, result)
      end

    if sent["delivery"] in ["failed"],
      do: sent,
      else: Map.put(sent, "commented", comments(repository, result))
  end

  defp push(folder, branch, state) do
    token = for name <- ~w(GITHUB_TOKEN GH_TOKEN), value = System.get_env(name), do: {name, value}
    login = ~w(-c credential.helper= -c) ++ ["credential.helper=!gh auth git-credential"]
    # Only the own branch of Koba can be replaced, and only when nobody changed it.
    lease = if state == "pushed", do: [], else: ["--force-with-lease"]

    case Update.git(
           folder,
           login ++ ["push", "--quiet"] ++ lease ++ ["origin", "HEAD:refs/heads/#{branch}"],
           token,
           600
         ) do
      {_, 0} ->
        %{"delivery" => state}

      {output, _} ->
        %{"delivery" => "failed", "delivery_error" => "The push failed: " <> Checks.short(output)}
    end
  end

  defp pull_request(repository, folder, result) do
    branch = result["branch"]

    with %{"delivery" => "branch"} <- push(folder, branch, "branch") do
      body = %{
        title: title(result),
        head: branch,
        base: result["default_branch"],
        body: result["report"]
      }

      [owner, _] = String.split(repository, "/")

      case Http.post("/repos/#{repository}/pulls", body) do
        {:ok, %{"html_url" => url}} ->
          %{"delivery" => "pull_request", "pull_request" => url}

        {:error, text} ->
          # The branch can have its pull request from an earlier run.
          case Http.get("/repos/#{repository}/pulls?state=open&head=#{owner}:#{branch}") do
            {:ok, [%{"number" => number, "html_url" => url} | _]} ->
              Http.patch("/repos/#{repository}/pulls/#{number}", %{body: result["report"]})
              %{"delivery" => "pull_request", "pull_request" => url}

            _ ->
              %{
                "delivery" => "failed",
                "delivery_error" => "GitHub did not open the pull request: #{text}"
              }
          end
      end
    end
  end

  defp title(result) do
    count = Enum.count(result["updates"], &(&1["state"] == "updated"))
    "build(deps): update #{count} #{if count == 1, do: "dependency", else: "dependencies"}"
  end

  # One comment for each state of a pull request: `commented` has the commit that got it.
  defp comments(repository, result) do
    before = result["commented"] || %{}

    Enum.reduce(result["updates"], before, fn update, done ->
      number = to_string(update["number"])

      cond do
        done[number] == update["head_sha"] ->
          done

        update["state"] == "replaced" ->
          text =
            "Koba closes this pull request, because the newer update ##{update["replaced_by"]} replaces it."

          Http.post("/repos/#{repository}/issues/#{number}/comments", %{body: text})
          Http.patch("/repos/#{repository}/pulls/#{number}", %{state: "closed"})
          Map.put(done, number, update["head_sha"])

        update["state"] == "not_updated" ->
          text = "Koba did not put this update in its pull request. Reason: #{update["reason"]}."
          Http.post("/repos/#{repository}/issues/#{number}/comments", %{body: text})
          Map.put(done, number, update["head_sha"])

        true ->
          done
      end
    end)
  end
end
