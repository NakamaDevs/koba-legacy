defmodule Koba.Dependencies.Scanner do
  @moduledoc """
  Finds what a repository needs, in its files: addresses in the code, names of environment variables, compose
  files, and lock files. It also reads `.koba/dependencies.json`, where a person names the rest. See issue 46.

  Each line says "found" with its file, or "named". The scanner reads only the name of an environment
  variable, never a value.

  A line is a map with text keys, because it goes to the database:
  `kind` ("repository", "service", "tool", "package", or "provides"), `name`, `how` ("found" or "named"),
  `file`, `state` ("ok", "old", or "broken"), and `problem`.
  """

  alias Koba.Projects.Files

  @named ".koba/dependencies.json"
  # The fields that a person can write for one line.
  @fields ~w(name kind why data owner when_it_stops how_we_notice address repository path variable package)

  @address ~S"https?://[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,}(:[0-9]+)?(/[A-Za-z0-9._~%/+-]*)?"

  # Texts are not code: a link in a document is not a dependency.
  @not_code ~w[:(exclude)*.md :(exclude)*.mdx :(exclude)*.txt :(exclude)docs/** :(exclude)**/docs/**
    :(exclude)test/** :(exclude)**/test/** :(exclude)**/tests/** :(exclude)**/__tests__/**
    :(exclude)CHANGELOG* :(exclude)LICENSE* :(exclude)evidence/** :(exclude)**/node_modules/**
    :(exclude)**/vendor/** :(exclude)*.snap]

  # Addresses of standards, documents, and registries. They say nothing about what the product needs.
  @noise ~r/(^|\.)(localhost|example\.(com|org|net)|w3\.org|schema\.org|json-schema\.org|apache\.org|opensource\.org|creativecommons\.org|hexdocs\.pm|hex\.pm|npmjs\.com|npmjs\.org|yarnpkg\.com|pub\.dev|crates\.io|docs\.rs|rubygems\.org|shields\.io|wikipedia\.org|stackoverflow\.com|mozilla\.org|elixir-lang\.org|erlang\.org|phoenixframework\.org|tailwindcss\.com|github\.com|githubusercontent\.com|github\.io|gitlab\.com|bitbucket\.org|keepachangelog\.com|semver\.org|conventionalcommits\.org|ietf\.org|xmlsoap\.org|purl\.org|gnu\.org|jsdelivr\.net|unpkg\.com|flutter\.dev|dart\.dev|rust-lang\.org|python\.org|nodejs\.org|typescriptlang\.org|reactjs\.org|react\.dev)$/i

  @variable ~S<(System\.(get_env|fetch_env!?)\(|process\.env\.|import\.meta\.env\.|ENV\[|ENV\.fetch\(|os\.environ(\.get\(|\[)|os\.getenv\(|os\.Getenv\(|env::var\(|fromEnvironment\(|Platform\.environment\[)["']?[A-Z][A-Z0-9_]{2,}>

  # The start of the name of a variable, and the service that it is for.
  @services [
    {"STRIPE_", "Stripe"},
    {"SENTRY_", "Sentry"},
    {"AWS_", "Amazon Web Services"},
    {"S3_", "Object storage (S3)"},
    {"OPENAI_", "OpenAI"},
    {"ANTHROPIC_", "Anthropic"},
    {"LINEAR_", "Linear"},
    {"GITHUB_", "GitHub"},
    {"GH_", "GitHub"},
    {"DISCORD_", "Discord"},
    {"SLACK_", "Slack"},
    {"SMTP_", "Mail server (SMTP)"},
    {"MAILGUN_", "Mailgun"},
    {"SENDGRID_", "SendGrid"},
    {"POSTMARK_", "Postmark"},
    {"RESEND_", "Resend"},
    {"TWILIO_", "Twilio"},
    {"DATABASE_", "Database"},
    {"POSTGRES_", "PostgreSQL"},
    {"PG", "PostgreSQL"},
    {"REDIS_", "Redis"},
    {"GOOGLE_", "Google"},
    {"GCP_", "Google Cloud"},
    {"FIREBASE_", "Firebase"},
    {"APPLE_", "Apple"},
    {"APP_STORE_", "App Store"},
    {"CLOUDFLARE_", "Cloudflare"},
    {"FLY_", "Fly.io"},
    {"OTEL_", "OpenTelemetry collector"},
    {"OPENID_", "Sign-in service (OpenID)"},
    {"OAUTH_", "Sign-in service (OAuth)"},
    {"REVENUECAT_", "RevenueCat"},
    {"SUPABASE_", "Supabase"},
    {"ALGOLIA_", "Algolia"},
    {"TELEGRAM_", "Telegram"}
  ]

  @doc "The lines of one repository. `names` has all repositories with a clone, and `locks` the lock files."
  def find(repository, folder, ref, paths, names, locks) do
    {needs, provides} = named(folder, ref, paths)

    found =
      addresses(repository, folder, ref, names) ++
        variables(folder, ref) ++ tools(folder, ref, paths)

    outside = merge(found, needs)
    packages = for lock <- locks, lock["count"] > 0, do: package(lock)
    outside ++ packages ++ provides
  end

  ## Found

  defp addresses(repository, folder, ref, names) do
    known = Map.new(names, &{String.downcase(&1), &1})

    folder
    |> Files.grep(ref, @address, @not_code)
    |> Enum.map(fn {file, address} -> {file, String.trim_trailing(address, ".")} end)
    |> Enum.group_by(fn {_file, address} -> target(address, known) end)
    |> Enum.flat_map(fn
      {nil, _} ->
        []

      {{:repository, name}, matches} ->
        if String.downcase(name) == String.downcase(repository),
          do: [],
          else: [line("repository", name, matches) |> Map.put("repository", name)]

      {{:service, host}, matches} ->
        [line("service", host, matches)]
    end)
    |> Enum.sort_by(&{&1["kind"], &1["name"]})
  end

  defp target(address, known) do
    uri = URI.parse(address)
    host = String.downcase(uri.host || "")

    cond do
      host == "github.com" ->
        with [owner, name | _] <- String.split(uri.path || "", "/", trim: true),
             repository when repository != nil <-
               known[String.downcase("#{owner}/#{String.replace_suffix(name, ".git", "")}")] do
          {:repository, repository}
        else
          _ -> nil
        end

      host == "" or host =~ @noise or host =~ ~r/\A[\d.]+\z/ ->
        nil

      true ->
        {:service, host}
    end
  end

  defp line(kind, name, matches) do
    addresses = matches |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.sort() |> Enum.take(20)
    files = matches |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()

    %{
      "kind" => kind,
      "name" => name,
      "how" => "found",
      "file" => hd(files),
      "files" => length(files),
      "addresses" => addresses,
      "state" => "ok"
    }
  end

  # Only the name is in the match of Git, so a value in the same line is never read.
  defp variables(folder, ref) do
    matches =
      for {file, match} <- Files.grep(folder, ref, @variable, @not_code),
          [name] <- [Regex.run(~r/[A-Z][A-Z0-9_]{2,}\z/, match)],
          service = service(name),
          do: {service, name, file}

    for {service, found} <- Enum.group_by(matches, &elem(&1, 0)) do
      names = found |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.sort()

      %{
        "kind" => "service",
        "name" => service,
        "how" => "found",
        "file" => found |> Enum.map(&elem(&1, 2)) |> Enum.min(),
        "variables" => Enum.take(names, 20),
        "state" => "ok"
      }
    end
    |> Enum.sort_by(& &1["name"])
  end

  defp service(name),
    do:
      Enum.find_value(@services, fn {start, service} ->
        String.starts_with?(name, start) && service
      end)

  defp tools(folder, ref, paths) do
    for path <- paths,
        Path.basename(path) =~ ~r/\A(docker-)?compose[\w.-]*\.ya?ml\z/,
        text = Files.read(folder, ref, path),
        is_binary(text),
        [_, image] <- Regex.scan(~r/^\s+image:\s*["']?([^\s"'#]+)/m, text),
        uniq: true do
      %{
        "kind" => "tool",
        "name" => image |> String.split("@") |> hd() |> String.replace(~r/:[^\/:]+\z/, ""),
        "how" => "found",
        "file" => path,
        "state" => "ok"
      }
    end
    |> Enum.uniq_by(& &1["name"])
  end

  defp package(lock) do
    %{
      "kind" => "package",
      "name" => lock["file"],
      "how" => "found",
      "file" => lock["file"],
      "count" => lock["count"],
      "ecosystem" => lock["ecosystem"],
      "state" => "ok"
    }
  end

  ## Named

  # `{needs, provides}`. A file with an error gives one line that says so.
  defp named(folder, ref, paths) do
    with true <- @named in paths,
         text when is_binary(text) <- Files.read(folder, ref, @named),
         {:ok, %{} = data} <- Jason.decode(text) do
      needs =
        for %{"name" => name} = entry when is_binary(name) <- List.wrap(data["needs"]) do
          entry
          |> Map.take(@fields)
          |> Map.filter(fn {_key, value} -> is_binary(value) end)
          |> Map.put_new("kind", if(entry["repository"], do: "repository", else: "service"))
          |> Map.merge(%{"how" => "named", "file" => @named, "state" => "ok"})
        end

      provides =
        for %{"address" => address} = entry when is_binary(address) <- List.wrap(data["provides"]) do
          %{
            "kind" => "provides",
            "name" => address,
            "how" => "named",
            "file" => @named,
            "address" => address,
            "pages" => for(page <- List.wrap(entry["pages"]), is_binary(page), do: page),
            "state" => "ok"
          }
        end

      {needs, provides}
    else
      false ->
        {[], []}

      _ ->
        {[
           problem(
             @named,
             "Koba cannot read #{@named}. It must be JSON with \"needs\" and \"provides\"."
           )
         ], []}
    end
  end

  defp problem(name, text) do
    %{
      "kind" => "service",
      "name" => name,
      "how" => "named",
      "file" => @named,
      "state" => "broken",
      "problem" => text
    }
  end

  # A named line and a found line for the same thing are one line: the words of the person, with the file
  # of the code. A named line with something to look for that the code does not have any more is old.
  defp merge(found, needs) do
    {named, used} =
      Enum.map_reduce(needs, [], fn need, used ->
        case Enum.find(found, &same?(&1, need)) do
          nil -> {if(checked?(need), do: old(need), else: need), used}
          line -> {Map.merge(line, Map.put(need, "found_in", line["file"])), [line | used]}
        end
      end)

    named ++ (found -- used)
  end

  defp checked?(need), do: Enum.any?(~w(address variable package), &is_binary(need[&1]))

  defp old(need),
    do:
      Map.merge(need, %{
        "state" => "old",
        "problem" => "A person named it, and the code does not have it any more."
      })

  defp same?(line, need) do
    host = need["address"] && String.downcase(URI.parse(need["address"]).host || need["address"])

    cond do
      host && line["name"] == host ->
        true

      need["variable"] && need["variable"] in (line["variables"] || []) ->
        true

      need["repository"] && line["repository"] ->
        String.downcase(need["repository"]) == String.downcase(line["repository"])

      true ->
        false
    end
  end

  ## Between the repositories

  @doc """
  The checks that need two repositories. An address of a website that another repository provides becomes a
  line to this repository. A page or a file that the other repository does not have is a problem.
  """
  def across(rows, clones) do
    provided =
      for row <- rows, %{"kind" => "provides"} = line <- row.dependencies do
        {String.downcase(URI.parse(line["address"]).host || ""), row.repository, line["pages"]}
      end

    for row <- rows do
      %{
        row
        | dependencies: Enum.map(row.dependencies, &check(&1, row.repository, provided, clones))
      }
    end
  end

  defp check(
         %{"kind" => "service", "addresses" => addresses} = line,
         repository,
         provided,
         _clones
       ) do
    case Enum.find(provided, fn {host, name, _} -> host == line["name"] and name != repository end) do
      nil ->
        line

      {_host, name, pages} ->
        missing =
          for address <- addresses,
              pages != [],
              path = String.trim_trailing(URI.parse(address).path || "/", "/"),
              path != "",
              path not in Enum.map(pages, &String.trim_trailing(&1, "/")),
              do: path

        line = Map.merge(line, %{"kind" => "repository", "repository" => name})

        if missing == [],
          do: line,
          else:
            Map.merge(line, %{
              "state" => "broken",
              "problem" => "#{name} does not provide #{Enum.join(Enum.uniq(missing), ", ")}"
            })
    end
  end

  defp check(
         %{"how" => "named", "repository" => name, "path" => path} = line,
         _repository,
         _provided,
         clones
       )
       when is_binary(name) and is_binary(path) do
    folder =
      Enum.find_value(clones, fn {clone, folder} ->
        String.downcase(clone) == String.downcase(name) && folder
      end)

    with "" <> _ <- folder,
         {:ok, _} <- Path.safe_relative(path),
         {:ok, head} <- Files.head(name, folder) do
      if Files.exists?(folder, head.ref, path),
        do: line,
        else:
          Map.merge(line, %{"state" => "broken", "problem" => "#{name} does not have #{path}"})
    else
      _ ->
        Map.put(
          line,
          "problem",
          "Koba cannot look in #{name}, so it does not know if #{path} is there."
        )
    end
  end

  defp check(line, _repository, _provided, _clones), do: line
end
