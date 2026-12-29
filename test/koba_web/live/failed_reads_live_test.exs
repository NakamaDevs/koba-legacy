defmodule KobaWeb.FailedReadsLiveTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Koba.{Observer, Pulls, Tasks}

  @bad {:error, {:http, 502}}

  test "K53-AC2 the page of each task names the repositories that failed", %{conn: conn} do
    read = fn
      "example/good" -> {:ok, %{issues: [], tags: []}}
      _ -> @bad
    end

    Application.put_env(:koba, :read_tracker, read)
    on_exit(fn -> Application.delete_env(:koba, :read_tracker) end)
    names = ["example/app", "example/good"]
    text = "1 of 2 repositories failed. example/app: no answer (HTTP 502)."

    Tasks.record("read-tickets", "manual", [
      {"tickets", fn -> Observer.Poller.result(Observer.read(names)) end}
    ])

    {:ok, view, _html} = live(conn, ~p"/tasks/read-tickets")
    assert render(view) =~ text

    pulls = fn name, _since -> if name == "example/good", do: {:ok, []}, else: @bad end
    assert Pulls.observe(names, pulls) == {:error, text}
    Tasks.record("read-pulls", "manual", [{"pulls", fn -> Pulls.observe(names, pulls) end}])
    {:ok, view, _html} = live(conn, ~p"/tasks/read-pulls")
    assert render(view) =~ text
  end

  test "K53-AC3 the notice about the key names the place where the owner sets it" do
    notice = fn ->
      render_component(&KobaWeb.CycleComponents.no_linear_key/1, missing?: true)
    end

    assert notice.() =~ "mise.local.toml"
    Application.put_env(:koba, :server_mode, %{})
    on_exit(fn -> Application.delete_env(:koba, :server_mode) end)
    assert notice.() =~ "LINEAR_API_KEY"
    assert notice.() =~ ".env"
    refute notice.() =~ "mise.local.toml"
  end
end
