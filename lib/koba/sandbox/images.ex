defmodule Koba.Sandbox.Images do
  @moduledoc """
  The prepared image of a repository, for the engine smolvm. See
  `docs/specs/k118-machine-for-each-ticket.md`.

  An image has the base image, mise, the tools of `mise.toml` and `mise.lock`, and PostgreSQL when a Compose
  file of the repository has a service with an image of PostgreSQL. Koba reads these files from a revision
  of Git, and not from a folder. The key of an image is a hash of these inputs. So Koba builds an image one
  time, and builds it again only when an input changes.

  The build needs the open network, because it downloads packages and tools. A machine that Koba makes
  from the image gets only the hosts of `Koba.Sandbox.Hosts`: the list of the repository, or the default
  list.

  An image is one file `NAME-KEY.smolmachine` in `~/.koba/images`, with a record `NAME-KEY.json` next to it.
  The record has the size of the file, the disk of a new machine, and the time of the build. The base image
  must have `apt-get`.

  The guest has one PostgreSQL server for each port that the Compose file gives to the computer, with the
  same port, user, and password. `koba-services` in the guest starts them. A second call does nothing.

  The guest has a user `koba` for the checks. The tools of mise are in the folder of this user, and
  `koba-user` in the guest runs a command as this user. See `Koba.Sandbox.Machines.as_user/1`. An Ubuntu
  guest gets the stable Git of the Git maintainers of Ubuntu, because the Git of a release can be old.
  """

  alias Koba.{Command, ServerMode, Work}
  alias Koba.Sandbox.{Engine, Smolvm}

  # A change of the script below makes each image new.
  @script 3
  # The user of the checks in the guest.
  @user "koba"
  @git_key "F911AB184317630C59970973E363C90F8F1B6217"
  @compose ~w(compose.yaml compose.yml docker-compose.yaml docker-compose.yml)
  @name ~r/\A[a-z0-9][a-z0-9-]{0,120}\z/

  @doc "The folder of the images. Only Koba makes files here."
  def root, do: Path.join([Work.home(), ".koba", "images"])

  @doc """
  The image of a repository for a revision. Builds it when no image has the key of its inputs. Gives
  `{:ok, image}` with `:file`, `:bytes`, `:machine_bytes`, `:seconds`, and `:built`, or `{:error, message}`.
  """
  def ensure(repository, clone, revision) do
    with :ok <- possible(),
         {:ok, inputs} <- inputs(clone, revision) do
      key = key(inputs)
      name = name(repository, key)

      # Two tickets of one repository can ask at the same time. Only one build runs.
      :global.trans(
        {{__MODULE__, name}, self()},
        fn ->
          case get(name) do
            nil -> build(repository, name, key, inputs)
            image -> {:ok, Map.put(image, :built, false)}
          end
        end,
        [node()]
      )
    end
  end

  defp possible do
    cond do
      ServerMode.on?() ->
        {:error, ServerMode.text()}

      Engine.installed() != Smolvm.name() ->
        {:error, "Only the engine smolvm has prepared images."}

      true ->
        :ok
    end
  end

  @doc "What decides the image of a revision, or `{:error, message}` without `mise.toml`."
  def inputs(clone, revision) do
    case show(clone, revision, "mise.toml") do
      nil ->
        {:error, "The revision has no mise.toml, so Koba makes no image for the repository."}

      text ->
        {:ok,
         %{
           base: Smolvm.image(),
           mise: mise(),
           tools: tools(text),
           lock: show(clone, revision, "mise.lock") || "",
           postgres: postgres(Enum.find_value(@compose, &show(clone, revision, &1)))
         }}
    end
  end

  @doc "The key of the inputs: 16 characters of a hash."
  def key(inputs) do
    :crypto.hash(:sha256, :erlang.term_to_binary({@script, inputs}, [:deterministic]))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc "The lines of the table `[tools]` of a `mise.toml`, without comments and empty lines."
  def tools(text) do
    case Regex.run(~r/^\[tools\][ \t]*\n(.*?)(?=^\[|\z)/ms, text) do
      [_, lines] ->
        lines
        |> String.split("\n")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
        |> Enum.join("\n")

      _ ->
        ""
    end
  end

  @doc """
  The PostgreSQL servers of a Compose file: for each service with an image `postgres:VERSION`, the major
  version, the port on the computer, the user, and the password. A service without a port gets 5432.
  """
  def postgres(nil), do: []

  def postgres(text) do
    for block <- services(text),
        [_, version] <- [Regex.run(~r/^\s*image:\s*["']?postgres:(\d{1,2})\b/m, block)],
        port <- ports(block),
        uniq: true do
      %{
        version: version,
        port: port,
        user: word(block, "POSTGRES_USER") || "postgres",
        password: word(block, "POSTGRES_PASSWORD") || "postgres"
      }
    end
    |> Enum.uniq_by(& &1.port)
  end

  # The text of each service: the lines below a name that are deeper than the name.
  defp services(text) do
    lines = String.split(text, "\n")

    case Enum.split_while(lines, &(not (&1 =~ ~r/\Aservices:\s*\z/))) do
      {_, [_ | rest]} ->
        rest
        |> Enum.take_while(&(&1 =~ ~r/\A(\s|\z|#)/))
        |> Enum.reject(&(&1 =~ ~r/\A\s*(#|\z)/))
        |> blocks()

      _ ->
        []
    end
  end

  defp blocks([]), do: []

  defp blocks([first | _] = lines) do
    depth = indent(first)

    lines
    |> Enum.chunk_while(
      [],
      fn line, block ->
        if indent(line) <= depth and block != [],
          do: {:cont, Enum.reverse(block), [line]},
          else: {:cont, [line | block]}
      end,
      fn block -> {:cont, Enum.reverse(block), []} end
    )
    |> Enum.map(&Enum.join(&1, "\n"))
  end

  defp indent(line), do: byte_size(line) - byte_size(String.trim_leading(line))

  defp ports(block) do
    case Regex.scan(~r/(\d{2,5}):5432\b/, block) do
      [] ->
        [5432]

      found ->
        for [_, port] <- found,
            String.to_integer(port) in 1024..65_535,
            do: String.to_integer(port)
    end
  end

  # Only a plain word. Each other value, for example one with `$`, gives the default.
  defp word(block, name) do
    case Regex.run(~r/#{name}\s*[:=]\s*["']?([A-Za-z0-9_]{1,63})["']?\s*$/m, block) do
      [_, word] -> word
      _ -> nil
    end
  end

  # The version of mise of this computer, so the guest gets the same one. A setting takes its place.
  defp mise do
    case Application.get_env(:koba, :machine_mise) do
      nil ->
        with {text, 0} <- Command.run(["mise", "--version"], timeout: 30, env: Work.environment()),
             [version] <- Regex.run(~r/\A\d{4}\.\d{1,2}\.\d{1,3}/, String.trim(text)) do
          "v" <> version
        else
          _ -> ""
        end

      version ->
        version
    end
  rescue
    _ -> ""
  end

  defp show(clone, revision, path) do
    words = ["git", "--no-optional-locks", "-C", clone, "show", "#{revision}:#{path}"]

    case Command.run(words, timeout: 30) do
      {text, 0} -> text
      _ -> nil
    end
  end

  ## The images on the disk

  @doc "All images, the newest first. Each one has its name, repository, bytes, and time."
  def list do
    for file <- Path.wildcard(Path.join(root(), "*.json")),
        image = get(Path.basename(file, ".json")),
        image != nil do
      image
    end
    |> Enum.sort_by(& &1.built_at, :desc)
  rescue
    _ -> []
  end

  @doc "One image by its name, or nil. An image without its file does not count."
  def get(name) do
    with true <- is_binary(name) and name =~ @name,
         {:ok, text} <- File.read(Path.join(root(), name <> ".json")),
         {:ok, %{"name" => ^name} = record} <- Jason.decode(text),
         file = Path.join(root(), name <> ".smolmachine"),
         {:ok, %{size: bytes, type: :regular}} <- File.lstat(file) do
      %{
        name: name,
        repository: record["repository"],
        key: record["key"],
        engine: record["engine"],
        base: record["base"],
        postgres: record["postgres"] || [],
        file: file,
        bytes: bytes,
        machine_bytes: record["machine_bytes"],
        seconds: record["seconds"],
        built_at: record["built_at"],
        built: false
      }
    else
      _ -> nil
    end
  end

  @doc "Removes an image and its record. A machine that Koba made from it stays, because it has a copy."
  def remove(name) do
    cond do
      ServerMode.on?() ->
        {:error, ServerMode.text()}

      get(name) == nil ->
        {:error, "Koba has no image with this name."}

      true ->
        bytes = get(name).bytes
        File.rm(Path.join(root(), name <> ".smolmachine"))
        File.rm(Path.join(root(), name <> ".json"))
        Koba.Sandbox.Machines.changed()
        {:ok, bytes}
    end
  end

  ## The build

  defp build(repository, name, key, inputs) do
    File.mkdir_p!(root())
    files = Path.join(System.tmp_dir!(), "koba-image-#{System.unique_integer([:positive])}.tar")
    output = Path.join(root(), name)

    try do
      :ok =
        :erl_tar.create(String.to_charlist(files), [
          {~c"mise.toml", "[tools]\n" <> inputs.tools <> "\n"},
          {~c"mise.lock", inputs.lock}
        ])

      {time, result} =
        :timer.tc(fn ->
          Smolvm.build("koba-image-" <> key, inputs.base, files, script(inputs), output)
        end)

      with {:ok, built} <- result do
        record = %{
          name: name,
          repository: repository,
          key: key,
          engine: Smolvm.name(),
          base: inputs.base,
          postgres: Enum.map(inputs.postgres, &%{version: &1.version, port: &1.port}),
          machine_bytes: built[:disk_bytes],
          seconds: div(time, 1_000_000),
          built_at: DateTime.utc_now(:second) |> DateTime.to_iso8601()
        }

        File.write!(output <> ".json", Jason.encode!(record, pretty: true))
        Koba.Sandbox.Machines.changed()

        case get(name) do
          nil -> {:error, "The build gave no image file."}
          image -> {:ok, Map.put(image, :built, true)}
        end
      end
    after
      File.rm(files)
    end
  end

  defp name(repository, key) do
    word =
      repository
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 60)
      |> String.trim("-")

    if(word == "", do: "image", else: word) <> "-" <> key
  end

  @doc """
  The script that makes the guest of the build ready. Each value in it has only letters, digits, `.`, and
  `_`, so no text of a repository is a command.
  """
  def script(inputs) do
    mise = if inputs.mise =~ ~r/\Av[0-9.]{1,20}\z/, do: inputs.mise, else: ""

    """
    set -eu
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q
    apt-get install -y -q --no-install-recommends ca-certificates curl
    #{git()}
    apt-get install -y -q --no-install-recommends git build-essential unzip xz-utils perl procps lsof jq
    #{database(inputs.postgres)}
    curl -fsSL https://mise.run | MISE_VERSION=#{mise} MISE_INSTALL_PATH=/usr/local/bin/mise sh
    printf '%s\\n' 'export MISE_YES=1' 'export LANG=C.UTF-8' \\
      'export PATH="$HOME/.local/share/mise/shims:$PATH"' > /etc/profile.d/koba.sh
    #{user()}
    cp -R "$HOME/image" /home/#{@user}/image
    chown -R #{@user}:#{@user} /home/#{@user}/image
    koba-user sh -eu <<'KOBA'
    . /etc/profile.d/koba.sh
    cd "$HOME/image"
    export MISE_TRUSTED_CONFIG_PATHS="$HOME/image"
    mise install
    if command -v mix > /dev/null 2>&1; then
      mix local.hex --force > /dev/null
      mix local.rebar --force > /dev/null
    fi
    mise cache clear > /dev/null 2>&1 || :
    KOBA
    apt-get clean
    """
  end

  # The checks do not run as `root`. `root` reads each file, so a check of a file that nobody can read
  # gives another result there than on the computer of a developer. `koba-user` runs a command as the user
  # of the checks, with the folder of this user as `$HOME`. The tools of mise are in that folder.
  defp user do
    """
    id #{@user} > /dev/null 2>&1 || useradd --create-home --shell /bin/sh #{@user}
    cat > /usr/local/bin/koba-user <<'KOBA'
    #!/bin/sh
    # Runs a command as the user of the checks.
    exec setpriv --reuid=#{@user} --regid=#{@user} --init-groups \\
      env HOME=/home/#{@user} USER=#{@user} LOGNAME=#{@user} "$@"
    KOBA
    chmod 755 /usr/local/bin/koba-user
    """
  end

  # The Git of an Ubuntu release can be years old. For example, 24.04 has Git 2.43, which cannot make a
  # repository with the format `reftable`. So an Ubuntu guest gets the stable Git of the Git maintainers of
  # Ubuntu. The key of that package source has this fingerprint.
  defp git do
    """
    if grep -q '^ID=ubuntu$' /etc/os-release; then
      mkdir -p /etc/apt/keyrings
      curl -fsSL 'https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x#{@git_key}' \\
        -o /etc/apt/keyrings/git-core.asc
      echo "deb [signed-by=/etc/apt/keyrings/git-core.asc] https://ppa.launchpadcontent.net/git-core/ppa/ubuntu \\
    $(. /etc/os-release && echo "$VERSION_CODENAME") main" > /etc/apt/sources.list.d/git-core.list
      apt-get update -q
    fi
    """
  end

  defp database([]), do: ""

  defp database(servers) do
    versions = servers |> Enum.map(& &1.version) |> Enum.uniq()

    clusters =
      Enum.map_join(servers, "\n", fn %{version: version, port: port} = server ->
        name = "p#{port}"

        """
        pg_createcluster #{version} #{name} --port #{port} > /dev/null
        for pair in max_connections=400 fsync=off synchronous_commit=off full_page_writes=off \\
          listen_addresses=localhost; do
          pg_conftool #{version} #{name} set "${pair%%=*}" "${pair#*=}"
        done
        pg_ctlcluster #{version} #{name} start
        su postgres -c "psql -p #{port} -v ON_ERROR_STOP=1 -q -c \\"#{role(server)}\\""
        pg_ctlcluster #{version} #{name} stop
        """
      end)

    """
    apt-get install -y -q --no-install-recommends postgresql-common
    /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
    apt-get install -y -q --no-install-recommends #{Enum.map_join(versions, " ", &"postgresql-#{&1}")}
    for version in #{Enum.join(versions, " ")}; do pg_dropcluster --stop "$version" main 2> /dev/null || :; done
    #{clusters}
    cat > /usr/local/bin/koba-services <<'KOBA'
    #!/bin/sh
    # Starts the services of the image. A second call does nothing.
    pg_lsclusters -h | while read -r version name port state rest; do
      [ "$state" = online ] || pg_ctlcluster "$version" "$name" start || exit 1
      n=0
      until pg_isready -q -h localhost -p "$port"; do
        n=$((n + 1)); [ "$n" -gt 150 ] && exit 1; sleep 0.2
      done
    done
    KOBA
    chmod 755 /usr/local/bin/koba-services
    """
  end

  # `word/2` gives only letters, digits, and `_`, so the text needs no quote of its own.
  defp role(%{user: "postgres", password: password}),
    do: "ALTER USER postgres PASSWORD '#{password}'"

  defp role(%{user: user, password: password}),
    do: "CREATE USER #{user} SUPERUSER PASSWORD '#{password}'"
end
