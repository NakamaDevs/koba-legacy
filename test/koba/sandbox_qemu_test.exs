defmodule Koba.SandboxQemuTest do
  use ExUnit.Case, async: true
  alias Koba.Sandbox.Qemu

  setup do
    root = Path.join(System.tmp_dir!(), "koba-qemu-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    for name <- ~w(qemu img kernel initrd disk), do: File.write!(Path.join(root, name), name)
    for name <- ~w(qemu img), do: File.chmod!(Path.join(root, name), 0o700)

    assets =
      for {key, name} <- [kernel: "kernel", initrd: "initrd", disk: "disk"], into: %{} do
        path = Path.join(root, name)
        {key, %{path: path, sha256: :crypto.hash(:sha256, name) |> Base.encode16(case: :lower)}}
      end

    config = %{
      qemu: Path.join(root, "qemu"),
      qemu_img: Path.join(root, "img"),
      qemu_sha256: hash("qemu"),
      qemu_img_sha256: hash("img"),
      assets: assets,
      memory_mib: 256,
      timeout_ms: 5_000
    }

    on_exit(fn -> File.rm_rf(root) end)
    %{root: root, config: config}
  end

  defp hash(text), do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)

  @trial %{id: "test-1", candidate: "original", seed: 100}

  test "boots only the pinned files with no network and a disposable overlay", ctx do
    owner = self()

    runner = fn args, options ->
      send(owner, {:command, args, options[:cd]})

      if ctx.config.qemu_img in args do
        File.write!(Path.join(options[:cd], "overlay.qcow2"), "overlay")
        {"", 0}
      else
        append = Enum.at(args, Enum.find_index(args, &(&1 == "-append")) + 1)
        [_, nonce] = Regex.run(~r/koba.token=([0-9a-f]+)/, append)
        {"KOBA_RESULT #{nonce} 5050\n", 0}
      end
    end

    assert {:ok,
            %{
              status: :passed,
              cleanup: :confirmed,
              evidence: :guest_report,
              source: :synthetic_fixture,
              scratch_id: "koba-vm-" <> _,
              trial: "test-1",
              asset_digests: %{disk: disk_hash}
            }} = Qemu.run(ctx.config, @trial, runner)

    assert disk_hash == ctx.config.assets.disk.sha256
    assert_receive {:command, create, scratch}
    if :os.type() == {:unix, :darwin}, do: assert(String.starts_with?(scratch, "/private/tmp/"))
    assert ["-f", "qcow2", "-b"] in Enum.chunk_every(create, 3, 1, :discard)
    assert ["-F", "raw"] in Enum.chunk_every(create, 2, 1, :discard)
    assert_receive {:command, boot, ^scratch}
    assert ["-nic", "none"] in Enum.chunk_every(boot, 2, 1, :discard)
    assert ["-nodefaults"] in Enum.chunk_every(boot, 1)
    assert "-no-user-config" in boot
    refute File.exists?(scratch)
    assert File.read!(ctx.config.assets.disk.path) == "disk"
  end

  test "two trials use independent disposable disks", ctx do
    owner = self()

    runner = fn args, options ->
      if ctx.config.qemu_img in args do
        send(owner, {:scratch, options[:cd]})
        File.write!(Path.join(options[:cd], "overlay.qcow2"), "overlay")
        {"", 0}
      else
        append = Enum.at(args, Enum.find_index(args, &(&1 == "-append")) + 1)
        [_, nonce] = Regex.run(~r/koba.token=([0-9a-f]+)/, append)
        {"KOBA_RESULT #{nonce} 5050\n", 0}
      end
    end

    for candidate <- ~w(original candidate) do
      assert {:ok, %{status: :passed, cleanup: :confirmed}} =
               Qemu.run(ctx.config, %{@trial | candidate: candidate}, runner)
    end

    assert_receive {:scratch, first}
    assert_receive {:scratch, second}
    refute first == second
    refute File.exists?(first)
    refute File.exists?(second)
  end

  test "caller loss retains the overlay until the worker stops", ctx do
    owner = self()

    runner = fn args, options ->
      if ctx.config.qemu_img in args do
        File.write!(Path.join(options[:cd], "overlay.qcow2"), "overlay")
        {"", 0}
      else
        send(owner, {:running, self(), options[:cd]})

        receive do
          :finish -> {"", 1}
        end
      end
    end

    task =
      Task.async(fn ->
        Qemu.run(ctx.config, @trial, runner, fn dir -> send(owner, {:cleaned, dir}) end)
      end)

    assert_receive {:running, worker, dir}, 3_000
    Task.shutdown(task, :brutal_kill)
    assert File.exists?(Path.join(dir, "overlay.qcow2"))
    refute_receive {:cleaned, ^dir}, 50
    send(worker, :finish)
    assert_receive {:cleaned, ^dir}, 3_000
    refute File.exists?(dir)
  end

  test "caller loss during overlay creation does not start the guest", ctx do
    owner = self()

    runner = fn args, options ->
      if ctx.config.qemu_img in args do
        send(owner, {:creating, self(), options[:cd]})

        receive do
          :koba_cancel ->
            send(owner, :cancel_received)
            send(self(), :koba_cancel)

            receive do
              :finish ->
                File.write!(Path.join(options[:cd], "overlay.qcow2"), "overlay")
                {"", 0}
            end
        end
      else
        send(owner, :guest_started)
        {"", 1}
      end
    end

    task =
      Task.async(fn ->
        Qemu.run(ctx.config, @trial, runner, fn dir -> send(owner, {:cleaned, dir}) end)
      end)

    assert_receive {:creating, worker, dir}, 3_000
    Task.shutdown(task, :brutal_kill)
    assert_receive :cancel_received, 3_000
    send(worker, :finish)
    assert_receive {:cleaned, ^dir}, 3_000
    refute_receive :guest_started, 50
    refute File.exists?(dir)
  end

  test "a guest timeout retains the overlay when process exit is unknown", ctx do
    owner = self()

    runner = fn args, options ->
      if ctx.config.qemu_img in args do
        send(owner, {:dir, options[:cd]})
        File.write!(Path.join(options[:cd], "overlay.qcow2"), "overlay")
        {"", 0}
      else
        {"", 124}
      end
    end

    assert {:error, {:retained, name}} = Qemu.run(ctx.config, @trial, runner)
    assert_receive {:dir, dir}
    assert Path.basename(dir) == name
    assert File.exists?(Path.join(dir, "overlay.qcow2"))
    File.rm_rf!(dir)
  end

  # The task starts each program with `/usr/bin/sandbox-exec`, which only macOS has.
  @tag :macos
  test "the CLI runs a synthetic adapter fixture without a guest", ctx do
    File.write!(ctx.config.qemu_img, """
    #!/bin/sh
    for last do :; done
    printf overlay > "$last"
    """)

    File.write!(ctx.config.qemu, """
    #!/bin/sh
    case " $* " in *" -nic none "*) ;; *) exit 3 ;; esac
    while [ "$#" -gt 0 ]; do
      if [ "$1" = -append ]; then shift; value=$1; fi
      shift
    done
    token=${value##*koba.token=}
    printf 'KOBA_RESULT %s 5050\\n' "$token"
    """)

    config = %{
      "qemu" => ctx.config.qemu,
      "qemu_img" => ctx.config.qemu_img,
      "qemu_sha256" => hash(File.read!(ctx.config.qemu)),
      "qemu_img_sha256" => hash(File.read!(ctx.config.qemu_img)),
      "kernel" => stringify(ctx.config.assets.kernel),
      "initrd" => stringify(ctx.config.assets.initrd),
      "disk" => stringify(ctx.config.assets.disk),
      "memory_mib" => 256,
      "timeout_ms" => 5_000
    }

    path = Path.join(ctx.root, "config.json")
    File.write!(path, Jason.encode!(config))

    assert :ok =
             Mix.Tasks.Koba.Sandbox.Qemu.run([
               "--config",
               path,
               "--trial",
               "test-1",
               "--candidate",
               "original",
               "--seed",
               "100"
             ])

    File.write!(config["qemu"], File.read!(config["qemu"]) |> String.replace("5050", "5051"))
    failed = Map.put(config, "qemu_sha256", hash(File.read!(config["qemu"])))
    File.write!(path, Jason.encode!(failed))

    assert_raise Mix.Error, ~r/incorrect result/, fn ->
      Mix.Tasks.Koba.Sandbox.Qemu.run([
        "--config",
        path,
        "--trial",
        "test-2",
        "--candidate",
        "candidate",
        "--seed",
        "100"
      ])
    end
  end

  defp stringify(asset), do: %{"path" => asset.path, "sha256" => asset.sha256}

  test "a changed QEMU executable cannot boot", ctx do
    owner = self()

    runner = fn args, options ->
      if ctx.config.qemu_img in args do
        File.write!(Path.join(options[:cd], "overlay.qcow2"), "overlay")
        File.write!(ctx.config.qemu, "changed")
        {"", 0}
      else
        send(owner, :guest_started)
        {"", 1}
      end
    end

    assert {:error, :guest_unconfirmed} = Qemu.run(ctx.config, @trial, runner)
    refute_receive :guest_started, 50
  end

  test "a guest that reports the wrong sum fails without becoming unknown", ctx do
    runner = fn args, options ->
      if ctx.config.qemu_img in args do
        File.write!(Path.join(options[:cd], "overlay.qcow2"), "overlay")
        {"", 0}
      else
        append = Enum.at(args, Enum.find_index(args, &(&1 == "-append")) + 1)
        [_, nonce] = Regex.run(~r/koba.token=([0-9a-f]+)/, append)
        {"KOBA_RESULT #{nonce} 5051\n", 0}
      end
    end

    assert {:ok, %{status: :failed, actual: 5051, expected: 5050, cleanup: :confirmed}} =
             Qemu.run(ctx.config, @trial, runner)
  end

  test "a changed image never starts QEMU", ctx do
    File.write!(ctx.config.assets.disk.path, "modified")

    assert {:error, :image_mismatch} =
             Qemu.run(ctx.config, @trial, fn _, _ -> flunk("started") end)
  end

  test "a failed overlay or a wrong result cannot pass", ctx do
    assert {:error, :overlay_failed} = Qemu.run(ctx.config, @trial, fn _, _ -> {"", 1} end)

    runner = fn args, options ->
      if ctx.config.qemu_img in args do
        File.write!(Path.join(options[:cd], "overlay.qcow2"), "overlay")
        {"", 0}
      else
        {"KOBA_RESULT wrong 5050\n", 0}
      end
    end

    assert {:error, :guest_unconfirmed} = Qemu.run(ctx.config, @trial, runner)
  end
end
