defmodule Koba.Api.Actions.Settings do
  @moduledoc "The actions of the pages Agents, Models, and Steps. See `docs/specs/k84-act-through-mcp.md`."

  alias Koba.Api.Answer
  alias Koba.{Observer, Work}
  alias Koba.Work.{Models, Steps}

  def place(%{"place" => place} = fields) do
    :ok = Work.save_setting(place: place, server: if(place == "rex", do: fields["server"]))
    {:ok, places()}
  end

  def folder(%{"server" => server} = fields) do
    folders = Work.setting().folders

    folders =
      if folder = fields["folder"],
        do: Map.put(folders, server, String.trim(folder)),
        else: Map.delete(folders, server)

    :ok = Work.save_setting(folders: folders)
    {:ok, places()}
  end

  # 0 gives the limit back to Koba, and a field that is not there stays.
  def limits(fields) do
    names = %{"heavy_steps" => :heavy_steps, "load" => :load_limit}
    :ok = Work.save_setting(for {name, value} <- fields, do: {names[name], positive(value)})
    {:ok, places()}
  end

  defp positive(0), do: nil
  defp positive(value), do: value

  defp places do
    setting = Work.setting()

    %{
      place: setting.place,
      server: setting.server,
      servers_with_a_folder: setting.folders |> Map.keys() |> Enum.sort(),
      heavy_steps: setting.heavy_steps,
      load_limit: setting.load_limit
    }
  end

  def rex(_fields) do
    case Work.Rex.start_server() do
      {:ok, text} -> {:ok, %{text: text |> Answer.clean() |> String.slice(0, 300)}}
      {:error, text} -> {:error, "not_done", Answer.clean(text)}
    end
  end

  def model(%{"for" => key, "model" => name}) do
    setting = Work.setting()
    models = Map.put(setting.models, key, if(name == "default", do: "", else: name))
    save_models(models, setting.short_reviews)
  end

  def short_reviews(%{"on" => on?}), do: save_models(Work.setting().models, on?)

  defp save_models(models, short_reviews?) do
    case Models.save(models, short_reviews?) do
      :ok ->
        setting = Work.setting()
        {:ok, %{models: setting.models, short_reviews: setting.short_reviews}}

      {:error, text} ->
        {:error, "not_done", text}
    end
  end

  def step_save(fields) when not is_map_key(fields, "text") and not is_map_key(fields, "skipped"),
    do: {:error, "wrong_arguments", "The action step_save needs text or skipped."}

  def step_save(%{"step" => number} = fields) do
    with {:ok, repository} <- repository(fields) do
      now = Steps.get(repository, number)
      text = fields["text"] || now.instructions

      case Steps.save(repository, number, text, Map.get(fields, "skipped", now.skipped)) do
        :ok -> {:ok, step(repository, number)}
        {:error, text} -> {:error, "not_done", text}
      end
    end
  end

  def step_reset(%{"step" => number} = fields) do
    with {:ok, repository} <- repository(fields) do
      :ok = Steps.reset(repository, number)
      {:ok, step(repository, number)}
    end
  end

  defp repository(%{"repository" => name}) do
    case Observer.known(name) do
      nil -> {:error, "not_found", "Koba does not know this repository."}
      name -> {:ok, name}
    end
  end

  defp repository(_fields), do: {:ok, ""}

  defp step(repository, number) do
    step = Steps.get(repository, number)

    %{
      step: number,
      name: step.name,
      repository: if(repository != "", do: repository),
      instructions: step.instructions,
      skipped: step.skipped,
      from: Steps.source(step.from)
    }
  end
end
