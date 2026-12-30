defmodule KobaWeb.RepositoriesLiveTest do
  use KobaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  test "K58-AC1 K58-AC3 preview one repository and clear an outdated result", %{conn: conn} do
    {:ok, view, _} = live(%{conn | host: "localhost"}, ~p"/repositories")
    assert has_element?(view, "#repository-setup")
    view |> form("#preview-form", preview: %{repository: "invalid"}) |> render_submit()
    assert has_element?(view, "#preview-error", "owner/name")
    view |> form("#preview-form", preview: %{repository: "example/demo"}) |> render_submit()
    assert has_element?(view, "#preview-json", "example/demo")
    # The same entry in words, with what Koba does not have (#123).
    assert has_element?(view, "#preview-clone", "No clone in this workspace")
    assert has_element?(view, "#preview-tracker", "GitHub issues of example/demo")
    assert has_element?(view, "#preview-branch", "Not known")
    assert has_element?(view, "#preview-workflow", "the branch main")
    assert has_element?(view, "#preview-missing li", "A clone of this repository")
    assert has_element?(view, "#preview-workspace")
    assert has_element?(view, "#preview-next", "clone")
    assert has_element?(view, "#preview-copy")
    refute Koba.Config.find(Koba.Workspace.config(), "example/demo")
    send(view.pid, :workspace_observed)
    refute has_element?(view, "#preview-json")
  end

  test "K58-AC3 a remote visitor cannot request a local preview", %{conn: conn} do
    conn = put_req_header(conn, "x-forwarded-for", "192.0.2.1")
    {:ok, view, _} = live(conn, ~p"/repositories")
    refute has_element?(view, "#repository-setup")
    render_hook(view, "preview", %{"preview" => %{"repository" => "example/app"}})
    refute has_element?(view, "#preview-json")
    assert has_element?(view, "#flash-error")
  end

  test "K71-AC4 the local page previews workspace import without saving", %{conn: conn} do
    {:ok, view, _} = live(%{conn | host: "localhost"}, ~p"/repositories")
    assert has_element?(view, "#workspace-import-preview", "Preview only")
    assert has_element?(view, "#workspace-import-counts")
    refute has_element?(view, "#workspace-import-save")
  end

  test "K71-AC4 local settings edits one pinned workspace without exposing its path", %{
    conn: conn
  } do
    root = Path.join(System.tmp_dir!(), "workspace-ui-#{System.unique_integer([:positive])}")
    directory = Path.join([root, ".koba", "workspaces"])
    File.mkdir_p!(directory)
    File.chmod!(directory, 0o700)
    before = Application.fetch_env!(:koba, :workspace)
    Application.put_env(:koba, :workspace, root)

    on_exit(fn ->
      Application.put_env(:koba, :workspace, before)
      File.rm_rf(root)
    end)

    binding = %{"node" => "local", "name" => "main", "path" => root}
    legacy = %{"schema_version" => 1, "repositories" => []}

    {:ok, registry, id} =
      Koba.Workspaces.Registry.import_legacy(Koba.Workspaces.Registry.empty(), legacy, binding)

    file = Koba.Workspaces.Registry.path(root)
    :ok = Koba.Workspaces.Registry.save(file, registry)
    {:ok, prior} = Koba.Workspaces.Registry.pin(registry, id)
    {:ok, view, html} = live(%{conn | host: "localhost"}, ~p"/repositories")
    assert has_element?(view, "#workspace-#{id}", id)
    refute html =~ root

    view
    |> form("#workspace-repository-#{id}",
      workspace_repository: %{repository: "example/new", root: "main"}
    )
    |> render_submit()

    assert has_element?(view, "#workspace-#{id}", "example/new")
    assert {:ok, changed} = Koba.Workspaces.Registry.load(file)
    assert {:ok, %{version: version}} = Koba.Workspaces.Registry.pin(changed, id)
    assert version != prior.version
    assert {:ok, ^prior} = Koba.Workspaces.Registry.version(changed, id, prior.version)

    render_hook(view, "workspace-repository", %{
      "workspace_repository" => %{
        "id" => id,
        "version" => prior.version,
        "root" => "main",
        "repository" => "example/stale"
      }
    })

    assert {:ok, ^changed} = Koba.Workspaces.Registry.load(file)
  end

  test "K3-AC3 shows the counts of a repository and the totals", %{conn: conn} do
    repository = %{
      "path" => "app",
      "parent" => nil,
      "repository" => "Example/app",
      "submodule" => false,
      "meta" => true,
      "worktrees" => 3,
      "last_commit_at" => "2026-12-20T10:00:00Z",
      "commits" => %{Date.to_iso8601(Date.utc_today()) => 4}
    }

    counts = %{
      "repository" => "Example/app",
      "url" => "https://github.com/Example/app",
      "pushed_at" => "2026-12-21T10:00:00Z",
      "archived" => false,
      "issues" => 32,
      "pulls" => 5,
      "commits" => 0
    }

    :ok =
      Koba.Workspace.observe(
        fn -> %{repositories: [repository], tickets: %{}} end,
        fn -> {:ok, [counts]} end
      )

    {:ok, view, _html} = live(conn, ~p"/repositories")
    assert has_element?(view, "#repository-app [data-column=issues]", "32")
    assert has_element?(view, "#repository-app [data-column=pulls]", "5")
    assert has_element?(view, "#repository-app [data-column=worktrees]", "3")
    assert has_element?(view, "#repository-app [data-column=commits]", "4")
    assert has_element?(view, "#total-issues", "32")
    assert has_element?(view, "header a", "Tickets")
  end

  test "K37-AC17 a server says which setting is missing or wrong", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/repositories")
    refute has_element?(view, "#no-owners")

    Koba.ServerFixture.server!()
    start_supervised!(Koba.Computers.Connections)
    conn = Koba.ServerFixture.visitor(conn, Koba.ServerFixture.session!())
    Application.put_env(:koba, :config_text, "{")
    on_exit(fn -> Application.delete_env(:koba, :config_text) end)
    {:error, _} = Koba.Workspace.read_config()

    {:ok, view, _html} = live(conn, ~p"/repositories")
    assert has_element?(view, "#no-owners", "KOBA_CONFIG_JSON")
    assert has_element?(view, "#config-error", "KOBA_CONFIG_JSON has an error")

    text = ~s({"schema_version": 1, "github_owners": ["example"]})
    Application.put_env(:koba, :config_text, text)
    :ok = Koba.Workspace.read_config()
    {:ok, view, _html} = live(conn, ~p"/repositories")
    refute has_element?(view, "#no-owners")
    refute has_element?(view, "#config-error")
  end

  test "K6-AC3 opens the tickets of one repository or of a selection", %{conn: conn} do
    count = fn name ->
      %{
        "repository" => "Example/#{name}",
        "url" => "https://github.com/Example/#{name}",
        "pushed_at" => "2026-12-21T10:00:00Z",
        "archived" => false,
        "issues" => 2,
        "pulls" => 0,
        "commits" => 0
      }
    end

    root = %{
      "path" => ".",
      "parent" => nil,
      "repository" => "Example/root",
      "submodule" => false,
      "meta" => false,
      "worktrees" => 0,
      "last_commit_at" => nil,
      "commits" => %{}
    }

    :ok =
      Koba.Workspace.observe(
        fn -> %{repositories: [root], tickets: %{}} end,
        fn -> {:ok, Enum.map(~w(root one two), count)} end
      )

    {:ok, view, _html} = live(conn, ~p"/repositories")
    koba = ~p"/tickets?#{[repos: "Example/one"]}"

    assert has_element?(
             view,
             ~s(#github-one a[href="#{koba}"][aria-label="Tickets of one in Koba"])
           )

    assert has_element?(view, ~s(#github-one a[href="https://github.com/Example/one"]))
    refute has_element?(view, "#open-selection")

    view |> element("#github-one input[type=checkbox]") |> render_click()
    view |> element("#github-two input[type=checkbox]") |> render_click()
    both = ~p"/tickets?#{[repos: "Example/one,Example/two"]}"
    assert has_element?(view, ~s(#open-selection[href="#{both}"]), "2")
  end

  test "the page says that the first read is not complete", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/repositories")
    assert has_element?(view, "#first-read")
    :ok = Koba.Workspace.observe(fn -> %{repositories: [], tickets: %{}} end, fn -> {:ok, []} end)
    refute has_element?(view, "#first-read")
  end
end
