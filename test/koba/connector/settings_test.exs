defmodule Koba.Connector.SettingsTest do
  use ExUnit.Case, async: true

  alias Koba.Connector.Settings

  @folder %{"name" => "work", "path" => "~/projects", "skip" => ["old", "a/b/"]}
  @file_ %{"server" => "http://127.0.0.1:4150", "folders" => [@folder]}

  setup {Koba.FolderFixture, :folder}

  setup %{tmp_dir: home} do
    File.mkdir!(Path.join(home, ".koba"))
    %{path: Path.join(home, ".koba/connector.json")}
  end

  defp read(context, settings) do
    text = if is_binary(settings), do: settings, else: Jason.encode!(settings)
    File.write!(context.path, text)
    result = Settings.read(context.tmp_dir)
    # The connector never writes this file.
    assert File.read!(context.path) == text
    result
  end

  test "K34-AC8 reads the server and the folders", context do
    assert {:ok, settings} = read(context, @file_)
    assert %{host: "127.0.0.1", port: 4150} = settings.server

    assert settings.folders == [
             %{name: "work", path: Path.join(context.tmp_dir, "projects"), skip: ["old", "a/b"]}
           ]
  end

  test "K34-AC8 an error in the file gives no settings", context do
    assert {:error, text} = Settings.read(context.tmp_dir)
    assert text =~ "is missing"

    folders = fn change -> %{@file_ | "folders" => [Map.merge(@folder, change)]} end

    for {settings, reason} <- [
          {"{", "not a JSON object"},
          {"[]", "not a JSON object"},
          {Map.put(@file_, "key", "secret"), "unknown field"},
          {Map.delete(@file_, "folders"), "missing"},
          {%{@file_ | "folders" => []}, "must be a list"},
          {%{@file_ | "folders" => ["work"]}, "a name and a path"},
          {%{@file_ | "folders" => [@folder, %{@folder | "name" => "WORK"}]}, "the same name"},
          {folders.(%{"write" => true}), "unknown field"},
          {folders.(%{"name" => "a/b"}), "the name of a folder"},
          {folders.(%{"name" => ".."}), "the name of a folder"},
          {folders.(%{"path" => "projects"}), "must start with"},
          {folders.(%{"path" => 1}), "must start with"},
          {folders.(%{"skip" => "old"}), "skip must be"},
          {folders.(%{"skip" => ["../x"]}), "skip must be"},
          {folders.(%{"skip" => ["./old"]}), "skip must be"},
          {folders.(%{"skip" => ["/old"]}), "skip must be"}
        ] do
      assert {:error, text} = read(context, settings)
      assert text =~ reason
      refute text =~ "secret"
    end
  end

  test "K34-AC8 a file that another user can write gives no settings", context do
    assert {:ok, _} = read(context, @file_)
    # Another user can read it: it has no secret.
    File.chmod!(context.path, 0o644)
    assert {:ok, _} = Settings.read(context.tmp_dir)

    for mode <- [0o664, 0o646] do
      File.chmod!(context.path, mode)
      assert {:error, text} = Settings.read(context.tmp_dir)
      assert text =~ "another user"
    end

    File.chmod!(context.path, 0o600)
    File.chmod!(Path.dirname(context.path), 0o777)
    assert {:error, _} = Settings.read(context.tmp_dir)
  end

  test "K34-AC17 http:// is only for this computer", context do
    for server <- ["http://localhost:4150", "http://[::1]:4150/", "https://koba.example.test"],
        do: assert({:ok, _} = read(context, %{@file_ | "server" => server}))

    for server <- [
          "http://koba.example.test",
          "http://192.0.2.1:4150",
          "http://127.0.0.1.example.test",
          "http://127.0.0.2:4150",
          "ws://127.0.0.1:4150",
          "127.0.0.1:4150",
          "http://user:secret@127.0.0.1:4150",
          "http://127.0.0.1:4150/path",
          "http://127.0.0.1:4150/?key=secret",
          "http://127.0.0.1:4150/#secret",
          "",
          nil,
          4150
        ] do
      assert {:error, text} = read(context, %{@file_ | "server" => server})
      assert text =~ "http"
      refute text =~ "secret"
    end
  end
end
