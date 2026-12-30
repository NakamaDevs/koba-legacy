defmodule Koba.Projects.Threads do
  @moduledoc """
  Looks for the Discord thread of a project, and makes one, for `Koba.Projects.Setup`. See issues 94 and 200.

  Koba asks Discord directly, with the bot of `KOBA_DISCORD_TOKEN`, because Oshaberi makes no thread. The bot
  needs the permissions "View Channel", "Read Message History", and "Create Public Threads" (in a forum:
  "Send Messages") in the channel of the threads. Without the token, or without a permission, a person makes
  the thread, and `look/2` and `create/3` say so.

  `look/2` only reads. Only `create/3` writes, and only `Koba.Projects.Setup.run/3` calls it, after the owner
  confirmed the step on the page.

  The channel of a new thread is the channel of the threads that `discord.threads` in `koba.json` has
  already. Without such a thread, Koba does not know the channel.
  """

  alias Koba.Outside

  # In minutes: one week. Discord then archives a thread without a message.
  @archive 10_080
  @forums [15, 16]

  @doc "What is missing before Koba can ask Discord, or nil."
  def problem(config) do
    cond do
      config["discord"] == nil -> ~s(koba.json has no "discord")
      token() == nil -> "Koba has no KOBA_DISCORD_TOKEN in its environment"
      true -> nil
    end
  end

  @doc """
  Where a thread with this name goes, and the thread with this name that is there already. Gives
  `{:ok, %{channel: id, channel_name: name, forum?: boolean, existing: nil | %{"id" => id, "name" => name}}}`,
  `{:person, reason}` when only a person can make the thread, or `{:error, text}` when Koba could not look.
  """
  def look(config, name) do
    with nil <- problem(config),
         guild = config["discord"]["guild"],
         {:ok, %{"threads" => active}} when is_list(active) <-
           get("/guilds/#{guild}/threads/active"),
         {:ok, parent} <- parent(config, active),
         {:ok, %{"id" => _} = channel} <- get("/channels/#{parent}"),
         {:ok, %{"threads" => archived}} when is_list(archived) <-
           get("/channels/#{parent}/threads/archived/public", limit: 100) do
      wanted = String.downcase(name)

      found =
        Enum.find(active ++ archived, &(String.downcase(to_string(&1["name"])) == wanted))

      {:ok,
       %{
         channel: parent,
         channel_name: channel["name"],
         forum?: channel["type"] in @forums,
         existing: found && %{"id" => to_string(found["id"]), "name" => found["name"]}
       }}
    else
      "" <> reason -> {:person, reason}
      {:ok, _body} -> {:error, "Discord gave an answer that Koba does not know"}
      other -> other
    end
  end

  # The channel that has the most threads of `koba.json`.
  defp parent(config, active) do
    known = config["discord"]["threads"] |> Map.values() |> Enum.sort()

    parents =
      for thread <- active, to_string(thread["id"]) in known, parent = thread["parent_id"] do
        to_string(parent)
      end

    cond do
      parents != [] ->
        {parent, _count} = parents |> Enum.frequencies() |> Enum.max_by(&elem(&1, 1))
        {:ok, parent}

      known == [] ->
        {:person, "koba.json has no thread yet, so Koba does not know the channel of the threads"}

      true ->
        # All known threads are archived.
        case get("/channels/#{hd(known)}") do
          {:ok, %{"parent_id" => parent}} when parent != nil -> {:ok, to_string(parent)}
          {:ok, _} -> {:person, "Koba does not know the channel of the threads"}
          other -> other
        end
    end
  end

  @doc """
  Makes the thread in the place of `look/2`. `text` is the first message, and only a forum gets it. Gives
  `{:ok, %{"id" => id, "name" => name}}`, `{:person, reason}` when Discord does not permit it, `{:error,
  text}` when nothing is made, or `{:unsure, text}` when Koba does not know. It does not try again.
  """
  def create(%{channel: channel, forum?: forum?}, name, text) do
    body =
      if forum? do
        # A text of the owner pings nobody.
        message = %{content: String.slice(text, 0, 1_900), allowed_mentions: %{parse: []}}
        %{name: name, auto_archive_duration: @archive, message: message}
      else
        # 11 is a public thread.
        %{name: name, type: 11, auto_archive_duration: @archive}
      end

    case Req.post(request(), url: "/channels/#{channel}/threads", json: body) do
      {:ok, %{status: status, body: %{"id" => id} = thread}} when status in [200, 201] ->
        {:ok, %{"id" => to_string(id), "name" => thread["name"] || name}}

      {:ok, %{status: status}} when status in [200, 201] or status >= 500 ->
        {:unsure,
         "Discord gave an answer that Koba does not know (HTTP #{status}). Look in Discord before you try again."}

      {:error, %Outside.Refused{message: message}} ->
        {:error, message}

      {:error, error} ->
        {:unsure,
         "The answer did not arrive (#{Exception.message(error)}). Look in Discord before you try again."}

      other ->
        failed(other)
    end
  end

  defp get(path, params \\ []) do
    case Req.get(request(), url: path, params: params) do
      {:ok, %{status: 200, body: %{} = body}} -> {:ok, body}
      {:ok, %{status: 200}} -> {:error, "Discord gave an answer that Koba does not know"}
      other -> failed(other)
    end
  end

  defp failed({:ok, %{status: status}}) when status in [401, 403],
    do: {:person, "Discord does not permit this to the bot of Koba (HTTP #{status})"}

  defp failed({:ok, %{status: status}}), do: {:error, "Discord answered with status #{status}"}
  defp failed({:error, %Outside.Refused{message: message}}), do: {:error, message}
  defp failed({:error, error}), do: {:error, "No answer: " <> Exception.message(error)}

  defp request do
    [
      base_url: Outside.url(:discord),
      headers: [{"authorization", "Bot " <> (token() || "")}],
      user_agent: "koba",
      receive_timeout: 15_000,
      # A write has no second try.
      retry: false
    ]
    |> Outside.new()
    |> Req.merge(Application.get_env(:koba, :discord_options, []))
  end

  # A pilot with the simulator makes no thread: a person makes it there.
  defp token do
    case System.get_env("KOBA_DISCORD_TOKEN") do
      "op://" <> _ -> nil
      value when is_binary(value) and value != "" -> if(!Outside.simulated?(), do: value)
      _ -> nil
    end
  end
end
