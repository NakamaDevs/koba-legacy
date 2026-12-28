defmodule Koba.ServerDocsTest do
  @moduledoc "The texts of `docs/specs/k36-sign-in-to-the-server.md`."
  use ExUnit.Case, async: true

  defp text(file), do: file |> File.read!() |> String.replace(~r/\s+/, " ")

  test "K36-AC19 README.md has each setting, the address, and what the server does not do" do
    readme = text("README.md")

    for name <-
          ~w(KOBA_SERVER PHX_SERVER PHX_HOST KOBA_OPENID_ISSUER KOBA_OPENID_SUBJECT KOBA_OPENID_CLIENT_ID
                   KOBA_OPENID_CLIENT_SECRET DATABASE_URL SECRET_KEY_BASE GITHUB_TOKEN),
        do: assert(readme =~ "| `#{name}` |", name)

    assert readme =~ "https://PHX_HOST/sign-in/callback"
    # The provider of the tests accepts only this way, so it is the one of Koba.
    assert readme =~ "`client_secret_basic`"
    assert readme =~ "The server starts no agent and no program."
    assert text("CHANGELOG.md") =~ "`KOBA_SERVER=true`"
  end

  # The other names of a server would be the ones of a real one.
  test "K36-AC19 the files of the server mode have only invented names" do
    files =
      Path.wildcard(
        "{lib,test}/**/{guard,sign_in,server_mode,provider,server,signed_in}*.{ex,exs}"
      ) ++
        Path.wildcard("lib/koba/sign_in/*.ex") ++
        Path.wildcard("evidence/k36/*.md") ++
        ["docs/specs/k36-sign-in-to-the-server.md"]

    assert length(files) > 10

    for file <- files,
        [_, host] <- Regex.scan(~r"https?://([a-z0-9.-]+\.[a-z]+)"i, File.read!(file)),
        do:
          assert(
            host =~ ~r/(\A|\.)example\.(test|com)\z/ or host == "github.com",
            "#{file}: #{host}"
          )
  end
end
