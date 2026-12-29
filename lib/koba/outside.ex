defmodule Koba.Outside do
  @moduledoc """
  The one switch for all that is outside of Koba: the addresses of GitHub, Linear, Oshaberi, OSV and CISA, and the
  programs `claude`, `codex`, `rex` and `gh`.

  Without a setting, each address is the real one. With `KOBA_SIMULATE=1` (see `config/runtime.exs`), each
  address is the one of `Koba.Simulator` on this computer, and each program is a small script in
  `priv/simulator/bin`. Koba then refuses a request to any other address, and it refuses an outside program
  that is not one of these scripts. So a local pilot cannot write to the real world. See `docs/local.md`.
  """

  @real %{
    github_graphql: "https://api.github.com/graphql",
    github_rest: "https://api.github.com",
    # The sign-in with GitHub of an account (#57).
    github_login: "https://github.com",
    linear: "https://api.linear.app/graphql",
    osv: "https://api.osv.dev",
    cisa: "https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json",
    # The real address of Oshaberi is in `koba.json`.
    oshaberi: nil,
    # The sources of the inbox (#143). A mailbox has its address in its source.
    slack: "https://slack.com/api",
    monitoring: "https://sentry.io",
    mail: nil,
    # The read of the answers of the owner in a thread (#104).
    discord: "https://discord.com/api/v10"
  }

  @paths %{
    github_graphql: "/github/graphql",
    github_rest: "/github",
    github_login: "/github-login",
    linear: "/linear/graphql",
    osv: "/osv",
    cisa: "/cisa",
    oshaberi: "/oshaberi",
    slack: "/slack",
    monitoring: "/monitoring",
    mail: "/mail",
    discord: "/discord"
  }

  # A pilot starts only the scripts with these names.
  @programs ~w(claude codex rex gh)

  defmodule Refused do
    @moduledoc "Koba did not send a request, because the outside world is simulated."
    defexception [:message]
  end

  @doc "If the outside world is the simulator."
  def simulated?, do: Application.get_env(:koba, :simulate, false) == true

  @doc "The names of the services."
  def services, do: Map.keys(@real)

  @doc "The address of a service: the real one, the one of a setting, or the one of the simulator."
  def url(service) when is_map_key(@real, service) do
    cond do
      simulated?() -> base() <> @paths[service]
      given = Application.get_env(:koba, :outside, [])[service] -> given
      true -> @real[service]
    end
  end

  @doc "The address of the simulator in this Koba."
  def base do
    port = Application.get_env(:koba, KobaWeb.Endpoint)[:http][:port]
    "http://127.0.0.1:#{port}/simulator/api"
  end

  @doc "The address of Oshaberi: the one of `koba.json`, or the simulator."
  def oshaberi(given), do: if(simulated?(), do: url(:oshaberi), else: given || "")

  @doc "The address of a service that a setting can name: the simulator, the given one, or the real one."
  def given(service, address) when is_map_key(@real, service) do
    cond do
      simulated?() -> url(service)
      is_binary(address) and address != "" -> String.trim_trailing(address, "/")
      true -> @real[service] || ""
    end
  end

  @doc "`Req.new/1` with the check of `guard/1`. Each request to an outside service starts here."
  def new(options), do: options |> Req.new() |> guard()

  @doc "Adds the check: with the simulator on, a request to another address gets an error and is not sent."
  def guard(%Req.Request{} = request),
    do: Req.Request.append_request_steps(request, koba_outside: &check/1)

  defp check(request) do
    if permits?(request.url),
      do: request,
      else:
        {request,
         %Refused{
           message:
             "The outside world is simulated, so Koba does not ask #{request.url.host || "this address"}"
         }}
  end

  @doc "If Koba can ask this address now. Without the simulator, each address is possible."
  def permits?(url) do
    if simulated?() do
      here = URI.parse(base())
      url = if is_binary(url), do: URI.parse(url), else: url
      url.host in ["127.0.0.1", "localhost"] and url.port == here.port
    else
      true
    end
  end

  @doc "The folder of the simulated programs."
  def bin,
    do:
      Application.get_env(:koba, :simulator_bin) ||
        Application.app_dir(:koba, "priv/simulator/bin")

  @doc "The names of the programs that a pilot simulates."
  def programs, do: @programs

  @doc """
  If Koba can start this program now. With the simulator on, `claude`, `codex`, `rex` and `gh` must be the
  scripts of `bin/0`. `found` is the full path of the program.
  """
  def program?(found) do
    not simulated?() or Path.basename(found) not in @programs or
      Path.dirname(Path.expand(found)) == Path.expand(bin())
  end
end
