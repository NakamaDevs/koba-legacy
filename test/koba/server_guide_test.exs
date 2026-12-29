defmodule Koba.ServerGuideTest do
  @moduledoc "The guide and the names of `docs/specs/k37-run-on-a-server.md`."
  use ExUnit.Case, async: true

  @guide "docs/server.md"
  @deploy "docker compose up --detach --wait"

  defp text(file), do: file |> File.read!() |> String.replace(~r/\s+/, " ")

  test "K37-AC18 the guide has each setting of the Compose file, and no other one" do
    used =
      for [_, name] <- Regex.scan(~r/(?<!\$)\$\{([A-Z_]+):/, File.read!("deploy/compose.yaml")),
          uniq: true,
          do: name

    in_guide =
      for [_, name] <- Regex.scan(~r/^\| `([A-Z_]+)` \|/m, File.read!(@guide)), do: name

    assert length(used) == 14
    assert Enum.sort(in_guide) == Enum.sort(used)
  end

  test "K37-AC18 the guide has the commands of the way back, and the proof uses its commands" do
    guide = text(@guide)
    assert guide =~ "sh back.sh sh back.sh registry.example.com/koba@sha256:"
    assert guide =~ @deploy
    assert guide =~ "docker compose run --rm --no-deps backup"
    assert guide =~ "Change `KOBA_IMAGE` in `.env` to the old image"
    assert text("README.md") =~ "](docs/server.md)"

    proof = text("scripts/server/lib.sh")
    assert proof =~ ~s|deploy() { compose #{String.replace(@deploy, "docker compose ", "")}; }|
    assert proof =~ ~s|back() { sh "$WORK/deploy/back.sh" "$@"; }|
  end

  test "K37-AC18 the part for Dokploy says to copy back.sh, before its first use there" do
    [_, dokploy] = String.split(text(@guide), "## Dokploy ")
    [dokploy, _] = String.split(dokploy, " ## More ")

    [_, use] = String.split(dokploy, "**Copy [`back.sh`](../deploy/back.sh) into this folder.**")
    assert use =~ "Each deploy of Dokploy removes `back.sh`,"
    assert use =~ "copy it again after each deploy"
    assert use =~ "export COMPOSE_PROJECT_NAME="
  end

  test "K37-AC22 the guide has the command that publishes the images, and the one that checks their origin" do
    guide = text(@guide)
    assert guide =~ "gh workflow run image.yml -f tag=v0.28.0"
    assert guide =~ "gh attestation verify oci://ghcr.io/nakamadevs/koba@sha256:"
    assert guide =~ "--signer-workflow NakamaDevs/koba/.github/workflows/image.yml"
    assert guide =~ "ghcr.io/nakamadevs/koba-db@sha256:"
  end

  # The other names would be the ones of a real server. These hosts are public sources.
  @public ~w(github.com ghcr.io osv.dev docs.docker.com hub.docker.com caddyserver.com)
  test "K37-AC19 the files of this ticket have only invented names" do
    files =
      ~w(Dockerfile .dockerignore docs/server.md docs/specs/k37-run-on-a-server.md .github/workflows/image.yml) ++
        Path.wildcard("deploy/*") ++
        Path.wildcard("scripts/server/*") ++
        Path.wildcard("evidence/k37/*.md") ++
        Path.wildcard("test/koba/{server_files,server_guide,image_workflow,release}_test.exs")

    assert length(files) > 15

    for file <- files, text = File.read!(file) do
      for [_, host] <- Regex.scan(~r"(?:https?|wss?)://([a-z0-9.-]+\.[a-z]+)"i, text),
          do:
            assert(
              host in @public or host =~ ~r/(\A|\.)example\.(test|com)\z/,
              "#{file}: #{host}"
            )

      # An address of a private network, or of a private name server.
      refute text =~ ~r/\b(10\.\d+|192\.168|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d+\.\d+\b/,
             file

      refute text =~ ~r/[a-z0-9-]+\.(ts\.net|local|lan|internal|home)(?![\w.])/i, file
    end
  end
end
