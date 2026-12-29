defmodule Koba.LocalUpdate do
  @moduledoc """
  Updates the Koba of the owner to a release, from a page or from a program. It starts `scripts/local.pl`, the
  program of `mise run local:update`, in a process that goes on when this Koba ends. So the build, the
  backup, the migrations, and the way back are the same. See `docs/specs/k87-pause-and-update.md`.

  The state is the file `update.json` in the folder of the local Koba. `local.pl` writes it, and the new Koba
  reads it.
  """

  alias Koba.{Command, Release, ServerMode}

  @build Application.compile_env!(:koba, :build)
  # The longest build and change, in seconds.
  @longest 3_600
  # The action answers after at most this time, in milliseconds.
  @wait 4_000

  @doc "If this Koba can update itself, or the reason why it cannot."
  def possible do
    cond do
      ServerMode.on?() ->
        {:error, ServerMode.text()}

      @build != :local ->
        {:error,
         "This is a development copy of Koba, and it does not update itself. Use: mise run local:update"}

      not File.regular?(script()) ->
        {:error,
         "Koba does not find its own clone in #{Path.join(folder(), "source")}. Use: mise run local:update"}

      true ->
        :ok
    end
  end

  @doc """
  Starts the update to a release such as `v0.33.0`, or to the newest one. Without `confirm?`, an update that
  would end known work changes nothing. It gives `{:ok, state}` when the update works now, `{:done, state}`
  when this version already works, or `{:error, text}`.
  """
  def start(version, confirm?) do
    with :ok <- possible(),
         {:ok, version} <- release(version) do
      case state() do
        # One update at a time. The second one gets the state of the first one.
        %{"state" => state} = now when state in ~w(building changing) ->
          {:ok, now}

        before ->
          launch(version, confirm?, before)
      end
    end
  end

  defp release(nil), do: {:ok, nil}

  defp release(version) do
    version = String.trim(version)
    version = if version =~ ~r/\A\d/, do: "v" <> version, else: version

    if version =~ ~r/\Av\d+\.\d+\.\d+\z/,
      do: {:ok, version},
      else: {:error, "This is not a release. A release has a name such as v0.33.0."}
  end

  defp launch(version, confirm?, before) do
    process = Path.join([folder(), "updates", to_string(System.os_time(:millisecond))])
    File.mkdir_p!(process)

    words =
      ["update"] ++
        if(version, do: [version], else: []) ++
        ["--release", if(confirm?, do: "--yes", else: "--safe")]

    command =
      [
        "perl",
        Application.app_dir(:koba, "priv/work/detach.pl"),
        "run",
        process,
        Application.app_dir(:koba, "priv/run.pl"),
        to_string(@longest),
        "perl",
        script()
      ] ++ words

    # detach.pl keeps the program in its own session, so the end of this Koba does not end it.
    Task.start(fn ->
      Command.run(command, timeout: @longest + 60, env: environment(), cd: Path.dirname(script()))
    end)

    answer(process, before, @wait)
  end

  # The first state of the new update, or the reason why it ended at once.
  defp answer(process, before, left) do
    now = state()
    ended? = File.exists?(Path.join(process, "status"))

    cond do
      now["at"] != before["at"] and now["state"] in ~w(building changing) ->
        {:ok, now}

      now["at"] != before["at"] and now["state"] == "done" ->
        {:done, now}

      now["at"] != before["at"] and now["state"] == "failed" ->
        {:error, now["reason"] || "The update failed."}

      ended? ->
        {:error, last_lines(process)}

      left <= 0 ->
        {:ok, Map.merge(now, %{"state" => "building"})}

      true ->
        Process.sleep(250)
        answer(process, before, left - 250)
    end
  end

  # The check of `--safe` refused the update before it had a state.
  defp last_lines(process) do
    case File.read(Path.join(process, "output")) do
      {:ok, text} when text != "" ->
        text |> String.replace_invalid() |> String.trim() |> String.slice(-600, 600)

      _ ->
        "The update ended without a text. Use: mise run local:update"
    end
  end

  @doc """
  The state of the last update: `building`, `changing`, `done`, `failed`, or `none`, with the version before,
  the wanted version, and the version that works now.
  """
  def state do
    read =
      if File.regular?(script()) do
        case Command.run(["perl", script(), "update-state"], timeout: 10, env: environment()) do
          {text, 0} -> text |> String.trim() |> Jason.decode()
          _ -> :error
        end
      else
        with {:ok, text} <- File.read(Path.join(folder(), "update.json")), do: Jason.decode(text)
      end

    state = with {:ok, %{} = state} <- read, do: state, else: (_ -> %{"state" => "none"})
    Map.put(state, "works_now", Release.name())
  end

  defp folder, do: System.get_env("KOBA_LOCAL") || Path.join(System.user_home!(), ".koba/local")
  defp script, do: Path.join([folder(), "source", "scripts", "local.pl"])

  # The variables of a release would break the build, so the program gets only the short list of `Koba.Command`.
  defp environment do
    for name <- ~w(KOBA_LOCAL KOBA_LOCAL_SOURCE), value = System.get_env(name), do: {name, value}
  end
end
