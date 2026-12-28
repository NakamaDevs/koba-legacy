defmodule Koba.ServerModeTest do
  @moduledoc "The settings of `docs/specs/k36-sign-in-to-the-server.md`. All names are invented."
  use ExUnit.Case, async: true

  alias Koba.ServerMode

  @good %{
    "KOBA_SERVER" => "true",
    "PHX_HOST" => "koba.example.test",
    "KOBA_OPENID_ISSUER" => "https://id.example.test/realms/one",
    "KOBA_OPENID_SUBJECT" => "invented-subject",
    "KOBA_OPENID_CLIENT_ID" => "invented-client",
    "KOBA_OPENID_CLIENT_SECRET" => "invented-secret",
    "DATABASE_URL" => "ecto://invented:password@db.example.test/koba",
    "SECRET_KEY_BASE" => String.duplicate("invented", 8)
  }

  test "K36-AC11 a build for production starts with all settings" do
    assert {:ok, settings} = ServerMode.read(@good, :prod)
    assert settings.host == "koba.example.test"
    assert settings.issuer == "https://id.example.test/realms/one"

    assert {:ok, ^settings} = ServerMode.read(%{@good | "PHX_HOST" => "Koba.Example.TEST"}, :prod)

    # No error and no log can show these values.
    for {name, value} <- @good,
        name != "PHX_HOST",
        value != "true",
        do: refute(inspect(settings) =~ value)

    for issuer <- ~w(http://127.0.0.1:9000 http://localhost:9000/a http://[::1]:9000),
        do: assert({:ok, _} = ServerMode.read(%{@good | "KOBA_OPENID_ISSUER" => issuer}, :prod))
  end

  test "K36-AC11 a missing, an empty, or a wrong setting is an error with its name" do
    wrong = %{
      "PHX_HOST" => [
        "https://koba.example.test",
        "koba.example.test:443",
        "koba.example.test/a",
        "a b",
        "-a.test",
        "koba.example.test\n"
      ],
      "KOBA_OPENID_ISSUER" => [
        "http://id.example.test",
        "id.example.test",
        "https://",
        "https://name:password@id.example.test",
        "https://id.example.test?a=b",
        "https://id.example.test#a",
        "https://id.example.test/a b"
      ],
      "KOBA_OPENID_SUBJECT" => ["  ", " a", "a\n", String.duplicate("a", 256)],
      "KOBA_OPENID_CLIENT_ID" => [" ", "a\n"],
      "KOBA_OPENID_CLIENT_SECRET" => [" ", "a\n"],
      "DATABASE_URL" => [
        "ecto://invented:password@db.example.test",
        "ecto://invented:password@db.example.test/",
        "ecto://invented:password@db.example.test/koba/a",
        "ecto://invented:password@/koba",
        "ecto:///koba",
        "invented:password",
        "ecto://invented:pass#word@db.example.test/koba",
        "ecto://invented:12/pass#word@db.example.test/koba",
        "ecto://invented:pass/word@db.example.test/koba",
        "ecto://invented:pass?word@db.example.test/koba",
        "ecto://invented:12/pass?word@db.example.test/koba",
        "ecto://invented:password@db.example.test:port/koba",
        "ecto://invented:password@db.example.test/koba?pool_size=password"
      ],
      "SECRET_KEY_BASE" => ["short-text"]
    }

    for {name, values} <- wrong, value <- [nil, "" | values] do
      environment = if value, do: %{@good | name => value}, else: Map.delete(@good, name)
      assert {:error, text} = ServerMode.read(environment, :prod), "#{name}: #{inspect(value)}"
      assert text =~ name
      if String.trim(value || "") not in ["", "a"], do: refute(text =~ value)
      for part <- ~w(invented password pass# db.example.test), do: refute(text =~ part)
      for {other, _} <- Map.delete(wrong, name), do: refute(text =~ other)
    end

    assert {:error, text} = ServerMode.read(%{"KOBA_SERVER" => "true"}, :prod)
    for {name, _} <- wrong, do: assert(text =~ name)
  end

  test "K36-AC11 a good address of the database is good, also with an encoded password" do
    for address <- [
          "ecto://db.example.test/koba",
          "postgres://invented:pass%23w%2Ford%3F@koba_db:5432/koba?ssl=true&pool_size=5",
          "ecto://invented:pass%word@db.example.test/koba",
          "postgresql://invented:password@127.0.0.1/koba",
          "ecto://invented:password@[::1]:5432/koba"
        ],
        do:
          assert({:ok, _} = ServerMode.read(%{@good | "DATABASE_URL" => address}, :prod), address)
  end

  test "K36-AC11 only a build for production is a server, and it is nothing else" do
    for build <- [:dev, :test] do
      assert ServerMode.read(%{}, build) == {:ok, nil}
      assert ServerMode.read(%{"KOBA_SERVER" => ""}, build) == {:ok, nil}
      assert {:error, text} = ServerMode.read(@good, build)
      assert text =~ "KOBA_SERVER"
    end

    for value <- [nil, ""] do
      assert {:error, text} = ServerMode.read(%{@good | "KOBA_SERVER" => value}, :prod)
      assert text =~ "KOBA_SERVER"
    end

    for value <- ~w(false TRUE 1 yes), build <- [:prod, :dev, :test] do
      assert {:error, text} = ServerMode.read(%{@good | "KOBA_SERVER" => value}, build)
      assert text =~ "KOBA_SERVER"
      refute text =~ value <> " "
    end
  end

  test "K36-AC11 the real program ends before it opens a port" do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :ok = :gen_tcp.close(socket)

    script =
      "Application.put_env(:koba, KobaWeb.Endpoint, http: [ip: {127, 0, 0, 1}, port: #{port}], server: true)
    result = Application.ensure_all_started(:koba)
    open? = match?({:ok, _}, :gen_tcp.connect({127, 0, 0, 1}, #{port}, []))
    IO.puts(\"open: \#{open?}, error: \#{match?({:error, _}, result)}\")"

    {output, _status} =
      System.cmd("mix", ["run", "--no-compile", "--no-start", "-e", script],
        env: [{"MIX_ENV", "test"} | Map.to_list(@good)],
        stderr_to_stdout: true
      )

    assert output =~ "open: false, error: true"
    assert output =~ "KOBA_SERVER"
    refute output =~ "invented-secret"
  end
end
