defmodule Koba.Sandbox.Qemu do
  @moduledoc """
  Run one preapproved synthetic Linux guest with no NIC and a disposable disk.

  The caller supplies SHA-256-pinned local executables and raw assets.
  The initrd must read `koba.seed`, `koba.candidate` and `koba.token` from the
  kernel command line. It must print `KOBA_RESULT TOKEN SUM` and power off.
  An automatic caller must reserve the trial durably before this call. This
  module does not deduplicate starts or verify the guest image's provenance.

  QEMU and the guest have not been tested here. The macOS host sandbox denies
  network and host writes. CPU is one virtual CPU. Guest memory is bounded by
  QEMU. The host process memory and overlay storage have no enforced limits.
  """

  alias Koba.Command
  alias Koba.Sandbox.Isolation

  @max_asset 134_217_728
  @max_wait 180_000

  @doc "Run one trial. Never retry an unknown result automatically."
  def run(config, trial), do: run_with(config, trial, &Command.run/2, fn _ -> :ok end, :process)

  @doc false
  def run(config, trial, runner, notify \\ fn _ -> :ok end),
    do: run_with(config, trial, runner, notify, :synthetic_fixture)

  defp run_with(config, trial, runner, notify, source) do
    if valid?(config, trial) and is_function(runner, 2) and is_function(notify, 1) do
      parent = self()
      ref = make_ref()
      spawn(fn -> guard(parent, ref, config, trial, runner, notify, source) end)

      receive do
        {:qemu_result, ^ref, result} -> result
      after
        @max_wait -> {:error, :unknown}
      end
    else
      {:error, :invalid_request}
    end
  end

  # The guard waits for the worker even after its caller ends. It does not
  # remove an overlay while QEMU may still use it.
  defp guard(parent, ref, config, trial, runner, notify, source) do
    owner = Process.monitor(parent)

    case scratch() do
      {:ok, dir} ->
        guard = self()

        {worker, monitor} =
          spawn_monitor(fn ->
            send(guard, {:result, self(), execute(config, trial, runner, dir)})
          end)

        result = await(worker, monitor, owner, parent)

        final =
          if result in [{:error, :guest_timeout}, {:error, :worker_failed}] do
            # A timed-out or crashed worker does not prove that QEMU exited.
            {:error, {:retained, Path.basename(dir)}}
          else
            cleanup = File.rm_rf(dir)
            clean = match?({:ok, _}, cleanup) and not File.exists?(dir)

            if clean do
              try do
                notify.(dir)
              rescue
                _ -> :ok
              catch
                _, _ -> :ok
              end

              attach_cleanup(result, source, dir)
            else
              {:error, {:retained, Path.basename(dir)}}
            end
          end

        send(parent, {:qemu_result, ref, final})

      _ ->
        send(parent, {:qemu_result, ref, {:error, :scratch_unavailable}})
    end
  end

  defp await(worker, monitor, owner, parent) do
    receive do
      {:result, ^worker, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, :process, ^worker, _} ->
        {:error, :worker_failed}

      {:DOWN, ^owner, :process, ^parent, _} ->
        send(worker, :koba_cancel)
        await_worker(worker, monitor)
    end
  end

  defp await_worker(worker, monitor) do
    receive do
      {:result, ^worker, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, :process, ^worker, _} ->
        {:error, :worker_failed}
    end
  end

  defp attach_cleanup({:ok, result}, source, dir),
    do:
      {:ok,
       result
       |> Map.put(:cleanup, :confirmed)
       |> Map.put(:source, source)
       |> Map.put(:scratch_id, Path.basename(dir))}

  defp attach_cleanup(error, _source, _dir), do: error

  defp valid?(
         %{
           qemu: qemu,
           qemu_img: img,
           qemu_sha256: qemu_hash,
           qemu_img_sha256: img_hash,
           assets: assets,
           memory_mib: memory,
           timeout_ms: timeout
         },
         %{id: id, candidate: candidate, seed: seed}
       ) do
    executable?(qemu) and executable?(img) and digest?(qemu_hash) and digest?(img_hash) and
      is_map(assets) and
      Enum.sort(Map.keys(assets)) == [:disk, :initrd, :kernel] and
      Enum.all?(assets, fn {_key, value} -> asset?(value) end) and
      is_integer(memory) and memory in 128..1_024 and is_integer(timeout) and
      timeout in 1_000..60_000 and
      is_binary(id) and id =~ ~r/\A[a-zA-Z0-9-]{1,80}\z/ and
      candidate in ~w(original candidate) and is_integer(seed) and seed in 1..100_000
  end

  defp valid?(_, _), do: false

  defp digest?(hash), do: is_binary(hash) and hash =~ ~r/\A[0-9a-f]{64}\z/

  defp executable_matches?(path, expected) do
    executable?(path) and
      case File.lstat(path) do
        {:ok, %{size: size}} when size > 0 and size <= @max_asset ->
          result =
            Enum.reduce_while(
              File.stream!(path, [], 65_536),
              {:crypto.hash_init(:sha256), 0},
              fn bytes, {digest, count} ->
                count = count + byte_size(bytes)

                if count > @max_asset,
                  do: {:halt, :invalid},
                  else: {:cont, {:crypto.hash_update(digest, bytes), count}}
              end
            )

          case result do
            {digest, count} when count > 0 ->
              Base.encode16(:crypto.hash_final(digest), case: :lower) == expected

            _ ->
              false
          end

        _ ->
          false
      end
  rescue
    _ -> false
  end

  defp executable?(path) when is_binary(path) do
    Path.type(path) == :absolute and
      case File.lstat(path) do
        {:ok, %{type: :regular, mode: mode}} -> Bitwise.band(mode, 0o111) != 0
        _ -> false
      end
  end

  defp executable?(_), do: false

  defp asset?(%{path: path, sha256: hash}) when is_binary(path) and is_binary(hash) do
    Path.type(path) == :absolute and hash =~ ~r/\A[0-9a-f]{64}\z/ and
      case File.lstat(path) do
        {:ok, %{type: :regular, size: size}} -> size > 0 and size <= @max_asset
        _ -> false
      end
  end

  defp asset?(_), do: false

  defp scratch do
    suffix = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    # On macOS, /var and /tmp can be symlinks. sandbox-exec checks canonical paths.
    root = if :os.type() == {:unix, :darwin}, do: "/private/tmp", else: System.tmp_dir!()
    dir = Path.join(root, "koba-vm-#{suffix}")

    if String.contains?(dir, [",", "\n", "\0"]) do
      {:error, :invalid_path}
    else
      case File.mkdir(dir) do
        :ok ->
          case File.chmod(dir, 0o700) do
            :ok ->
              {:ok, dir}

            error ->
              File.rmdir(dir)
              error
          end

        error ->
          error
      end
    end
  end

  defp execute(config, trial, runner, dir) do
    with :ok <- not_cancelled(),
         :ok <- copy_assets(config.assets, dir),
         :ok <- not_cancelled(),
         :ok <- create_overlay(config, runner, dir),
         :ok <- not_cancelled(),
         {:ok, result} <- boot(config, trial, runner, dir) do
      {:ok, result}
    end
  rescue
    _ -> {:error, :worker_failed}
  catch
    _, _ -> {:error, :worker_failed}
  end

  defp not_cancelled do
    receive do
      :koba_cancel -> {:error, :cancelled}
    after
      0 -> :ok
    end
  end

  defp copy_assets(assets, dir) do
    Enum.reduce_while([kernel: "kernel", initrd: "initrd", disk: "base.raw"], :ok, fn {key, name},
                                                                                      _ ->
      %{path: source, sha256: expected} = assets[key]
      target = Path.join(dir, name)

      if copy_asset(source, target, expected) == :ok,
        do: {:cont, :ok},
        else: {:halt, {:error, :image_mismatch}}
    end)
  end

  # Do not let a growing source fill the host before the digest is checked.
  defp copy_asset(source, target, expected) do
    result =
      File.open(target, [:write, :binary, :exclusive], fn out ->
        initial = {:crypto.hash_init(:sha256), 0}

        Enum.reduce_while(File.stream!(source, [], 65_536), initial, fn data, {digest, count} ->
          count = count + byte_size(data)

          if count > @max_asset or IO.binwrite(out, data) != :ok,
            do: {:halt, :invalid},
            else: {:cont, {:crypto.hash_update(digest, data), count}}
        end)
      end)

    case result do
      {:ok, {digest, count}} when count > 0 ->
        found = digest |> :crypto.hash_final() |> Base.encode16(case: :lower)
        if found == expected, do: File.chmod(target, 0o400), else: :error

      _ ->
        :error
    end
  end

  defp create_overlay(config, runner, dir) do
    args = [
      config.qemu_img,
      "create",
      "-f",
      "qcow2",
      "-b",
      Path.join(dir, "base.raw"),
      "-F",
      "raw",
      Path.join(dir, "overlay.qcow2")
    ]

    case if(executable_matches?(config.qemu_img, config.qemu_img_sha256),
           do: restricted(args, runner, dir, config.timeout_ms),
           else: :invalid_executable
         ) do
      {_, 0} ->
        case File.lstat(Path.join(dir, "overlay.qcow2")) do
          {:ok, %{type: :regular}} -> :ok
          _ -> {:error, :overlay_failed}
        end

      {_, 124} ->
        {:error, :worker_failed}

      _ ->
        {:error, :overlay_failed}
    end
  end

  defp boot(config, trial, runner, dir) do
    token = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

    append =
      "console=ttyAMA0 panic=-1 koba.seed=#{trial.seed} koba.candidate=#{trial.candidate} koba.token=#{token}"

    args = [
      config.qemu,
      "-machine",
      "virt,accel=tcg",
      "-cpu",
      "cortex-a72",
      "-smp",
      "1",
      "-m",
      Integer.to_string(config.memory_mib),
      "-nodefaults",
      "-no-user-config",
      "-nic",
      "none",
      "-display",
      "none",
      "-monitor",
      "none",
      "-serial",
      "stdio",
      "-no-reboot",
      "-kernel",
      Path.join(dir, "kernel"),
      "-initrd",
      Path.join(dir, "initrd"),
      "-append",
      append,
      "-drive",
      "file=#{Path.join(dir, "overlay.qcow2")},format=qcow2,if=virtio"
    ]

    expected = div(trial.seed * (trial.seed + 1), 2)

    {elapsed, result} =
      :timer.tc(fn ->
        if executable_matches?(config.qemu, config.qemu_sha256),
          do: restricted(args, runner, dir, config.timeout_ms),
          else: :invalid_executable
      end)

    case result do
      {output, 0} when is_binary(output) ->
        case guest_result(output, token) do
          {:ok, actual} ->
            {:ok,
             %{
               status: if(actual == expected, do: :passed, else: :failed),
               actual: actual,
               expected: expected,
               evidence: :guest_report,
               trial: trial.id,
               candidate: trial.candidate,
               seed: trial.seed,
               asset_digests: Map.new(config.assets, fn {key, asset} -> {key, asset.sha256} end),
               executable_digests: %{qemu: config.qemu_sha256, qemu_img: config.qemu_img_sha256},
               boot_us: elapsed,
               isolation: :configured_no_nic,
               guest_memory_mib: config.memory_mib,
               limits: "Host memory and overlay storage are not limited."
             }}

          _ ->
            {:error, :guest_unconfirmed}
        end

      {_, 124} ->
        {:error, :guest_timeout}

      _ ->
        {:error, :guest_unconfirmed}
    end
  end

  defp guest_result(output, token) do
    prefix = "KOBA_RESULT #{token} "

    found =
      output
      |> String.split("\n")
      |> Enum.map(&String.trim_trailing(&1, "\r"))
      |> Enum.filter(&String.starts_with?(&1, prefix))

    case found do
      [line] ->
        number = String.replace_prefix(line, prefix, "")
        if number =~ ~r/\A[0-9]{1,18}\z/, do: {:ok, String.to_integer(number)}, else: :error

      _ ->
        :error
    end
  end

  defp restricted(args, runner, dir, timeout) do
    runner.(
      ["/usr/bin/sandbox-exec", "-D", "SCRATCH=#{dir}", "-p", Isolation.profile()] ++ args,
      cd: dir,
      timeout: div(timeout + 999, 1_000),
      env: [{"HOME", dir}, {"TMPDIR", dir}, {"PATH", "/usr/bin:/bin"}]
    )
  end
end
