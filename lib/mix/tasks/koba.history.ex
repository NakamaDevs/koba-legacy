defmodule Mix.Tasks.Koba.History do
  @shortdoc "Moves the runs, decisions, and measurements of one Koba to another"

  @moduledoc """
  Moves the history of the local Koba to the server one time. See `Koba.History`.

      mix koba.history counts
      mix koba.history export FILE
      mix koba.history import FILE

  `export` writes a file and does not change the runs. `import` adds the rows of a file to the database of
  this Koba, and a second import makes no copy of a row. `counts` shows the rows of each table, so that you
  can compare the two sides. The file has the text of the runs: keep it private, and remove it after the move.

  The task uses the database of the environment, as `DATABASE_URL` or the configuration says.
  """
  use Mix.Task

  alias Koba.History

  @impl true
  def run(arguments) do
    case arguments do
      ["counts"] ->
        start()
        print(History.counts())

      ["export", path] ->
        start()
        {:ok, counts} = History.export(path)
        print(counts)
        Mix.shell().info("\nWrote #{path}. The database did not change.")

      ["import", path] ->
        if !File.regular?(path), do: Mix.raise("There is no file #{path}")
        start()

        case History.import(path) do
          {:ok, counts} ->
            for {table, count} <- Enum.sort(counts) do
              Mix.shell().info(
                "#{String.pad_trailing(table, 16)} #{count.file} in the file, #{count.added} added, " <>
                  "#{count.there} there already, #{count.left_out} left out"
              )
            end

            Mix.shell().info("\nIn this database now:")
            print(History.counts())

          {:error, message} ->
            Mix.raise(to_string(message))
        end

      _ ->
        Mix.raise("Use: mix koba.history counts | export FILE | import FILE")
    end
  end

  # Only the repo, so that no part of Koba starts work.
  defp start do
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = Application.ensure_all_started(:postgrex)
    {:ok, _} = Koba.Repo.start_link(pool_size: 2)
  end

  defp print(counts) do
    for {table, count} <- Enum.sort(counts),
        do: Mix.shell().info("#{String.pad_trailing(table, 16)} #{count}")
  end
end
