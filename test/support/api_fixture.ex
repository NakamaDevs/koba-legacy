defmodule Koba.ApiFixture do
  @moduledoc """
  A home folder with a key, synthetic tickets and runs, and a real server on a free port of loopback,
  for the tests of `docs/specs/k29-use-koba-from-outside.md`. No test uses port 4150 or the key of the
  owner.

  As a plug, it calls a function behind the page of errors for development.
  """
  use Plug.Debugger, otp_app: :koba

  import ExUnit.Callbacks

  alias Koba.{Cleanup, Observer, Repo}
  alias Koba.Api.Key
  alias Koba.Tickets.Issue
  alias Koba.Work.{Attempts, Decision, Questions, Run}

  @now ~U[2026-12-26 10:00:00Z]

  def init(function), do: function
  def call(conn, function), do: function.(conn)

  @doc "As an adapter of `Req`, it is a tracker that does not answer, and it tells the test."
  def run(request) do
    send(List.last(Process.get(:"$callers", [self()])), :tracker_asked)
    {request, RuntimeError.exception("no network")}
  end

  @doc "A new home folder. The programs of Koba and the key are there, and not in the real one."
  def home! do
    home = Path.join(System.tmp_dir!(), "koba-api-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    before = Application.get_env(:koba, :work_environment)
    Application.put_env(:koba, :work_environment, [{"HOME", home}])

    on_exit(fn ->
      if before,
        do: Application.put_env(:koba, :work_environment, before),
        else: Application.delete_env(:koba, :work_environment)

      File.rm_rf(home)
    end)

    home
  end

  @doc "The same with a key. Gives the folder and the key."
  def key! do
    home = home!()
    :ok = Key.create()
    {home, home |> Path.join(".koba/api-key") |> File.read!() |> String.trim()}
  end

  @doc "Sends a request with the key of `key!/0`, without a server. Gives the status and the answer."
  def ask(method, address, body \\ nil) do
    key = Koba.Work.home() |> Path.join(".koba/api-key") |> File.read!() |> String.trim()

    conn =
      method
      |> Plug.Test.conn(address, body && Jason.encode!(body))
      |> Map.put(:host, "localhost")
      |> Plug.Conn.put_req_header("authorization", "Bearer " <> key)
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> KobaWeb.Endpoint.call([])

    {conn.status, Jason.decode!(conn.resp_body)}
  end

  @doc """
  The port of a server that answers with this function, or with Koba. With an ID, `stop_supervised!/1` can
  stop it, and with a port, another one starts there.
  """
  def server!(function \\ &KobaWeb.Endpoint.call(&1, []), id \\ make_ref(), port \\ 0) do
    options = [plug: {__MODULE__, function}, ip: {127, 0, 0, 1}, port: port, startup_log: false]
    server = start_supervised!({Bandit, options}, id: id)
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    port
  end

  @doc """
  A free port that stays free while no server of the test uses it. The system gives the ports from 32768
  (Linux) or 49152 (macOS) to any program that asks for port 0 or opens a connection, so such a port can
  be gone when a test starts its server there again. This port is below them.
  """
  def quiet_port! do
    port = Enum.random(20_000..32_000)

    case :gen_tcp.listen(port, ip: {127, 0, 0, 1}) do
      {:ok, socket} ->
        :ok = :gen_tcp.close(socket)
        port

      {:error, :eaddrinuse} ->
        quiet_port!()
    end
  end

  @doc """
  Runs the real command in another folder. Gives its standard output, its standard error, and its exit
  status.
  """
  def koba(home, port, arguments, environment \\ []) do
    folder = Path.join(home, "another folder")
    File.mkdir_p!(folder)
    # Two commands can run at the same time.
    errors = Path.join(home, "errors.#{System.unique_integer([:positive])}")

    {output, status} =
      System.cmd(
        "sh",
        ["-c", ~s(errors=$1; shift; exec "$@" 2>"$errors"), "sh", errors, command()] ++ arguments,
        cd: folder,
        env: [{"HOME", home}, {"KOBA_PORT", to_string(port)}] ++ environment
      )

    {output, File.read!(errors), status}
  end

  def command, do: Path.expand("bin/koba")

  @doc "Runs a command of README.md with this home folder. Gives its output and its exit status."
  def documented(command, home), do: System.cmd("sh", ["-c", command], env: [{"HOME", home}])

  @doc "Sends each action of the domain to the test as `{:action, name}`."
  def watch_actions! do
    test = self()
    id = make_ref()

    :telemetry.attach(
      id,
      [:ash, :api, :action, :start],
      fn _event, _numbers, about, _config -> send(test, {:action, about.action}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  def issue(number, fields \\ []) do
    struct!(
      %Issue{
        number: number,
        title: "Synthetic #{number}",
        url: "https://example.test/issues/#{number}",
        created_at: ~U[2026-12-14 08:00:00Z],
        board_status: "Todo",
        comments: []
      },
      fields
    )
  end

  def observe!(repository \\ "example/repo", issues),
    do: :ok = Observer.observe(repository, fn _ -> {:ok, %{issues: issues, tags: []}} end)

  @doc """
  Replaces GitHub and Linear with these issues, or with a function. Each read tells the test
  `{:tracker, repository}`.
  """
  def tracker!(issues) do
    test = self()

    answer =
      if is_function(issues), do: issues, else: fn _ -> {:ok, %{issues: issues, tags: []}} end

    Application.put_env(:koba, :read_tracker, fn repository ->
      send(test, {:tracker, repository})
      answer.(repository)
    end)

    # The read of one ticket, from the same list. A ticket that is not there does not exist.
    Application.put_env(:koba, :read_one, fn repository, number, _config ->
      send(test, {:tracker, repository})

      with {:ok, %{issues: issues, tags: tags}} <- answer.(repository) do
        case Enum.find(issues, &(to_string(&1.number) == number)) do
          nil -> {:error, :not_found}
          issue -> {:ok, %{issue: issue, tags: tags, closed_at: nil}}
        end
      end
    end)

    on_exit(fn ->
      Application.delete_env(:koba, :read_tracker)
      Application.delete_env(:koba, :read_one)
    end)
  end

  def close!(repository \\ "example/repo", number) do
    closed = %{
      "repository" => repository,
      "number" => number,
      "title" => "Synthetic #{number}",
      "url" => "https://example.test/issues/#{number}",
      "closed_at" => "2026-12-25T10:00:00Z"
    }

    :ok = Cleanup.observe(fn -> %{items: [], shared: []} end, fn -> {:ok, [closed]} end)
  end

  @doc "A run. `tries` has the step, the kind, the state, and other fields of each attempt."
  def run!(number, fields \\ [], tries \\ []) do
    run =
      Repo.insert!(
        struct!(
          %Run{
            id: Ecto.UUID.generate(),
            repository: "example/repo",
            number: to_string(number),
            title: "Synthetic #{number}",
            place: "headless",
            clone: "repo",
            folder: ".worktrees/GH-#{number}-synthetic",
            branch: "feat/GH-#{number}-synthetic",
            state: "working",
            step: 7,
            started_at: @now,
            changed_at: @now
          },
          fields
        )
      )

    for {step, kind, state, more} <- tries, reduce: [] do
      attempts ->
        {:ok, attempt} = Attempts.start(run, attempts, step, kind, [state: state] ++ more)
        attempts ++ [attempt]
    end

    run
  end

  @doc """
  Waits until a run on Rex with a silent Claude does not change any more. The first step is a program
  that ends at once, so its tab is not the last one. The run is quiet when Claude has its tab.
  """
  def settled(id) do
    Koba.AgentFixture.wait_for(id, fn run ->
      last = run |> Attempts.list() |> List.last()
      # A new attempt has no tab yet, and the run can still have the tab of the attempt before it.
      claude? = last != nil and last.kind != "program" and last.block != nil
      run.finished_at != nil or (claude? and run.block == last.block)
    end)
  end

  def said(text), do: [handoff: %{"result" => "done", "summary" => text}]

  def decide!(run, step, text, reason) do
    attempt = run |> Attempts.list() |> Enum.filter(&(&1.step == step)) |> List.last()
    decision = %Decision{run_id: run.id, attempt_id: attempt.id, text: text, reason: reason}
    Repo.insert!(decision)
  end

  @doc "A question after the last attempt of a run with steps."
  def ask!(run, changes \\ %{}) do
    question =
      Koba.AgentFixture.question()
      |> Map.merge(%{"reason" => "product_choice", "needed_step" => 8})
      |> Map.merge(changes)

    Questions.ask(run, List.last(Attempts.list(run)), [question])
  end

  @doc """
  The stored run of a ticket of Koba, `"58"` or `"38"`, with its open ticket. Gives the run and the stored data.
  See `test/support/stored_runs.json`.
  """
  def stored!(number) do
    stored = "test/support/stored_runs.json" |> File.read!() |> Jason.decode!() |> Map.get(number)
    ticket = stored["ticket"]
    time = fn text -> text && text |> DateTime.from_iso8601() |> elem(1) end

    issue =
      issue(ticket["number"],
        title: ticket["title"],
        url: ticket["url"],
        body: ticket["body"],
        board_status: "In Progress"
      )

    observe!(stored["repository"], [issue])

    fields =
      for {key, value} <- stored["run"],
          do:
            {String.to_existing_atom(key),
             if(String.ends_with?(key, "_at"), do: time.(value), else: value)}

    tries =
      for step <- stored["steps"], step["tries"] > 0 do
        more = if step["summary"], do: said(step["summary"]), else: []
        {step["number"], "claude", step["state"], more}
      end

    run =
      run!(
        ticket["number"],
        [repository: stored["repository"], title: ticket["title"], changed_at: @now] ++ fields,
        tries
      )

    {run, stored}
  end
end
