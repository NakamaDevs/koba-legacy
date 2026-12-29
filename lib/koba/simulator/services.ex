defmodule Koba.Simulator.Services do
  @moduledoc """
  The small simulated services: Oshaberi, which sends a message to a thread of Discord, and OSV, which knows
  the advisories of a package. It also says which scenario the simulated agent of a ticket plays.
  """

  alias Koba.Simulator.{Github, World}

  ## Oshaberi

  @doc "Answers a request of the message API. Each message is delivered at once."
  def oshaberi("GET", ["v1", "destinations"], _body) do
    World.get(fn state -> {200, %{"destinations" => destinations(state)}} end)
  end

  def oshaberi("POST", ["v1", "messages"], body) do
    answer =
      World.get_and_update(fn state ->
        destination = Enum.find(destinations(state), &(&1["name"] == body["destination"]))
        same = Enum.find(state["messages"], &(&1["key"] == body["idempotency_key"]))

        cond do
          destination == nil ->
            {{422, %{"error" => "unknown_destination"}}, state}

          # The same key is the same message.
          same ->
            {{200, %{"id" => same["id"], "status" => "delivered"}}, state}

          true ->
            id = "msg-#{state["next"]}"

            message = %{
              "id" => id,
              "key" => body["idempotency_key"],
              "destination" => destination["name"],
              "thread" => destination["thread_id"],
              "content" => to_string(body["content"]),
              "at" => World.now()
            }

            state =
              state
              |> Map.update!("next", &(&1 + 1))
              |> Map.update!("messages", &[message | &1])
              |> World.record("Discord", "Message", "thread #{destination["name"]}", %{
                "text" => message["content"]
              })

            {{202, %{"id" => id, "status" => "queued"}}, state}
        end
      end)

    World.tell()
    answer
  end

  def oshaberi("GET", ["v1", "messages", id], _body) do
    World.get(fn state ->
      case Enum.find(state["messages"], &(&1["id"] == id)) do
        nil -> {404, %{"error" => "not_found"}}
        message -> {200, %{"id" => id, "status" => "delivered", "content" => message["content"]}}
      end
    end)
  end

  def oshaberi(method, path, _body), do: unknown("Oshaberi", method, path)

  defp destinations(state) do
    discord = state["discord"]
    threads = Map.to_list(discord["threads"] || %{})
    feed = if discord["feed"], do: [{"feed", discord["feed"]}], else: []

    for {name, thread} <- threads ++ feed do
      %{
        "name" => name,
        "thread_id" => thread,
        "channel_id" => thread,
        "available" => true,
        "delivery_enabled" => true
      }
    end
  end

  ## OSV

  @doc "Answers a request of OSV: one package, a batch of packages, or one advisory."
  def osv("POST", ["v1", "query"], body),
    do: World.get(fn state -> {200, %{"vulns" => Enum.map(found(state, body), &advisory/1)}} end)

  def osv("POST", ["v1", "querybatch"], body) do
    World.get(fn state ->
      results =
        for query <- body["queries"] || [] do
          case found(state, query) do
            [] ->
              %{}

            list ->
              %{"vulns" => for(a <- list, do: %{"id" => a["id"], "modified" => World.ago(30)})}
          end
        end

      {200, %{"results" => results}}
    end)
  end

  def osv("GET", ["v1", "vulns", id], _body) do
    World.get(fn state ->
      case Enum.find(state["osv"]["advisories"], &(&1["id"] == id)) do
        nil -> {404, %{"code" => 5, "message" => "Bug not found."}}
        advisory -> {200, advisory(advisory)}
      end
    end)
  end

  def osv(method, path, _body), do: unknown("OSV", method, path)

  defp found(state, query) do
    package = query["package"] || %{}
    version = query["version"]

    for advisory <- state["osv"]["advisories"],
        String.downcase(advisory["package"]) == String.downcase(to_string(package["name"])),
        package["ecosystem"] in [nil, advisory["ecosystem"]],
        version == nil or before?(version, advisory["affected_before"]),
        do: advisory
  end

  defp before?(_version, nil), do: true

  defp before?(version, limit) do
    with {:ok, one} <- Version.parse(pad(version)), {:ok, other} <- Version.parse(pad(limit)) do
      Version.compare(one, other) == :lt
    else
      _ -> true
    end
  end

  # A version such as 1.16 has no third number.
  defp pad(version) do
    case String.split(to_string(version), ".") do
      [a] -> "#{a}.0.0"
      [a, b] -> "#{a}.#{b}.0"
      _ -> to_string(version)
    end
  end

  defp advisory(advisory) do
    fixed = advisory["fixed"]

    %{
      "id" => advisory["id"],
      "aliases" => advisory["aliases"] || [],
      "summary" => advisory["summary"],
      "details" => advisory["summary"],
      "modified" => World.ago(30),
      "published" => World.ago(60),
      "database_specific" => %{"severity" => advisory["severity"] || "MODERATE"},
      "severity" => [],
      "references" => [%{"type" => "ADVISORY", "url" => "https://example.test/#{advisory["id"]}"}],
      "affected" => [
        %{
          "package" => %{"name" => advisory["package"], "ecosystem" => advisory["ecosystem"]},
          "ranges" => [
            %{
              "type" => "SEMVER",
              "events" =>
                [%{"introduced" => "0"}] ++ if(fixed, do: [%{"fixed" => fixed}], else: [])
            }
          ]
        }
      ]
    }
  end

  defp unknown(service, method, path) do
    World.unknown(service, "#{method} /#{Enum.join(path, "/")}")

    {501,
     %{
       "message" => "The simulator of #{service} does not know #{method} /#{Enum.join(path, "/")}"
     }}
  end

  ## The scenario of a ticket

  @doc """
  The word that the script `claude` gets for a ticket: `happy`, `fix-once`, `question`, or `quota`. `ticket` is
  the number of GitHub, or the identifier of Linear.
  """
  def scenario(repository, ticket) do
    World.get(fn state ->
      github = (Github.repository(state, repository) || %{})["issues"] || []

      found =
        Enum.find(github, &(to_string(&1["number"]) == ticket)) ||
          Enum.find(
            state["linear"]["issues"],
            &(String.downcase(&1["identifier"]) == String.downcase(ticket))
          )

      (found && found["scenario"]) || "happy"
    end)
  end
end
