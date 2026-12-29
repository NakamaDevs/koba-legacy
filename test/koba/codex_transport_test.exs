defmodule Koba.CodexTransportTest do
  use ExUnit.Case, async: true
  alias Koba.Work.CodexTransport

  @thread "550e8400-e29b-41d4-a716-446655440000"

  setup do
    root = Path.join(System.tmp_dir!(), "koba-codex-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "bin"))
    File.mkdir_p!(Path.join(root, "home"))
    File.chmod!(root, 0o700)
    File.chmod!(Path.join(root, "home"), 0o700)
    executable = Path.join(root, "bin/codex")

    File.write!(executable, """
    #!/bin/sh
    printf '%s\\n' "$@" > "#{root}/args"
    out=
    while [ "$#" -gt 0 ]; do
      if [ "$1" = --output-last-message ]; then out=$2; shift; fi
      shift
    done
    printf '%s' '{"result":"done","summary":"Inspection complete."}' > "$out"
    printf '%s\\n' '{"type":"thread.started","thread_id":"#{@thread}"}'
    printf '%s\\n' '{"type":"turn.completed"}'
    """)

    File.chmod!(executable, 0o700)
    on_exit(fn -> File.rm_rf(root) end)
    %{root: root, home: Path.join(root, "home"), path: Path.join(root, "bin")}
  end

  test "uses a private read-only transport and validates the handoff", ctx do
    assert {:ok, %{thread: @thread, handoff: %{"result" => "done"}}} =
             CodexTransport.run(%{
               isolation: :verified_text_only,
               on_thread: fn _ -> :ok end,
               home: ctx.home,
               path: ctx.path,
               prompt: "Inspect",
               step: 2
             })

    args = File.read!(Path.join(ctx.root, "args"))
    assert args =~ "--sandbox\nread-only\n"
    assert args =~ "--disable\napps\n"
    assert args =~ "--output-schema\n"
    refute args =~ "--dangerously-bypass"
  end

  test "refuses a caller without verified isolation", ctx do
    assert {:error, :unsafe_scope} =
             CodexTransport.run(%{home: ctx.home, path: ctx.path, prompt: "Inspect", step: 2})

    refute File.exists?(Path.join(ctx.root, "args"))
  end

  test "resumes only the exact saved thread", ctx do
    assert {:ok, %{thread: @thread}} =
             CodexTransport.run(%{
               isolation: :verified_text_only,
               on_thread: fn _ -> :ok end,
               home: ctx.home,
               path: ctx.path,
               prompt: "Continue",
               step: 2,
               thread: @thread
             })

    assert File.read!(Path.join(ctx.root, "args")) =~ "resume\n#{@thread}\n"

    assert {:error, :invalid_request} =
             CodexTransport.run(%{
               isolation: :verified_text_only,
               on_thread: fn _ -> :ok end,
               home: ctx.home,
               path: ctx.path,
               prompt: "Continue",
               step: 2,
               thread: "--last"
             })
  end

  test "saves the thread before the command ends", ctx do
    owner = self()

    File.write!(Path.join(ctx.path, "codex"), """
    #!/bin/sh
    out=
    while [ "$#" -gt 0 ]; do
      if [ "$1" = --output-last-message ]; then out=$2; shift; fi
      shift
    done
    printf '%s\\n' '{"type":"thread.started","thread_id":"#{@thread}"}'
    while [ ! -f "#{ctx.root}/continue" ]; do /bin/sleep 0.02; done
    printf '%s' '{"result":"done","summary":"Inspection complete."}' > "$out"
    printf '%s\\n' '{"type":"turn.completed"}'
    """)

    task =
      Task.async(fn ->
        CodexTransport.run(%{
          isolation: :verified_text_only,
          home: ctx.home,
          path: ctx.path,
          prompt: "Inspect",
          step: 2,
          on_thread: fn id ->
            send(owner, {:saved, id})
            :ok
          end
        })
      end)

    assert_receive {:saved, @thread}, 3_000
    File.write!(Path.join(ctx.root, "continue"), "")
    assert {:ok, %{thread: @thread}} = Task.await(task, 5_000)
  end

  test "a failed thread checkpoint cannot report success", ctx do
    assert {:error, {:uncertain, nil}} =
             CodexTransport.run(%{
               isolation: :verified_text_only,
               home: ctx.home,
               path: ctx.path,
               prompt: "Inspect",
               step: 2,
               on_thread: fn _ -> {:error, :unavailable} end
             })
  end

  test "rejects an invalid handoff and a changed thread", ctx do
    executable = Path.join(ctx.path, "codex")

    File.write!(executable, """
    #!/bin/sh
    out=
    while [ "$#" -gt 0 ]; do
      if [ "$1" = --output-last-message ]; then out=$2; shift; fi
      shift
    done
    printf '%s' '{"result":"done"}' > "$out"
    printf '%s\\n' '{"type":"thread.started","thread_id":"#{@thread}"}' '{"type":"turn.completed"}'
    """)

    request = %{
      isolation: :verified_text_only,
      on_thread: fn _ -> :ok end,
      home: ctx.home,
      path: ctx.path,
      prompt: "Inspect",
      step: 2
    }

    assert {:error, {:uncertain, @thread}} = CodexTransport.run(request)

    assert {:error, {:uncertain, nil}} =
             CodexTransport.run(Map.put(request, :thread, "550e8400-e29b-41d4-a716-446655440001"))
  end

  test "a lost reply is unknown and cannot manufacture a handoff", ctx do
    File.write!(
      Path.join(ctx.path, "codex"),
      "#!/bin/sh\nprintf '%s\\n' '{\"type\":\"thread.started\",\"thread_id\":\"#{@thread}\"}'\nexit 1\n"
    )

    assert {:error, {:uncertain, @thread}} =
             CodexTransport.run(%{
               isolation: :verified_text_only,
               on_thread: fn _ -> :ok end,
               home: ctx.home,
               path: ctx.path,
               prompt: "Inspect",
               step: 2
             })
  end
end
