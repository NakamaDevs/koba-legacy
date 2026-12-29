defmodule Koba.Security.Locks do
  @moduledoc """
  Reads the packages of a lock file: the name, the version, and if the package comes from the public registry
  of its ecosystem. A package from Git, from a path, or from another registry is not public, so its name never
  goes to a public service. See issue 89.

  The names of the ecosystems are the ones of OSV.
  """

  @files %{
    "mix.lock" => "Hex",
    "package-lock.json" => "npm",
    "npm-shrinkwrap.json" => "npm",
    "pnpm-lock.yaml" => "npm",
    "yarn.lock" => "npm",
    "pubspec.lock" => "Pub",
    "Cargo.lock" => "crates.io",
    "Gemfile.lock" => "RubyGems",
    "go.sum" => "Go",
    "poetry.lock" => "PyPI",
    "uv.lock" => "PyPI",
    "Podfile.lock" => "CocoaPods",
    "composer.lock" => "Packagist"
  }

  # Koba knows the lock file, but it has no reader for it. The page says "not checked".
  @no_reader ~w(yarn.lock go.sum poetry.lock uv.lock Podfile.lock composer.lock)

  # A copy of the packages of another project is not a lock file of this repository.
  @skip ~w(node_modules deps vendor _build .dart_tool Pods build dist target)

  @doc "If a path of a repository is a lock file."
  def lock?(path) do
    is_map_key(@files, Path.basename(path)) and
      not Enum.any?(Path.split(Path.dirname(path)), &(&1 in @skip))
  end

  def ecosystem(path), do: @files[Path.basename(path)]

  @doc """
  The packages of the file as `{:ok, [%{"name", "version", "public"}]}`, or `{:error, reason}` when Koba
  cannot read this kind or this text.
  """
  def parse(path, text) do
    name = Path.basename(path)

    cond do
      name in @no_reader -> {:error, "Koba has no reader for #{name}"}
      not String.valid?(text) -> {:error, "The file is not text"}
      true -> read(name, text)
    end
  rescue
    _ -> {:error, "Koba cannot read this file"}
  end

  defp read("mix.lock", text) do
    packages =
      for line <- String.split(text, "\n"),
          [_, name, version] <-
            [Regex.run(~r/^\s*"[^"]+": \{:hex, :"?([\w.]+)"?, "([^"]+)"/, line)] do
        package(name, version, line =~ ~r/\], "hexpm", "/)
      end

    {:ok, packages}
  end

  defp read(name, text) when name in ["package-lock.json", "npm-shrinkwrap.json"] do
    with {:ok, %{} = lock} <- Jason.decode(text) do
      new =
        for {path, %{"version" => version} = entry} <- lock["packages"] || %{},
            path != "",
            is_binary(version),
            !entry["link"] do
          name = entry["name"] || path |> String.split("node_modules/") |> List.last()
          package(name, version, npm?(entry["resolved"]))
        end

      {:ok, if(new == [], do: old_npm(lock["dependencies"] || %{}), else: new)}
    else
      _ -> {:error, "The file is not valid JSON"}
    end
  end

  # A key is `/name@1.0.0`, `name@1.0.0`, or `/@scope/name/1.0.0(peer)`. A `tarball` or a `link:` is not public.
  defp read("pnpm-lock.yaml", text) do
    [_ | blocks] = String.split(text, ~r/^packages:\s*$/m, parts: 2) ++ [""]
    body = blocks |> hd() |> String.split(~r/^\S/m, parts: 2) |> hd()

    packages =
      for [_, key, rest] <- Regex.scan(~r/^  '?\/?([^\s':]+)'?:\s*\n((?:    .*\n|\s*\n)*)/m, body),
          [_, name, version] <-
            [Regex.run(~r/\A(@?[^@\/]+(?:\/[^@\/]+)?)[@\/](\d[^(_]*)/, key)] do
        package(name, version, not (rest =~ ~r/tarball:|directory:|type: git/))
      end

    {:ok, packages}
  end

  defp read("pubspec.lock", text) do
    packages =
      for [_, name, body] <- Regex.scan(~r/^  ([\w.-]+):\n((?:    .*\n?)+)/m, text),
          [_, version] <- [Regex.run(~r/^    version: "?([^"\n]+)"?/m, body)] do
        hosted? = body =~ ~r/^    source: hosted/m
        other? = body =~ ~r/url: / and not (body =~ ~r{url: "?https://pub\.(dev|dartlang\.org)})
        package(name, version, hosted? and not other?)
      end

    {:ok, packages}
  end

  defp read("Cargo.lock", text) do
    packages =
      for block <- String.split(text, "[[package]]") |> tl(),
          [_, name] <- [Regex.run(~r/^name = "([^"]+)"/m, block)],
          [_, version] <- [Regex.run(~r/^version = "([^"]+)"/m, block)] do
        package(
          name,
          version,
          block =~ ~r{^source = "registry\+https://github\.com/rust-lang/crates\.io-index"}m
        )
      end

    {:ok, packages}
  end

  # Only a `GEM` part with the public registry has public packages.
  defp read("Gemfile.lock", text) do
    packages =
      for part <- String.split(text, ~r/^(?=[A-Z])/m),
          String.starts_with?(part, "GEM"),
          public = part =~ ~r{^  remote: https://rubygems\.org/?\s*$}m,
          [_, name, version] <- Regex.scan(~r/^    ([\w.-]+) \(([^)]+)\)/m, part) do
        package(name, version, public)
      end

    {:ok, packages}
  end

  defp old_npm(dependencies) do
    Enum.flat_map(dependencies, fn {name, entry} ->
      if is_binary(entry["version"]) and entry["version"] =~ ~r/\A\d/,
        do: [
          package(name, entry["version"], npm?(entry["resolved"]))
          | old_npm(entry["dependencies"] || %{})
        ],
        else: old_npm(entry["dependencies"] || %{})
    end)
  end

  # A package of the workspace has no address.
  defp npm?("https://registry.npmjs.org/" <> _), do: true
  defp npm?("https://registry.yarnpkg.com/" <> _), do: true
  defp npm?(_), do: false

  defp package(name, version, public),
    do: %{"name" => name, "version" => String.trim(version), "public" => public == true}
end
