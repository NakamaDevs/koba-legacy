defmodule Mix.Tasks.Koba.Workflow do
  @shortdoc "Preview a workflow or run the local Koba checks"

  @moduledoc """
  A preview does not start Koba or write to the database.

      mix koba.workflow --demo
      mix koba.workflow --plan example.json

  To commit the decisions in the local database, add `--run`. The database must
  have the Koba migrations. Run the same plan again to resume from its last batch.
  To see the history, use the ID from the output.

      mix koba.workflow --demo --run
      mix koba.workflow --history ID

  To check this checkout, use the fixed Koba profile.

      mix koba.workflow --check koba
      mix koba.workflow --check koba --ticket 140

  This profile checks the selected Git diff, Elixir format and K65 criteria.
  It does not accept commands or paths. The task starts no work server, connector or model.

      mix koba.workflow --sdlc
      mix koba.workflow --sdlc --status

  The first command checks this checkout, runs the fixed upload example and
  reconciles a lost reply from the local test destination. Repeat it to resume.
  The second command reads the result. No external delivery occurs.
  """

  use Mix.Task
  alias Koba.{Repo, ServerMode, Workflow}

  @impl true
  def run(arguments) do
    Mix.Task.run("app.config")

    {options, []} =
      OptionParser.parse!(arguments,
        strict: [
          demo: :boolean,
          plan: :string,
          run: :boolean,
          history: :string,
          check: :string,
          ticket: :integer,
          sdlc: :boolean,
          status: :boolean
        ]
      )

    result =
      case options do
        [sdlc: true] ->
          connect()
          Workflow.run_sdlc()

        [sdlc: true, status: true] ->
          connect()
          Workflow.sdlc()

        [check: "koba"] ->
          connect()
          Workflow.check(:koba)

        [check: "koba", ticket: number] when number > 0 ->
          connect()
          Workflow.check(:koba, number)

        [history: id] ->
          connect()
          Workflow.history(id)

        _ ->
          plan = plan(Keyword.delete(options, :run))

          if options[:run] do
            connect()
            Workflow.run(plan)
          else
            Workflow.preview(plan)
          end
      end

    case result do
      {:ok, data} ->
        Mix.shell().info(Jason.encode!(data, pretty: true))
        if options[:check] && data["status"] != "passed", do: Mix.raise("A local check failed.")

      {:error, reason} when is_atom(reason) ->
        Mix.raise("Workflow error " <> Atom.to_string(reason))

      {:error, _} ->
        Mix.raise("Koba could not read or save this workflow.")
    end
  end

  defp plan(demo: true), do: Workflow.demo()

  defp plan(plan: path) do
    with {:ok, data} <- File.read(path), {:ok, plan} <- Jason.decode(data) do
      plan
    else
      _ -> Mix.raise("Give a readable JSON plan.")
    end
  end

  defp plan(_), do: Mix.raise("Use --demo, --plan FILE or --history ID.")

  defp connect do
    if ServerMode.on?() or ServerMode.read(System.get_env(), Mix.env()) != {:ok, nil} do
      Mix.raise(ServerMode.text())
    end

    # Keep stdout valid JSON and keep stored values out of query logs.
    Logger.configure(level: :warning)

    for app <- [:ecto_sql, :postgrex, :jido] do
      {:ok, _} = Application.ensure_all_started(app)
    end

    {:ok, _} = Repo.start_link()
    {:ok, _} = Koba.Jido.start_link()
  end
end
