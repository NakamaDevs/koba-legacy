defmodule Koba.History.Lease do
  @moduledoc """
  Says where the scheduled tasks run: on this computer, or on the server. See decision 4 of issue 111.

  The owner selects the place on the page Settings. When the place is the server, this computer asks the
  address of the server each minute. While the server answers, this computer starts no scheduled task. When
  the server does not answer, the tasks run here, and the page says so. A task that a person starts by hand
  always runs here.
  """

  alias Koba.Projects.Option
  alias Koba.ServerMode

  @option "schedule.place"
  # Seconds between two looks at the server.
  @every 60

  @doc "The place that the owner selected, and the address of the server."
  def setting do
    saved = Option.get(@option)
    %{place: if(saved["place"] == "server", do: "server", else: "local"), server: saved["server"]}
  end

  @no_server "A Koba on a server starts no review and no board task in this version. So the scheduled " <>
               "tasks stay on this computer."

  @doc """
  If a Koba on a server can run the scheduled tasks. `Koba.Application.server/0` starts no task server, so
  the answer is no until the setting `:server_schedule` says yes. Without this, the place "the server"
  runs the tasks on no computer.
  """
  def server_runs?, do: Application.get_env(:koba, :server_schedule, false) == true

  @doc "Why the owner cannot select the server now, or nil."
  def refusal, do: if(server_runs?(), do: nil, else: @no_server)

  @doc "Only the owner calls this, on the page. The address is `https://`, without a path."
  def save(place, server) do
    server = String.trim(server || "")

    cond do
      place not in ["local", "server"] ->
        {:error, "The place is this computer or the server"}

      place == "server" and not server_runs?() ->
        {:error, @no_server}

      place == "server" and
          not (ServerMode.address?(server) and URI.parse(server).path in [nil, "", "/"]) ->
        {:error, "Write the address of the server, such as https://koba.example.com"}

      true ->
        :persistent_term.erase({__MODULE__, :answer})

        Option.put(@option, %{
          "place" => place,
          "server" => if(server == "", do: nil, else: server)
        })
    end
  end

  @doc "If this Koba starts the scheduled tasks now. An error of the database or of the network means yes."
  def here? do
    state().here?
  rescue
    _ -> true
  end

  @doc "`here?`, and a text for the page that says where a scheduled task runs now."
  def state do
    setting = setting()

    cond do
      ServerMode.on?() ->
        %{
          here?: true,
          text:
            "This is the server. It does its regular reads. This version starts no review and no board task on a server."
        }

      setting.place == "local" ->
        %{here?: true, text: "The scheduled tasks run on this computer."}

      # A choice from an earlier version. The tasks must run somewhere.
      not server_runs?() ->
        %{
          here?: true,
          text:
            "The saved place is the server at #{setting.server}. " <>
              @no_server <> " Select \"This computer\" to remove this text."
        }

      answers?(setting.server) ->
        %{
          here?: false,
          text:
            "The server at #{setting.server} is active, so this computer starts no scheduled task."
        }

      true ->
        %{
          here?: true,
          text:
            "The server at #{setting.server} does not answer, so the scheduled tasks run on this computer."
        }
    end
  end

  # One request each minute, for all callers.
  defp answers?(server) do
    now = System.monotonic_time(:second)

    case :persistent_term.get({__MODULE__, :answer}, nil) do
      {^server, at, answer} when now - at < @every ->
        answer

      _ ->
        answer = ask(server)
        :persistent_term.put({__MODULE__, :answer}, {server, now, answer})
        answer
    end
  end

  # Each answer of the server counts, also a page that asks for a sign-in.
  defp ask(server) do
    options = Application.get_env(:koba, :lease_options, [])

    case Req.get([url: server, redirect: false, retry: false, receive_timeout: 5_000] ++ options) do
      {:ok, %{status: status}} when status < 500 -> true
      _ -> false
    end
  end
end
