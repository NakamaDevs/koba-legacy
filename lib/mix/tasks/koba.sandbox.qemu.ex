defmodule Mix.Tasks.Koba.Sandbox.Qemu do
  @shortdoc "Runs one approved synthetic QEMU trial"
  use Mix.Task

  @impl true
  def run(args) do
    Mix.Task.run("compile")

    {options, rest, errors} =
      OptionParser.parse(args,
        strict: [config: :string, trial: :string, candidate: :string, seed: :integer]
      )

    with [] <- rest,
         [] <- errors,
         true <- Enum.uniq(Keyword.keys(options)) == Keyword.keys(options),
         path when is_binary(path) <- options[:config],
         {:ok, text} <- read_config(path),
         {:ok, data} <- Jason.decode(text),
         {:ok, config} <- config(data),
         trial = %{id: options[:trial], candidate: options[:candidate], seed: options[:seed]},
         {:ok, result} <- Koba.Sandbox.Qemu.run(config, trial) do
      Mix.shell().info(
        "Guest reported fixture result: #{result.status}. Temporary disk: #{result.cleanup}."
      )

      Mix.shell().info(
        "Trial #{result.trial}. Temporary resource #{result.scratch_id} was removed."
      )

      Mix.shell().info("Configured no NIC. Host memory and overlay storage are not limited.")
      if result.status != :passed, do: Mix.raise("The guest reported an incorrect result.")
      :ok
    else
      {:error, reason} -> Mix.raise("The QEMU trial did not complete: #{inspect(reason)}.")
      _ -> Mix.raise("Use --config FILE --trial ID --candidate original|candidate --seed NUMBER.")
    end
  end

  defp read_config(path) do
    with {:ok, %{type: :regular, size: size}} when size <= 16_384 <- File.lstat(path),
         {:ok, text} when is_binary(text) and byte_size(text) <= 16_384 <-
           File.open(path, [:read, :binary], &IO.binread(&1, 16_385)) do
      {:ok, text}
    else
      _ -> {:error, :invalid_config}
    end
  end

  defp config(
         %{
           "qemu" => qemu,
           "qemu_img" => img,
           "qemu_sha256" => qemu_hash,
           "qemu_img_sha256" => img_hash,
           "kernel" => kernel,
           "initrd" => initrd,
           "disk" => disk,
           "memory_mib" => memory,
           "timeout_ms" => timeout
         } = data
       )
       when map_size(data) == 9 do
    with {:ok, k} <- asset(kernel), {:ok, i} <- asset(initrd), {:ok, d} <- asset(disk) do
      {:ok,
       %{
         qemu: qemu,
         qemu_img: img,
         qemu_sha256: qemu_hash,
         qemu_img_sha256: img_hash,
         assets: %{kernel: k, initrd: i, disk: d},
         memory_mib: memory,
         timeout_ms: timeout
       }}
    end
  end

  defp config(_), do: {:error, :invalid_config}

  defp asset(%{"path" => path, "sha256" => hash} = data) when map_size(data) == 2,
    do: {:ok, %{path: path, sha256: hash}}

  defp asset(_), do: {:error, :invalid_asset}
end
