defmodule Koba.Sandbox.Hosts do
  @moduledoc """
  The hosts that a machine from a prepared image can reach. See
  `docs/specs/k118-machine-for-each-ticket.md`.

  A machine of the checks never has the open network. Only the build of an image has it. Koba takes the
  first list that exists:

  1. `machine_hosts` of the repository in `koba.json`, a list of host names. An empty list gives no network.
  2. `config :koba, :machine_hosts`.
  3. The default list below.

  The default list has the hosts that the checks of a repository with mise, Hex, and npm packages need:

  - `hex.pm`, `repo.hex.pm`, and `builds.hex.pm`: the packages of Hex, and Hex and rebar themselves.
  - `github.com` and `codeload.github.com`: a package from a Git repository, and a release file.
  - `release-assets.githubusercontent.com` and `objects.githubusercontent.com`: GitHub sends the download
    of a release file to these hosts. Some packages get a ready library or a program in this way.
  - `raw.githubusercontent.com`: a file of a repository, for example a list of versions.
  - `api.github.com`: mise reads the releases of a tool here.
  - `registry.npmjs.org`: the packages of npm, and the program esbuild.
  - `mise.jdx.dev` and `mise-versions.jdx.dev`: the registries of the tools of mise.

  Each host of a list must have an address when Koba makes the machine. smolvm permits a full name only,
  and not a domain with all its hosts.
  """

  alias Koba.{Config, Workspace}

  @default ~w(hex.pm repo.hex.pm builds.hex.pm github.com codeload.github.com
    release-assets.githubusercontent.com objects.githubusercontent.com raw.githubusercontent.com
    api.github.com registry.npmjs.org mise.jdx.dev mise-versions.jdx.dev)

  @doc "The default list."
  def default, do: @default

  @doc "If a text is the full name of a host."
  def host?(host),
    do: is_binary(host) and host =~ ~r/\A[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?\z/

  @doc "The list of a repository: of `koba.json`, or of the setting, or the default list."
  def of(repository) do
    own = (Config.find(Workspace.config(), repository) || %{})["machine_hosts"]
    list = own || Application.get_env(:koba, :machine_hosts) || @default
    if is_list(list), do: Enum.filter(list, &host?/1), else: @default
  rescue
    _ -> @default
  end
end
