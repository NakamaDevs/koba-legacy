defmodule KobaWeb.SourcesAndThreadsLiveTest do
  @moduledoc """
  What the pages Triage and Projects say when Koba has no token for Sentry and none for Discord. See issues
  165 and 200.
  """
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Koba.Workspace

  @variables ~w(SENTRY_AUTH_TOKEN KOBA_DISCORD_TOKEN)

  setup %{conn: conn} do
    old = Map.new(@variables, &{&1, System.get_env(&1)})
    for name <- @variables, do: System.delete_env(name)

    on_exit(fn ->
      for {name, value} <- old, value, do: System.put_env(name, value)
    end)

    {:ok, config} =
      Koba.Config.normalize(%{
        "schema_version" => 1,
        "discord" => %{
          "url" => "https://oshaberi.example.com",
          "guild" => "10001",
          "threads" => %{"Other" => "20001"}
        },
        "repositories" => [%{"repository" => "example/shop"}]
      })

    path = Path.join(System.tmp_dir!(), "koba-#{System.unique_integer([:positive])}.json")
    File.write!(path, Koba.Config.encode(config))
    :ok = Workspace.read_config(path)
    File.rm!(path)
    %{conn: %{conn | host: "localhost"}}
  end

  test "the page Triage says that Sentry is off", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/triage")
    assert view |> element("#sentry-source") |> render() =~ "Sentry is off"
  end

  test "the preview says that a person makes the thread", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/projects")

    html =
      view
      |> form("#setup-form", %{
        "setup" => %{
          "name" => "Shop",
          "repository" => "example/shop",
          "items" => %{
            "config" => "false",
            "linear" => "false",
            "github_issue" => "false",
            "discord" => "true"
          }
        }
      })
      |> render_submit()

    assert html =~ "Koba cannot make a thread, so a person"
    step = view |> element("#setup-step-discord") |> render()
    assert step =~ "Only a person can make this"
    assert step =~ "KOBA_DISCORD_TOKEN"
    assert has_element?(view, "#setup-run-discord")
    refute has_element?(view, "#setup-connect-discord")
  end
end
