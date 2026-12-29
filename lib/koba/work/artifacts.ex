defmodule Koba.Work.Artifacts do
  @moduledoc """
  Public fields of a step result for a ticket. Reading a reference never fetches a file or runs a program.
  This projection has no part in the decision to release. See K64.
  """
  @kinds ~w(screenshot demo document diagram report monitoring link)
  @ref ~r"\A(?:https://[A-Za-z0-9][A-Za-z0-9.-]*(?::[0-9]{1,5})?(?:/[A-Za-z0-9._~+/-]*)?(?:\#[A-Za-z0-9._~-]+)?|(?:docs|evidence)/[A-Za-z0-9._~+/-]+)\z"
  @sha ~r/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/i
  @repo ~r{\A[A-Za-z0-9][\w.-]*/[A-Za-z0-9_.-]+\z}
  @relative_file ~r{\A[A-Za-z0-9_][A-Za-z0-9._~+/-]*\z}

  def kinds, do: @kinds

  # The same rules in priv/work/event.pl run before the agent returns a result.
  def safe?(ref) when is_binary(ref),
    do: byte_size(ref) <= 300 and ref =~ @ref and relative_segments?(ref)

  def safe?(_), do: false

  defp relative_segments?(value),
    do: not Enum.any?(String.split(value, "/"), &(&1 in [".", ".."]))

  defp host(repo) do
    if repo =~ @repo and relative_segments?(repo), do: "https://github.com/" <> repo
  end

  defp sha(value) when is_binary(value), do: if(value =~ @sha, do: value)
  defp sha(_), do: nil

  defp link(nil, _), do: nil
  defp link(root, suffix), do: root <> suffix

  defp file_link(_host, nil, _path), do: nil
  defp file_link(host, ref, path), do: link(host, "/blob/#{ref}/#{path}")

  @doc "Only named fields can appear here. Ignore malformed saved values from older versions."
  def items(repository, attempt) do
    proof = attempt.proof || %{}
    data = attempt.handoff || %{}
    host = host(repository)
    checked = sha(proof["commit"])
    reviewed = sha(get_in(proof, ["review", "commit"]))
    changed = sha(data["commit"])
    ref = changed || checked || reviewed

    revisions =
      for {kind, value} <- [
            {"checked revision", checked},
            {"reviewed revision", reviewed},
            {"commit", changed}
          ],
          value != nil,
          do: item(kind, value, "recorded", link(host, "/commit/#{value}"))

    result =
      if is_integer(proof["status"]),
        do: [exit_item("exit", "Exit #{proof["status"]}", proof["status"])],
        else: []

    programs =
      for %{"program" => command, "status" => status} = program <- list(proof["programs"]),
          is_binary(command) and is_integer(status) do
        checks =
          for %{"name" => name, "attempt" => n, "status" => code} <- list(program["checks"]),
              is_binary(name) and is_integer(n) and n > 0 and is_integer(code) do
            exit_item("check", "#{name} · Try #{n}", code)
          end

        [exit_item("command", command, status) | checks]
      end

    checks =
      for %{"name" => name, "ok" => ok} <- list(proof["conditions"]),
          is_binary(name) and is_boolean(ok),
          do: item("check", name, if(ok, do: "passed", else: "failed"))

    missing =
      for %{"text" => reason} <- list(proof["missing"]),
          is_binary(reason),
          do: item("missing", reason, "missing")

    evidence =
      for entry <- list(data["evidence"]),
          is_map(entry),
          kind <- ~w(test command checked text),
          value = entry[kind],
          is_binary(value) do
        title =
          if is_binary(entry["criterion"]), do: entry["criterion"] <> " · " <> value, else: value

        url = if kind == "test" and file?(value), do: file_link(host, ref, value)
        item(kind, title, "reported", url)
      end

    artifacts =
      for {%{"kind" => kind, "label" => label, "ref" => at}, index} <-
            Enum.with_index(list(data["artifacts"])),
          kind in @kinds,
          is_binary(label),
          safe?(at) do
        url = if String.starts_with?(at, "https://"), do: at, else: file_link(host, ref, at)
        result = item(kind, if(url, do: label, else: "#{label} · #{at}"), "reported", url)
        if ref && preview_type(kind, at), do: Map.put(result, :media, index), else: result
      end

    files =
      for path <- list(data["files"]),
          file?(path),
          do: item(file_kind(path), path, "reported", file_link(host, ref, path))

    notes =
      for {name, kind} <- [
            {"criteria", "criterion"},
            {"decisions", "decision"},
            {"findings", "finding"}
          ],
          %{"text" => note} <- list(data[name]),
          is_binary(note),
          do: item(kind, note, "reported")

    [
      result,
      revisions,
      changes(data, host),
      programs,
      checks,
      missing,
      artifacts,
      evidence,
      notes,
      files
    ]
    |> List.flatten()
    |> Enum.uniq()
  end

  @doc "Resolve only a typed result from this attempt. The browser never supplies a path."
  def preview(attempt, index) when is_integer(index) and index >= 0 do
    data = attempt.handoff || %{}
    proof = attempt.proof || %{}

    with %{"kind" => kind, "label" => label, "ref" => at} when is_binary(label) <-
           Enum.at(list(data["artifacts"]), index),
         true <- safe?(at),
         type when is_binary(type) <- preview_type(kind, at),
         revision when is_binary(revision) <-
           sha(data["commit"]) || sha(proof["commit"]) || sha(get_in(proof, ["review", "commit"])) do
      {:ok, revision, at, type}
    else
      _ -> :error
    end
  end

  defp preview_type(kind, "evidence/" <> path) do
    case {kind, String.downcase(Path.extname(path))} do
      {"screenshot", ".png"} -> "image/png"
      {"screenshot", ext} when ext in [".jpg", ".jpeg"] -> "image/jpeg"
      {"screenshot", ".webp"} -> "image/webp"
      {"demo", ".mp4"} -> "video/mp4"
      {"demo", ".webm"} -> "video/webm"
      _ -> nil
    end
  end

  defp preview_type(_, _), do: nil

  defp file?(path), do: is_binary(path) and path =~ @relative_file and relative_segments?(path)

  defp file_kind(path) do
    case String.downcase(Path.extname(path)) do
      ext when ext in ~w(.webp .png .jpg .jpeg .avif) -> "screenshot"
      ext when ext in ~w(.webm .mov .mp4 .gif) -> "demo"
      ext when ext in ~w(.drawio .mmd .puml .mermaid .svg) -> "diagram"
      ext when ext in ~w(.md .mdx .pdf .adoc) -> "document"
      ext when ext in ~w(.htm .html) -> "report"
      _ -> "file"
    end
  end

  defp changes(data, host) do
    pull =
      case data["pull_request"] do
        n when is_integer(n) or is_binary(n) -> to_string(n)
        _ -> ""
      end

    pulls =
      if pull =~ ~r/\A[1-9]\d*\z/,
        do: [item("pull request", "##{pull}", "recorded", link(host, "/pull/#{pull}"))],
        else: []

    case data["version"] do
      tag when is_binary(tag) ->
        url = if tag =~ ~r/\A[a-zA-Z0-9][\w.+-]*\z/, do: link(host, "/releases/tag/#{tag}")
        [item("version", tag, "recorded", url) | pulls]

      _ ->
        pulls
    end
  end

  defp exit_item(kind, label, code),
    do: item(kind, label, if(code == 0, do: "passed", else: "failed"))

  defp list(value) when is_list(value), do: value
  defp list(_), do: []

  defp item(kind, label, status, href \\ nil) do
    %{kind: kind, label: clean(label), status: status, href: href}
  end

  def clean(value) when is_binary(value) do
    value
    |> String.slice(0, 400)
    |> Koba.Api.Answer.clean()
    |> String.replace(
      ~r{(?:https?://[^\s]*[?@]|(?:token|password|authorization|secret|api[_-]?key)\s*[:=])\S+}i,
      "[hidden]"
    )
  end

  def clean(_), do: nil
end
