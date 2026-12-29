defmodule Koba.Security.Osv do
  @moduledoc """
  Reads the advisories of OSV for packages, and the list of CISA of vulnerabilities that somebody uses now.
  The two are public services, and each request only reads. See issue 89.

  A request has only the ecosystem, the name, and the version of a package that comes from a public
  registry. The caller gives only such packages, and `advisories/1` checks it again.
  """

  # The most packages of one request, as OSV says.
  @batch 1_000

  @doc """
  `packages` are maps with `"ecosystem"`, `"name"`, `"version"`, and `"public"`. Gives
  `{:ok, %{{ecosystem, name, version} => [advisory]}}` with only the packages that have an advisory.
  """
  def advisories(packages) do
    packages =
      packages
      |> Enum.filter(&(&1["public"] == true))
      |> Enum.map(&{&1["ecosystem"], &1["name"], &1["version"]})
      |> Enum.uniq()

    with {:ok, found} <- ids(packages),
         ids = found |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq(),
         {:ok, details} <- details(ids) do
      {:ok,
       for {package, ids} <- found, into: %{} do
         {package, for(id <- ids, detail = details[id], do: advisory(detail, package))}
       end}
    end
  end

  defp ids(packages) do
    packages
    |> Enum.chunk_every(@batch)
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, all} ->
      queries =
        for {ecosystem, name, version} <- chunk,
            do: %{package: %{ecosystem: ecosystem, name: name}, version: version}

      case request(:post, Koba.Outside.url(:osv) <> "/v1/querybatch", json: %{queries: queries}) do
        {:ok, %{"results" => results}} when length(results) == length(chunk) ->
          found =
            for {package, %{"vulns" => vulns}} <- Enum.zip(chunk, results),
                do: {package, Enum.map(vulns, & &1["id"])}

          {:cont, {:ok, all ++ found}}

        {:ok, _} ->
          {:halt, {:error, "OSV gave an answer that Koba does not know"}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp details(ids) do
    ids
    |> Task.async_stream(
      &{&1, request(:get, Koba.Outside.url(:osv) <> "/v1/vulns/" <> URI.encode(&1), [])},
      max_concurrency: 8,
      timeout: 60_000
    )
    |> Enum.reduce_while({:ok, %{}}, fn
      {:ok, {id, {:ok, detail}}}, {:ok, all} -> {:cont, {:ok, Map.put(all, id, detail)}}
      {:ok, {_id, error}}, _all -> {:halt, error}
      _, _all -> {:halt, {:error, "OSV did not answer in time"}}
    end)
  end

  defp advisory(detail, {ecosystem, name, version}) do
    ids = Enum.uniq([detail["id"] | detail["aliases"] || []])
    malicious = String.starts_with?(detail["id"], "MAL-")

    %{
      advisory: canonical(ids),
      ids: Enum.sort(ids),
      summary: text(detail["summary"] || detail["details"]),
      severity: if(malicious, do: "critical", else: severity(detail)),
      malicious: malicious,
      fixed: fixed(detail, ecosystem, name, version),
      url: "https://osv.dev/vulnerability/" <> detail["id"]
    }
  end

  @doc "One number for an advisory that two sources have: its CVE, or its GHSA, or its first ID."
  def canonical(ids) do
    Enum.find(ids, &String.starts_with?(&1, "CVE-")) ||
      Enum.find(ids, &String.starts_with?(&1, "GHSA-")) || hd(ids)
  end

  defp severity(detail) do
    case String.downcase(to_string(get_in(detail, ["database_specific", "severity"]))) do
      "moderate" -> "medium"
      level when level in ~w(critical high medium low) -> level
      _ -> "unknown"
    end
  end

  # The first version with the correction that is above the version of the repository.
  defp fixed(detail, ecosystem, name, version) do
    versions =
      for affected <- detail["affected"] || [],
          get_in(affected, ["package", "ecosystem"]) == ecosystem,
          String.downcase(get_in(affected, ["package", "name"]) || "") == String.downcase(name),
          range <- affected["ranges"] || [],
          %{"fixed" => fixed} <- range["events"] || [],
          do: fixed

    above =
      with {:ok, now} <- Version.parse(version) do
        versions
        |> Enum.filter(&match?({:ok, _}, Version.parse(&1)))
        |> Enum.filter(&(Version.compare(&1, now) == :gt))
        |> Enum.sort(Version)
        |> List.first()
      else
        _ -> nil
      end

    above || List.first(versions)
  end

  defp text(nil), do: nil
  defp text(text), do: text |> String.replace(~r/\s+/, " ") |> String.slice(0, 300)

  @doc "The CVE numbers of the list of CISA, as a set."
  def exploited do
    with {:ok, %{"vulnerabilities" => list}} <- request(:get, Koba.Outside.url(:cisa), []) do
      {:ok, MapSet.new(list, & &1["cveID"])}
    else
      {:ok, _} -> {:error, "CISA gave an answer that Koba does not know"}
      error -> error
    end
  end

  defp request(method, url, options) do
    [method: method, url: url, user_agent: "koba", receive_timeout: 30_000, retry: :transient]
    |> Keyword.merge(options)
    |> Keyword.merge(Application.get_env(:koba, :security_options, []))
    |> Koba.Outside.new()
    |> Req.request()
    |> case do
      {:ok, %{status: 200, body: %{} = body}} -> {:ok, body}
      {:ok, %{status: status}} -> {:error, "HTTP #{status}"}
      {:error, error} -> {:error, Exception.message(error)}
    end
  end
end
