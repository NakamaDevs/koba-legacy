defmodule Koba.Release do
  @moduledoc """
  The commands of a release, where Mix is not there. See `docs/specs/k37-run-on-a-server.md`.

      bin/koba eval Koba.Release.migrate
  """

  @app :koba

  @doc """
  Runs the new migrations, and starts no part of Koba. It refuses a database that a newer version changed,
  because this version cannot know what is different there.
  """
  def migrate do
    :ok = load()

    for repo <- Application.fetch_env!(@app, :ecto_repos) do
      check_address(Application.fetch_env!(@app, repo)[:url])

      {:ok, _versions, _started} =
        Ecto.Migrator.with_repo(repo, fn repo ->
          refuse_newer(Ecto.Migrator.migrated_versions(repo) -- versions())
          Ecto.Migrator.run(repo, folder(), :up, all: true)
        end)
    end

    :ok
  end

  defp load do
    case Application.load(@app) do
      {:error, {:already_loaded, @app}} -> :ok
      result -> result
    end
  end

  # The error of Ecto shows the complete address with its password. With a special character in the password, a
  # part of it can also look like the host.
  defp check_address(url) do
    if url && !(url =~ ~r{\A[a-z]+://([^/?#@]+@)?[^/?#@]+/[^/?#@]+(\?[^#@]*)?\z}) do
      raise "DATABASE_URL is not correct. A password in it can have only letters and digits, or each other " <>
              "character must be encoded. Nothing changed."
    end
  end

  defp refuse_newer([]), do: :ok

  defp refuse_newer(unknown) do
    raise "The database is newer than this version of Koba, so nothing changed. It has these unknown " <>
            "migrations: #{Enum.join(Enum.sort(unknown), ", ")}. Restore the backup of this version " <>
            "first, or use the newer version. See docs/server.md."
  end

  defp versions do
    for file <- Path.wildcard(Path.join(folder(), "*.exs")),
        {version, "_" <> _} <- [Integer.parse(Path.basename(file))],
        do: version
  end

  defp folder, do: Application.app_dir(@app, "priv/repo/migrations")
end
