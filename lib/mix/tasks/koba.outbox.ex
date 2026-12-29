defmodule Mix.Tasks.Koba.Outbox do
  @shortdoc "Reconcile a lost reply with the local test destination"
  @moduledoc """
  Use a database with the Koba migrations. These commands create only test records.

      mix koba.outbox --demo
      mix koba.outbox --resume

  The first command saves a simulated receipt and loses the reply.
  The next process reads it and confirms the operation without another write.
  """

  use Mix.Task
  alias Koba.{Outbox, Repo, ServerMode}

  @impl true
  def run(arguments) when arguments in [["--demo"], ["--resume"]] do
    Mix.Task.run("app.config")

    if ServerMode.on?() or ServerMode.read(System.get_env(), Mix.env()) != {:ok, nil},
      do: Mix.raise(ServerMode.text())

    Logger.configure(level: :warning)
    for app <- [:ecto_sql, :postgrex, :jido], do: {:ok, _} = Application.ensure_all_started(app)
    {:ok, _} = Repo.start_link()
    {:ok, _} = Koba.Jido.start_link()

    revision = String.duplicate("a", 40)

    policy = %{
      "workspace" => "k74-demo",
      "repositories" => %{
        "example/app" => %{
          "revision" => revision,
          "actions" => ["tracker"],
          "protected" => ["main"]
        }
      }
    }

    intent = %{
      "workspace" => "k74-demo",
      "repository" => "example/app",
      "ticket" => "1",
      "revision" => revision,
      "action" => "tracker",
      "target" => "status",
      "digest" => String.duplicate("b", 64)
    }

    mode = if arguments == ["--demo"], do: :lost_after, else: :ok

    with {:ok, _} <- Outbox.enqueue(intent, policy),
         {:ok, entries} <- Outbox.drain(policy, mode) do
      Mix.shell().info(Jason.encode!(entries, pretty: true))
    else
      {:error, reason} when is_atom(reason) ->
        Mix.raise("The pilot stopped with " <> Atom.to_string(reason))

      _ ->
        Mix.raise("The pilot stopped before the receipt.")
    end
  end

  def run(_), do: Mix.raise("Use --demo or --resume.")
end
