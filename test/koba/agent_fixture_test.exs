defmodule Koba.AgentFixtureTest do
  # The fixture changes the settings of the application.
  use Koba.DataCase, async: false

  test "K32-AC8 the home folder of a false agent is in the temporary folder of the run" do
    root = Koba.AgentFixture.agents!()
    home = Application.get_env(:koba, :work_environment) |> Map.new() |> Map.fetch!("HOME")

    assert home == Path.join(root, "home")
    assert File.dir?(home)
    assert String.starts_with?(home, System.tmp_dir!() <> "/")
    assert Path.basename(System.tmp_dir!()) =~ ~r/^koba-test-/
    refute String.starts_with?(home, System.user_home!() <> "/")
  end
end
