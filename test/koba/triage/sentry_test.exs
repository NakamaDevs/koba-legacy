defmodule Koba.Triage.SentryTest do
  @moduledoc """
  The source Sentry of the triage, with a false Sentry. No test asks the real one. See issues 12 and 165.
  """
  use Koba.DataCase, async: false

  alias Koba.Tasks.Run
  alias Koba.Triage.{Event, Sentry, Sources}
  alias Koba.{Repo, Triage, Workspace}

  @variables ~w(SENTRY_AUTH_TOKEN SENTRY_ORG SENTRY_URL SENTRY_PROJECTS)
  @line "** (RuntimeError) the payment service gave no answer"

  setup do
    old = Map.new(@variables, &{&1, System.get_env(&1)})
    for name <- @variables, do: System.delete_env(name)
    Application.put_env(:koba, :sentry_options, plug: {Req.Test, __MODULE__}, retry: false)

    on_exit(fn ->
      Application.delete_env(:koba, :sentry_options)

      for {name, value} <- old,
          do: if(value, do: System.put_env(name, value), else: System.delete_env(name))
    end)

    config = %{
      "schema_version" => 1,
      "repositories" => [%{"repository" => "example/shop"}, %{"repository" => "example/site"}]
    }

    path = Path.join(System.tmp_dir!(), "koba-#{System.unique_integer([:positive])}.json")
    File.write!(path, Jason.encode!(config))
    :ok = Workspace.read_config(path)
    File.rm!(path)
    :ok
  end

  defp on! do
    System.put_env("SENTRY_AUTH_TOKEN", "synthetic")
    System.put_env("SENTRY_ORG", "example")
  end

  defp issue(fields) do
    Map.merge(
      %{
        "id" => "1",
        "title" => "RuntimeError: the payment service gave no answer",
        "culprit" => "Shop.Pay.charge/2",
        "level" => "error",
        "count" => "7",
        "firstSeen" => "2026-12-29T10:00:00Z",
        "lastSeen" => "2026-12-30T11:00:00Z",
        "permalink" => "https://sentry.example.test/issues/1/",
        "metadata" => %{"value" => "the payment service gave no answer"},
        "project" => %{"slug" => "shop"}
      },
      fields
    )
  end

  defp sentry!(issues) do
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(test, {:asked, conn.request_path, Plug.Conn.get_req_header(conn, "authorization")})
      Req.Test.json(conn, issues)
    end)
  end

  # What `Koba.Triage.Sources` makes from a failed run with this line in its log.
  defp failed_run do
    now = DateTime.utc_now(:second)

    %{
      repository: "example/shop",
      source: "actions",
      title: "CI fails on main in GitHub Actions",
      text: "CI fails on main in GitHub Actions\n" <> @line,
      place: ".github/workflows/ci.yml",
      version: "0123456789ab",
      url: "https://github.example.test/run/1",
      count: 2,
      first_at: now,
      last_at: now,
      fingerprint: Event.fingerprint("example/shop", Sources.signature("compiled\n" <> @line)),
      detail: %{log: @line, good_at: nil, good_sha: nil}
    }
  end

  test "without a token, the source is off, asks nothing, and says so" do
    sentry!([issue(%{})])

    assert {:off, text} = Sentry.status()
    assert text =~ "SENTRY_AUTH_TOKEN"
    assert Sentry.text() == text
    assert Sentry.events(Workspace.config()) == {[], []}
    refute_received {:asked, _, _}

    System.put_env("SENTRY_AUTH_TOKEN", "synthetic")
    assert {:off, text} = Sentry.status()
    assert text =~ "SENTRY_ORG"
    assert Sentry.events(Workspace.config()) == {[], []}
    refute_received {:asked, _, _}
  end

  test "an open error of a project becomes an event of its repository" do
    on!()

    sentry!([
      issue(%{}),
      issue(%{"id" => "2", "level" => "warning", "title" => "A slow page"}),
      issue(%{"id" => "3", "project" => %{"slug" => "unknown"}}),
      issue(%{"id" => "4", "project" => %{"slug" => "web"}, "title" => "ArgumentError: no page"})
    ])

    System.put_env("SENTRY_PROJECTS", "web=example/site")

    assert {[shop, site], []} = Sentry.events(Workspace.config())
    assert_received {:asked, "/api/0/organizations/example/issues/", ["Bearer synthetic"]}

    assert %{repository: "example/shop", source: "sentry", count: 7} = shop
    assert shop.place == "Shop.Pay.charge/2"
    assert shop.url == "https://sentry.example.test/issues/1/"
    assert shop.first_at == ~U[2026-12-29 10:00:00Z]
    assert site.repository == "example/site"
    assert Sentry.text() =~ "Sentry is on"
  end

  test "an error of the read is in the errors of the sources" do
    on!()
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 403, "no"))

    assert {[], ["Sentry: Sentry refused the token (HTTP 403)"]} =
             Sentry.events(Workspace.config())
  end

  test "one failure that Sentry and GitHub Actions both report gives one triage" do
    on!()
    sentry!([issue(%{})])
    test = self()

    run =
      Repo.insert!(%Run{
        task_id: Triage.id(),
        trigger: "manual",
        state: "running",
        started_at: DateTime.utc_now(:second)
      })

    parts = %{
      sources: fn config ->
        {sentry, errors} = Sentry.events(config)
        {[failed_run() | sentry], errors}
      end,
      collect: fn event, _config ->
        send(test, {:session, event.sources})
        %{similar_issues: []}
      end,
      judge: fn _model, _data ->
        {:ok, %{"broken" => "The payment fails", "severity" => "high"}, 0.0}
      end,
      comment: fn _repository, _number, _text -> flunk("no comment") end
    }

    assert :ok = Triage.run(run, nil, parts)

    assert [event] = Triage.events()
    assert event.sources == ["actions", "sentry"]
    assert event.count == 7
    assert event.sessions == 1
    assert event.triage["broken"] == "The payment fails"
    assert_received {:session, ["actions", "sentry"]}
    refute_received {:session, _}
  end
end
