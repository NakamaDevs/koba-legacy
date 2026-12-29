defmodule Koba.Projects do
  @moduledoc """
  What each project has, and what it does not have: a thread in Discord, its trackers, documentation, a public
  API, runners, the policy files, and an entry in the catalog of the owner. See issue 93.

  A project is a repository of `koba.json`. Each item has one of four answers: `:yes`, `:no`,
  `:not_wanted`, and `:unknown`. "Not known" is never "no". Each answer has its source and the time of the
  check. This module only reads. `Koba.Projects.Setup` fills the gaps.

  The items are data. `setup.items` in `koba.json` changes one, or adds one that looks for files.
  """

  alias Koba.{Groups, Workspace}
  alias Koba.Notices.Discord
  alias Koba.Projects.{Files, Scan}

  @items [
    %{"id" => "discord", "name" => "Discord thread", "check" => "discord"},
    %{"id" => "github_issues", "name" => "GitHub issues", "check" => "github_issues"},
    %{"id" => "linear", "name" => "Linear project", "check" => "linear"},
    %{
      "id" => "documentation",
      "name" => "Documentation",
      "check" => "files",
      "files" => ["README*", "docs/"]
    },
    %{
      "id" => "public_api",
      "name" => "Public API",
      "check" => "files",
      "files" => ~w(**/openapi.yaml **/openapi.yml **/openapi.json **/swagger.yaml **/swagger.yml
        **/swagger.json **/schema.graphql **/*.proto docs/api/ docs/api.md)
    },
    %{
      "id" => "runners",
      "name" => "Runners",
      "check" => "files",
      "files" => [".github/workflows/*.yml", ".github/workflows/*.yaml"]
    },
    %{
      "id" => "policy",
      "name" => "Policy",
      "check" => "files",
      "files" =>
        ~w(CODEOWNERS .github/CODEOWNERS docs/CODEOWNERS SECURITY.md .branch-policy AGENTS.md)
    },
    %{"id" => "catalog", "name" => "Catalog of the owner", "check" => "catalog"}
  ]

  @doc "The items of the list: the ones of Koba, with the changes and the new ones of `koba.json`."
  def items(config) do
    own = get_in(config, ["setup", "items"]) || []
    ids = Enum.map(@items, & &1["id"])

    changed =
      for item <- @items do
        Map.merge(item, Enum.find(own, %{}, &(&1["id"] == item["id"])))
      end

    new =
      for item <- own, item["id"] not in ids do
        Map.merge(%{"name" => item["id"], "check" => "files", "files" => []}, item)
      end

    changed ++ new
  end

  @doc "The files that each item with files found in the paths of a repository, by the ID of the item."
  def found(config, paths) do
    for %{"check" => "files"} = item <- items(config), into: %{} do
      patterns = item["files"] || []

      {item["id"],
       paths
       |> Enum.filter(fn path -> Enum.any?(patterns, &Files.fits?(path, &1)) end)
       |> Enum.take(5)}
    end
  end

  @doc """
  One row for each project, with one cell for each item, and the number of the items that are missing.
  `missing?: true` gives only the projects with a gap.
  """
  def report(options \\ []) do
    workspace = Workspace.report()
    config = workspace.config
    items = items(config)
    scans = Scan.by_name()
    github = Map.new(Workspace.on_github(), &{String.downcase(&1["repository"]), &1})

    groups =
      Map.new(
        Groups.all(),
        &{String.downcase(&1.name),
         Enum.map(&1.repositories, fn name -> String.downcase(name) end)}
      )

    now = DateTime.utc_now(:second)

    context = %{
      config: config,
      scans: scans,
      github: github,
      groups: groups,
      now: now,
      github_read_at: workspace.github_read_at
    }

    rows =
      for entry <- config["repositories"] do
        cells = Enum.map(items, &Map.put(cell(&1, entry, context), :item, &1))

        %{
          repository: entry["repository"],
          private?: not Workspace.public?(entry["repository"]),
          cells: cells,
          missing: Enum.count(cells, &(&1.answer == :no)),
          unknown: Enum.count(cells, &(&1.answer == :unknown))
        }
      end

    shown = if options[:missing?], do: Enum.filter(rows, &(&1.missing > 0)), else: rows

    %{
      items: items,
      rows: shown,
      projects: length(rows),
      with_gaps: Enum.count(rows, &(&1.missing > 0)),
      missing: rows |> Enum.map(& &1.missing) |> Enum.sum(),
      config_error: workspace.config_error,
      read_at: Scan.read_at()
    }
  end

  @doc "The answer of one item for one project, by the name of the repository. Gives nil for a name that is not in `koba.json`."
  def answer(repository, item_id) do
    report = report()

    with %{} = row <-
           Enum.find(
             report.rows,
             &(String.downcase(&1.repository) == String.downcase(repository))
           ),
         %{} = cell <- Enum.find(row.cells, &(&1.item["id"] == item_id)),
         do: cell.answer
  end

  defp cell(item, entry, context) do
    if why = not_wanted(item, entry, context),
      do: %{answer: :not_wanted, source: "koba.json", at: context.now, detail: why},
      else: check(item["check"], item, entry, context)
  end

  # The choice of the owner: for this project, for a list of projects, for a group, or for all.
  defp not_wanted(item, entry, context) do
    name = String.downcase(entry["repository"])
    listed = get_in(context.config, ["setup", "not_wanted", item["id"]]) || []

    cond do
      item["id"] in (entry["not_wanted"] || []) ->
        "The owner does not want it for this project."

      "*" in listed ->
        "The owner does not want it for any project."

      Enum.any?(listed, &(String.downcase(&1) == name)) ->
        "The owner does not want it for this project."

      group = Enum.find(listed, &group?(&1, name, context.groups)) ->
        "The owner does not want it for the #{group}."

      true ->
        nil
    end
  end

  defp group?("group:" <> group, name, groups),
    do: name in Map.get(groups, String.downcase(group), [])

  defp group?(_listed, _name, _groups), do: false

  defp check("discord", _item, entry, %{config: config, now: now}) do
    case config["discord"] && Discord.place(config, entry["repository"]) do
      {:thread, name} ->
        %{
          answer: :yes,
          source: "koba.json",
          at: now,
          detail: "The thread #{name} in discord.threads."
        }

      nil ->
        %{answer: :no, source: "koba.json", at: now, detail: "koba.json has no Discord."}

      _ ->
        %{
          answer: :no,
          source: "koba.json",
          at: now,
          detail: "discord.threads has no thread with the name of this project."
        }
    end
  end

  defp check("github_issues", _item, entry, context) do
    row = context.github[String.downcase(entry["repository"])]

    cond do
      entry["github_issues"] == false ->
        %{
          answer: :not_wanted,
          source: "koba.json",
          at: context.now,
          detail: "github_issues is false for this project."
        }

      context.github_read_at == nil ->
        %{answer: :unknown, source: "GitHub", at: nil, detail: "Koba has no read of GitHub yet."}

      row == nil ->
        %{
          answer: :unknown,
          source: "GitHub",
          at: context.github_read_at,
          detail: "GitHub gave no answer for this repository."
        }

      true ->
        %{
          answer: :yes,
          source: "GitHub",
          at: context.github_read_at,
          detail: "#{row["issues"] || 0} open issues."
        }
    end
  end

  defp check("linear", _item, entry, %{now: now}) do
    case entry["linear_projects"] || [] do
      [] ->
        %{
          answer: :no,
          source: "koba.json",
          at: now,
          detail: "This project has no linear_projects."
        }

      projects ->
        %{
          answer: :yes,
          source: "koba.json",
          at: now,
          detail: Enum.map_join(projects, ", ", & &1["name"])
        }
    end
  end

  defp check("catalog", _item, _entry, _context),
    do: %{
      answer: :unknown,
      source: "Catalog",
      at: nil,
      detail: "Koba does not know where the catalog of the owner is."
    }

  defp check(_files, item, entry, context) do
    case context.scans[String.downcase(entry["repository"])] do
      nil ->
        %{
          answer: :unknown,
          source: "Files",
          at: nil,
          detail: "Koba has no read of the files. The repository needs a clone on this computer."
        }

      %{error: "" <> error} = scan ->
        %{answer: :unknown, source: "Files", at: scan.read_at, detail: error}

      scan ->
        source = "Files of commit #{scan.commit}"

        case scan.setup[item["id"]] do
          nil ->
            %{
              answer: :unknown,
              source: source,
              at: scan.read_at,
              detail: "The last read did not look for this item. Read the files again."
            }

          [] ->
            %{
              answer: :no,
              source: source,
              at: scan.read_at,
              detail: "None of: #{Enum.join(item["files"] || [], ", ")}"
            }

          paths ->
            %{answer: :yes, source: source, at: scan.read_at, detail: Enum.join(paths, ", ")}
        end
    end
  end
end
