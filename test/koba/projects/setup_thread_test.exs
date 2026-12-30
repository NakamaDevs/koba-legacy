defmodule Koba.Projects.SetupThreadTest do
  @moduledoc """
  The Discord thread of a project, with a false Discord. No test asks the real one. See issues 94 and 200.
  """
  use Koba.DataCase, async: false

  alias Koba.Projects.Setup
  alias Koba.Workspace

  @fields %{
    "name" => "Shop",
    "repository" => "example/shop",
    "purpose" => "Sells things.",
    "items" => %{"discord" => "true"}
  }

  setup do
    token = System.get_env("KOBA_DISCORD_TOKEN")
    System.delete_env("KOBA_DISCORD_TOKEN")
    file = Application.get_env(:koba, :config_file)
    path = Path.join(System.tmp_dir!(), "koba-#{System.unique_integer([:positive])}.json")

    File.write!(
      path,
      Jason.encode!(%{
        "schema_version" => 1,
        "discord" => %{
          "url" => "https://oshaberi.example.com",
          "guild" => "10001",
          "threads" => %{"Other" => "20001"}
        },
        "repositories" => [%{"repository" => "example/shop"}]
      })
    )

    Application.put_env(:koba, :config_file, path)
    Application.put_env(:koba, :discord_options, plug: {Req.Test, __MODULE__}, retry: false)
    :ok = Workspace.read_config(path)

    on_exit(fn ->
      Application.delete_env(:koba, :discord_options)

      if file,
        do: Application.put_env(:koba, :config_file, file),
        else: Application.delete_env(:koba, :config_file)

      if token,
        do: System.put_env("KOBA_DISCORD_TOKEN", token),
        else: System.delete_env("KOBA_DISCORD_TOKEN")

      for name <- [path, path <> ".before", path <> ".new"], do: File.rm(name)
    end)

    {:ok, path: path}
  end

  # A false Discord with one text channel and one thread of koba.json in it. `create` is the status of a POST.
  defp discord!(archived \\ [], create \\ 201) do
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      "/api/v10" <> path = conn.request_path
      send(test, {conn.method, path})

      case {conn.method, path} do
        {"GET", "/guilds/10001/threads/active"} ->
          Req.Test.json(conn, %{
            "threads" => [%{"id" => "20001", "name" => "Other", "parent_id" => "30001"}]
          })

        {"GET", "/channels/30001"} ->
          Req.Test.json(conn, %{"id" => "30001", "name" => "projects", "type" => 0})

        {"GET", "/channels/30001/threads/archived/public"} ->
          Req.Test.json(conn, %{"threads" => archived})

        {"POST", "/channels/30001/threads"} ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)

          send(
            test,
            {:made, Jason.decode!(body), Plug.Conn.get_req_header(conn, "authorization")}
          )

          conn
          |> Plug.Conn.put_status(create)
          |> Req.Test.json(if(create == 201, do: %{"id" => "40001", "name" => "Shop"}, else: %{}))
      end
    end)
  end

  defp step!(fields \\ @fields) do
    assert {:ok, plan} = Setup.plan(fields)
    {plan, Enum.find(plan.steps, &(&1.kind == "discord"))}
  end

  defp threads(path), do: Jason.decode!(File.read!(path))["discord"]["threads"]

  test "without a token, a person makes the thread, and Koba asks Discord nothing" do
    discord!()
    {plan, step} = step!()

    assert step.person?
    assert step.text =~ "Koba cannot make a thread, so a person"
    assert step.note =~ "KOBA_DISCORD_TOKEN"

    assert {:ok, action} = Setup.run(plan.input, "discord")
    assert action.result["path"] == "/plan?repos=example/shop"
    refute_received {_method, _path}
  end

  test "the preview only reads, and two clicks make one thread", %{path: path} do
    System.put_env("KOBA_DISCORD_TOKEN", "synthetic")
    discord!()
    {plan, step} = step!()

    refute step.person?
    assert step.place == "Discord, server 10001, channel projects"
    assert step.text == "Name: Shop"
    assert step.existing == nil
    refute_received {"POST", _path}
    assert threads(path) == %{"Other" => "20001"}

    assert {:ok, action} = Setup.run(plan.input, "discord")
    assert action.state == "done"
    assert action.result["id"] == "40001"
    assert action.result["url"] == "https://discord.com/channels/10001/40001"

    assert_received {:made, %{"name" => "Shop", "type" => 11}, ["Bot synthetic"]}
    assert threads(path) == %{"Other" => "20001", "Shop" => "40001"}

    assert {:error, "This is done already. Koba makes no second one."} =
             Setup.run(plan.input, "discord")

    refute_received {:made, _body, _token}

    # The preview after that: koba.json has the thread, so there is nothing to confirm.
    {_plan, step} = step!()
    assert step.there?
  end

  test "with a thread of the same name, Koba offers it and makes no new one", %{path: path} do
    System.put_env("KOBA_DISCORD_TOKEN", "synthetic")
    discord!([%{"id" => "50001", "name" => "shop", "parent_id" => "30001"}])
    {plan, step} = step!()

    assert step.existing == %{"id" => "50001", "name" => "shop"}

    assert {:error, "The thread shop is there already" <> _} = Setup.run(plan.input, "discord")
    assert {:ok, action} = Setup.run(plan.input, "discord", step.existing)
    assert action.result["connected"]
    assert threads(path)["Shop"] == "50001"
    refute_received {"POST", _path}
  end

  test "without the permission, a person makes the thread", %{path: path} do
    System.put_env("KOBA_DISCORD_TOKEN", "synthetic")
    discord!([], 403)
    {plan, step} = step!()
    refute step.person?

    assert {:ok, action} = Setup.run(plan.input, "discord")
    assert action.result["path"] == "/plan?repos=example/shop"
    assert_received {:made, _body, _token}
    assert threads(path) == %{"Other" => "20001"}
  end

  test "an answer that does not arrive is unsure, and Koba does not try again" do
    System.put_env("KOBA_DISCORD_TOKEN", "synthetic")
    discord!([], 502)
    {plan, _step} = step!()

    assert {:unsure, text} = Setup.run(plan.input, "discord")
    assert text =~ "Look in Discord"
    assert {:error, "Koba does not know" <> _} = Setup.run(plan.input, "discord")
    assert_received {:made, _body, _token}
    refute_received {:made, _body, _token}
  end
end
