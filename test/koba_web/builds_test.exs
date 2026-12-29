defmodule KobaWeb.BuildsTest do
  @moduledoc "The settings of the development copy and of the release of `docs/specs/k51-fast-restart.md`."
  use ExUnit.Case, async: true

  defp endpoint(file, env),
    do: Config.Reader.read!(file, env: env)[:koba][KobaWeb.Endpoint]

  test "K51-AC12 the browser loads the files of this checkout again, and not the ones of a worktree" do
    patterns = endpoint("config/runtime.exs", :dev)[:live_reload][:patterns]
    # The file watcher gives full paths.
    again? = fn path -> Enum.any?(patterns, &(Path.absname(path) =~ &1)) end

    assert again?.("priv/static/assets/css/app.css")
    assert again?.("lib/koba_web/live/home_live.ex")
    assert again?.("lib/koba_web/router.ex")
    refute again?.(".worktrees/other/lib/koba_web/live/home_live.ex")
    refute again?.("lib/koba/work.ex")
  end

  test "K51-AC10 the release listens on this computer only, and has no code reload" do
    config = Config.Reader.read!("config/config.exs", env: :local)[:koba]
    assert config[:build] == :local
    assert config[KobaWeb.Endpoint][:http][:ip] == {127, 0, 0, 1}
    refute config[KobaWeb.Endpoint][:code_reloader]
    refute config[KobaWeb.Endpoint][:debug_errors]
    refute config[:dev_routes]
  end
end
