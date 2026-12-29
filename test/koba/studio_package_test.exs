defmodule Koba.StudioPackageTest do
  @moduledoc "The package Jido Studio and the time of an idle agent. See `docs/specs/k45-see-what-jido-does.md`."
  use ExUnit.Case, async: true

  @commit "63e2effd11ca226f0e01eddfcb90d909efab6d01"

  defp studio, do: List.keyfind(Mix.Project.config()[:deps], :jido_studio, 0)

  defp idle(environment) do
    "config/config.exs"
    |> Config.Reader.read!(env: environment)
    |> get_in([:koba, Koba.Jido, :activation, :idle_residency_timeout])
  end

  test "K45-AC12 the full commit is in mix.exs and mix.lock, and Jido stays" do
    assert {:jido_studio, options} = studio()
    assert options[:github] == "agentjido/jido_studio"
    assert options[:ref] == @commit

    lock = Mix.Dep.Lock.read()
    assert {:git, "https://github.com/agentjido/jido_studio.git", @commit, _} = lock.jido_studio
    assert {:hex, :jido, "3.0.0-beta.3", _, _, _, _, _} = lock.jido
  end

  test "K45-AC7 each build for your computer has Studio, and the build for production does not" do
    assert {:jido_studio, options} = studio()
    assert options[:only] == [:dev, :test, :local]
  end

  test "K45-AC11 an idle agent stays 1 hour here, and 5 minutes on a server" do
    assert idle(:dev) == :timer.hours(1)
    assert idle(:test) == :timer.hours(1)
    assert idle(:local) == :timer.hours(1)
    assert idle(:prod) == :timer.minutes(5)
    assert Koba.Jido.idle_minutes() == 60
  end
end
