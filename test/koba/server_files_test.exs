defmodule Koba.ServerFilesTest do
  @moduledoc """
  The files that put Koba on a server, from `docs/specs/k37-run-on-a-server.md`. These tests start no
  container. All values are invented. The proof with containers is `mise run verify:server`.
  """
  use ExUnit.Case, async: true

  setup {Koba.FolderFixture, :folder}

  @digest "sha256:" <> String.duplicate("a", 64)
  @backup "koba-20261228T101112Z-0123456789ab.dump"

  @settings %{
    "KOBA_IMAGE" => "registry.example.com/koba@" <> @digest,
    "KOBA_DB_IMAGE" => "registry.example.com/koba-db@" <> @digest,
    "KOBA_PROXY_NETWORK" => "invented-proxy",
    "KOBA_DB_PASSWORD" => "inventedDbPassword",
    "KOBA_CONFIG_JSON" => ~s({"schema_version": 1, "github_owners": ["invented-owner"]}),
    "GITHUB_TOKEN" => "invented-github-token",
    "SECRET_KEY_BASE" => String.duplicate("inventedkeybase", 5),
    "PHX_HOST" => "koba.example.com",
    "KOBA_OPENID_ISSUER" => "https://id.example.com/realms/invented",
    "KOBA_OPENID_SUBJECT" => "invented-subject",
    "KOBA_OPENID_CLIENT_ID" => "invented-client",
    "KOBA_OPENID_CLIENT_SECRET" => "invented-client-secret"
  }

  # `docker compose config` only reads. `--env-file` keeps a file .env of this computer out.
  defp config(settings, options \\ ["--format", "json"]) do
    names = ["LINEAR_API_KEY", "COMPOSE_PROJECT_NAME", "COMPOSE_FILE", "COMPOSE_PROFILES"]
    env = Map.new(Map.keys(@settings) ++ names, &{&1, settings[&1]})

    arguments =
      ~w(compose --env-file /dev/null -f deploy/compose.yaml --profile restore config) ++ options

    System.cmd("docker", arguments, env: env, stderr_to_stdout: true)
  end

  defp services do
    {json, 0} = config(@settings)
    {Jason.decode!(json), Jason.decode!(json)["services"]}
  end

  test "K37-AC1 each image and each package of the build has its version, and each image its digest" do
    file = File.read!("Dockerfile")
    stages = for [_, name] <- Regex.scan(~r/^FROM .* AS (\S+)$/m, file), do: name
    assert stages == ~w(build db app)

    for [_, image] <- Regex.scan(~r/^FROM (?:--\S+ )*(\S+)/m, file),
        do: assert(image =~ ~r/\A[\w.\/-]+:\d[\w.-]+@sha256:[0-9a-f]{64}\z/, image)

    for [_, from] <- Regex.scan(~r/--from=(\S+)/, file), do: assert(from in stages)
    for [add] <- Regex.scan(~r/^ADD .*/m, file), do: assert(add =~ "--checksum=sha256:")

    packages =
      for [_, list] <- Regex.scan(~r/apk add --no-cache ((?:\\\n|[^&\n])+)/, file),
          package <- String.split(String.replace(list, "\\", " ")),
          do: package

    assert length(packages) >= 10
    for package <- packages, do: assert(package =~ ~r/\A[\w+.-]+=\d\S*-r\d+\z/, package)

    # The Compose file names no image itself, so it cannot forget a digest.
    {_all, services} = services()

    for {name, service} <- services do
      expected = if name in ~w(app migrate), do: "KOBA_IMAGE", else: "KOBA_DB_IMAGE"
      assert service["image"] == @settings[expected]
      refute service["build"]
    end
  end

  test "K37-AC2 only the named files go into the build" do
    lines =
      ".dockerignore"
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.reject(&String.starts_with?(&1, "#"))

    assert hd(lines) == "*"
    assert for("!" <> name <- lines, do: name) == ~w(mix.exs mix.lock config lib priv assets)
    # A later line wins, so the files of one computer stay out also in these folders.
    assert Enum.find_index(lines, &(&1 == "**/.env*")) >
             Enum.find_index(lines, &(&1 == "!assets"))
  end

  test "K37-AC3 each permitted advisory is for the version of today, and the notes have its reason" do
    [_, list] =
      Regex.run(~r/^permitted='([^']+)'/m, File.read!("scripts/server/versions.sh"))

    notes = File.read!("evidence/k37/NOTES.md")
    lock = File.read!("mix.lock")
    assert length(String.split(list, "\n")) == 7

    for line <- String.split(list, "\n") do
      [package, version, "EEF-" <> advisory] = String.split(line)
      assert lock =~ ~s("#{package}": {:hex, :#{package}, "#{version}"), line
      assert notes =~ ~r/^\| `#{package}` #{advisory} \| \S.+ \| No\. \S.+ \|$/m, line
    end
  end

  test "K37-AC6 no service has a port, a folder of the server, or more rights, and each has limits" do
    {all, services} = services()
    assert Enum.sort(Map.keys(services)) == ~w(app backup db migrate restore)

    for {name, service} <- services do
      for key <- ~w(ports privileged cap_add devices pid ipc userns_mode network_mode group_add
                    volumes_from extra_hosts env_file labels configs secrets),
          do: refute(service[key], "#{name} has #{key}")

      assert service["read_only"]
      assert service["cap_drop"] == ["ALL"]
      assert service["security_opt"] == ["no-new-privileges:true"]
      assert service["user"] in ["10001:10001", "70:70"]
      assert String.to_integer(service["mem_limit"]) in 1..1_073_741_824
      assert service["cpus"] == 1
      assert service["pids_limit"] == 256
      assert service["logging"]["options"] == %{"max-file" => "3", "max-size" => "10m"}

      for volume <- service["volumes"] || [] do
        assert volume["type"] == "volume"
        assert volume["source"] in ["database", "backups"]
      end
    end

    volumes = fn name -> for volume <- services[name]["volumes"] || [], do: volume["source"] end
    assert volumes.("app") == [] and volumes.("migrate") == []
    assert volumes.("db") == ["database"]
    assert volumes.("backup") == ["backups"] and volumes.("restore") == ["backups"]

    networks =
      Map.new(services, fn {name, one} -> {name, Enum.sort(Map.keys(one["networks"]))} end)

    assert networks["app"] == ["database", "proxy"]
    assert networks |> Map.delete("app") |> Map.values() |> Enum.uniq() == [["database"]]
    assert all["networks"]["database"]["internal"]
    assert %{"external" => true, "name" => "invented-proxy"} = all["networks"]["proxy"]
    assert services["app"]["networks"]["proxy"]["aliases"] == ["koba"]
    assert services["db"]["networks"]["database"]["aliases"] == ["koba-db"]

    assert services["app"]["restart"] == "unless-stopped"
    assert services["db"]["restart"] == "unless-stopped"
  end

  test "K37-AC6 each service gets only the settings that it needs" do
    {_all, services} = services()

    names =
      Map.new(services, fn {name, one} -> {name, Enum.sort(Map.keys(one["environment"]))} end)

    not_in_app = ~w(KOBA_IMAGE KOBA_DB_IMAGE KOBA_PROXY_NETWORK KOBA_DB_PASSWORD)
    own = ~w(DATABASE_URL KOBA_SERVER LINEAR_API_KEY)
    assert names["app"] == Enum.sort((Map.keys(@settings) -- not_in_app) ++ own)
    assert names["migrate"] == ~w(DATABASE_URL SECRET_KEY_BASE)
    assert names["db"] == ~w(POSTGRES_DB POSTGRES_PASSWORD POSTGRES_USER)
    assert names["backup"] == ~w(PGHOST PGPASSWORD PGUSER)
    assert names["restore"] == names["backup"]
    assert services["app"]["environment"]["KOBA_SERVER"] == "true"
    assert services["app"]["environment"]["KOBA_CONFIG_JSON"] == @settings["KOBA_CONFIG_JSON"]
  end

  test "K37-AC7 a missing or an empty setting is named, without a value of another one" do
    # Two shells of Docker at a time, so the test does not fill the computer.
    for(name <- Map.keys(@settings), value <- [nil, ""], do: {name, value})
    |> Task.async_stream(
      fn {name, value} -> {name, config(Map.put(@settings, name, value), ["--quiet"])} end,
      max_concurrency: 4,
      timeout: 60_000
    )
    |> Enum.each(fn {:ok, {name, {text, status}}} ->
      assert status != 0
      assert text =~ "#{name} is missing"
      for {_other, secret} <- @settings, do: refute(text =~ secret)
    end)

    assert {"", 0} = config(@settings, ["--quiet"])
  end

  test "K37-AC18 a value of .env between two apostrophes does not change", %{tmp_dir: root} do
    secret = ~S(ab$cd#e "f" \n $$ ${PHX_HOST} #g)
    file = Path.join(root, "env")
    settings = Map.put(@settings, "KOBA_OPENID_CLIENT_SECRET", secret)
    File.write!(file, for({name, value} <- settings, do: "#{name}='#{value}'\n"))

    {json, 0} =
      System.cmd(
        "docker",
        ~w(compose --env-file #{file} -f deploy/compose.yaml config --format json),
        env: Map.new(@settings, fn {name, _} -> {name, nil} end)
      )

    environment = Jason.decode!(json)["services"]["app"]["environment"]
    # `config` writes each `$` two times, so that Compose can read its output again.
    assert String.replace(environment["KOBA_OPENID_CLIENT_SECRET"], "$$", "$") == secret
  end

  # A false `docker` that writes its calls to a file. It fails when a call has the text of FAIL.
  defp back(root, arguments, options \\ []) do
    calls = Path.join(root, "calls")
    docker = Path.join(root, "docker")

    File.write!(docker, """
    #!/bin/sh
    echo "$KOBA_IMAGE $*" >> "#{calls}"
    case "$*" in *" ps "*) echo old-app ;; esac
    if [ -n "$HANG_UP" ]; then case "$*" in *"$HANG_UP"*) kill -HUP $PPID ;; esac; fi
    if [ -n "$FAIL" ]; then case "$*" in *"$FAIL"*) exit 1 ;; esac; fi
    """)

    File.chmod!(docker, 0o755)

    # With `closed`, nobody can read the output, as after a lost connection.
    script = if options[:closed], do: ~s(exec "$@" >&- 2>&-), else: ~s(exec "$@")
    shell = options[:shell] || "sh"

    {text, status} =
      System.cmd("sh", ["-c", script, "sh", shell, "deploy/back.sh" | arguments],
        env: %{
          "PATH" => root <> ":" <> System.get_env("PATH"),
          "KOBA_IMAGE" => "present",
          "FAIL" => options[:fail] || "",
          "HANG_UP" => options[:hang_up] || ""
        },
        stderr_to_stdout: true
      )

    calls =
      case File.read(calls) do
        {:ok, lines} ->
          for line <- String.split(lines, "\n", trim: true),
              do: String.replace(line, "compose ", "", global: false)

        {:error, :enoent} ->
          []
      end

    {text, status, calls}
  end

  test "K37-AC13 wrong arguments start no program", %{tmp_dir: root} do
    for arguments <- [
          [@digest],
          [@digest, @backup, "more"],
          ["koba:latest", @backup],
          ["koba@sha256:abc", @backup],
          ["", @backup],
          ["--help@" <> @digest, @backup],
          [@digest <> "\nmore", @backup],
          [@digest, ""],
          [@digest, "../" <> @backup],
          [@digest, "koba-20261228T101112Z.dump"],
          [@digest, @backup <> "\n" <> @backup]
        ] do
      {text, status, calls} = back(root, arguments)
      assert {status, calls} == {2, []}, inspect(arguments)
      assert text =~ "Nothing changed."
    end
  end

  test "K37-AC13 goes back in the safe order, with a backup first", %{tmp_dir: root} do
    {text, 0, calls} = back(root, [@digest, @backup])
    assert text =~ "Set KOBA_IMAGE to this image"

    assert calls ==
             Enum.map(
               [
                 "config --quiet",
                 "image inspect #{@digest}",
                 "run --rm -T --no-deps restore check #{@backup}",
                 "ps --quiet --status running app",
                 "stop app",
                 "up --detach --no-deps --wait db",
                 "run --rm -T --no-deps -e KOBA_KEEP=#{@backup} backup",
                 "run --rm -T --no-deps restore #{@backup}",
                 "run --rm -T --no-deps migrate",
                 "up --detach --no-deps --wait app"
               ],
               &"#{@digest} #{&1}"
             )
  end

  test "K37-AC13 a failure before the end of the restore starts the old app again", %{
    tmp_dir: root
  } do
    for fail <- ["KOBA_KEEP=", "restore koba-"] do
      File.rm(Path.join(root, "calls"))
      {text, status, calls} = back(root, [@digest, @backup], fail: fail)
      assert status != 0
      assert text =~ "The old app runs again"
      assert List.last(calls) == "#{@digest} start old-app"
      refute Enum.any?(calls, &(&1 =~ "--wait app"))
    end

    # Before the stop, there is nothing to repair.
    for fail <- ["config", "restore check"] do
      File.rm(Path.join(root, "calls"))
      {_text, status, calls} = back(root, [@digest, @backup], fail: fail)
      assert status != 0
      refute Enum.any?(calls, &(&1 =~ ~r/ (stop|start|up) /))
    end
  end

  # `sh` is `dash` on Debian and Ubuntu, and `bash` on macOS. They do not treat a signal in the same way.
  test "K37-AC13 a lost connection does not leave Koba stopped", %{tmp_dir: root} do
    shells = Enum.filter(~w(sh dash bash), &System.find_executable/1)

    for shell <- shells, closed <- [false, true] do
      options = [shell: shell, closed: closed]

      for hang_up <- ["stop app", "KOBA_KEEP="] do
        File.rm(Path.join(root, "calls"))
        {_, status, calls} = back(root, [@digest, @backup], [hang_up: hang_up] ++ options)
        assert {status, List.last(calls)} == {129, "#{@digest} start old-app"}, inspect(options)
      end

      for more <- [[], [hang_up: "restore koba-"]], fail <- ["KOBA_KEEP=", "restore koba-"] do
        File.rm(Path.join(root, "calls"))
        {_, status, calls} = back(root, [@digest, @backup], [fail: fail] ++ more ++ options)
        assert {status, List.last(calls)} == {1, "#{@digest} start old-app"}, inspect(options)
      end

      # When the restore is good, the old app must not get its data. So the new app starts.
      for hang_up <- ["restore koba-", "--no-deps migrate"] do
        File.rm(Path.join(root, "calls"))
        {_, _, calls} = back(root, [@digest, @backup], [hang_up: hang_up] ++ options)
        assert List.last(calls) == "#{@digest} up --detach --no-deps --wait app"
        refute Enum.any?(calls, &(&1 =~ "start old-app"))
      end
    end
  end

  test "K37-AC13 without arguments, it only shows the backups", %{tmp_dir: root} do
    assert {_text, 0, ["present run --rm -T --no-deps restore"]} = back(root, [])
  end
end
