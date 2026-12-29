defmodule Koba.Demo do
  @moduledoc """
  A short demo video for each release that a user can notice (#41).

  The video has one idea, the benefit. It has 20 to 60 seconds, and one short sentence for each scene in large
  type, over the real pages of the product with example data. It is clear without sound. The order is: the
  problem, the new way, the result, the name of the product.

  How Koba makes it:

  1. `Koba.Demo.Scenes` asks a small session of Claude for the text of the scenes, from the notes of the release.
  2. `Koba.Demo.Maker` takes the pictures of the pages, makes the frames with its template, makes the video with
     `ffmpeg`, and checks the length, the size, the reading time, and that no text is cut.
  3. The page Releases shows the video, with each check. The owner publishes it.

  The repository says in `.koba/demo.json` which pages have example data:

      {"url": "http://127.0.0.1:4199", "pages": {"home": "/", "tickets": "/tickets"}}

  The address is always on this computer, so a video never shows the data of a real installation. A release
  without a visible change has no video, and its line says why. A problem with a video never stops a release:
  each error stays in the line of this video.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Demo.{Maker, Scenes, Video}
  alias Koba.ReleaseHistory.Release
  alias Koba.{Repo, ServerMode, Work, Workspace}

  @topic "demo_videos"
  @working ~w(waits scenes pictures video)
  @config_file ".koba/demo.json"
  # A new release gets its video by itself only in this time after it went out, in hours.
  @fresh 48

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :demo_videos_changed)

  def sizes, do: Maker.sizes()
  def working?(video), do: video.state in @working

  @doc "The newest videos first, for all repositories or for one."
  def list(repository \\ nil, limit \\ 30) do
    query = from(v in Video, order_by: [desc: v.inserted_at, desc: v.id], limit: ^limit)

    query =
      if repository in [nil, ""],
        do: query,
        else:
          from(v in query,
            where: fragment("lower(?)", v.repository) == ^String.downcase(repository)
          )

    Repo.all(query)
  rescue
    # Before its migration ran, the page Releases opens without the videos.
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> []
  end

  def get(id), do: Repo.get(Video, id)

  @doc "The releases that can get a video: the newest ones that have a tag."
  def releases(limit \\ 30) do
    Repo.all(
      from(r in Release,
        where: r.tag != "",
        order_by: [desc: r.published_at],
        limit: ^limit,
        select: %{repository: r.repository, tag: r.tag, published_at: r.published_at}
      )
    )
  end

  @doc "The folder of the files of the videos."
  def folder, do: Path.join([Work.home(), ".koba", "demo"])

  @doc "The full path of the file of a video, or nil when it has none."
  def path(%Video{file: "" <> file}) do
    path = Path.join(folder(), Path.basename(file))
    if File.regular?(path), do: path
  end

  def path(_video), do: nil

  @doc "What `.koba/demo.json` of a repository says, or the reason why Koba cannot use it."
  def config(repository) do
    with "" <> clone <- Workspace.clone(repository),
         {:ok, text} <- File.read(Path.join(clone, @config_file)),
         {:ok, %{"url" => "" <> _, "pages" => %{} = pages} = config} when pages != %{} <-
           Jason.decode(text),
         true <- Enum.all?(Map.keys(pages), &(Maker.address(config, &1) != nil)) do
      {:ok, config}
    else
      nil ->
        {:error, "This computer has no clone of #{repository}."}

      {:error, :enoent} ->
        {:error,
         "The repository has no file #{@config_file}, so Koba does not know which pages have example data."}

      _ ->
        {:error,
         "The file #{@config_file} must have url, an http address of this computer, and pages, the path of each page."}
    end
  end

  @doc """
  Starts the work on the video of one release, in one size. A second call while the first one works changes
  nothing. Gives `{:ok, video}` or `{:error, text}`.
  """
  def make(repository, version, size \\ "1:1") do
    cond do
      ServerMode.on?() ->
        {:error, ServerMode.text()}

      size not in sizes() ->
        {:error, "The size is one of #{Enum.join(sizes(), ", ")}."}

      true ->
        case release(repository, version) do
          nil -> {:error, "Koba knows no release #{version} of #{repository}."}
          release -> start(release, size)
        end
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] ->
      {:error,
       "The database gave no answer for the videos. Run the migrations of Koba, and try again."}
  end

  defp release(repository, version) do
    Repo.one(
      from(r in Release,
        where: fragment("lower(?)", r.repository) == ^String.downcase(repository),
        where: r.tag == ^version and r.tag != "",
        limit: 1
      )
    )
  end

  defp start(release, size) do
    old = Repo.get_by(Video, repository: release.repository, version: release.tag, size: size)

    if old && working?(old) && fresh?(old) do
      {:ok, old}
    else
      if old, do: remove_file(old)

      video =
        (old || %Video{repository: release.repository, version: release.tag, size: size})
        |> Ecto.Changeset.change(
          state: "waits",
          reason: nil,
          scenes: [],
          checks: [],
          file: nil,
          seconds: nil,
          width: nil,
          height: nil,
          cost: 0.0,
          made_at: nil,
          inserted_at: DateTime.utc_now(:second)
        )
        |> Repo.insert_or_update!()

      broadcast()
      Task.Supervisor.start_child(Koba.Work.Programs, fn -> work(video, release) end)
      {:ok, video}
    end
  end

  # A line that works for more than 30 minutes has no process any more, for example after a new start of Koba.
  defp fresh?(video), do: DateTime.diff(DateTime.utc_now(), video.inserted_at, :minute) < 30

  defp work(video, release) do
    product = product(release.repository)

    result =
      with {:ok, config} <- config(release.repository),
           video = save(video, state: "scenes"),
           {:ok, scenes, cost} <- Scenes.write(product, release, Map.keys(config["pages"])) do
        video = save(video, scenes: scenes, cost: cost)
        file = "#{video.id}-#{System.unique_integer([:positive])}.mp4"
        target = Path.join(folder(), file)
        progress = fn state -> save(video, state: state) end

        case Maker.make(scenes, config, product, video.size, target, progress) do
          {:ok, made} -> {:ok, file, made}
          {:error, text} -> {:error, text}
        end
      end

    case result do
      {:ok, file, made} ->
        bad = Enum.reject(made.checks, & &1["ok"])

        save(video,
          state: if(bad == [], do: "ready", else: "failed"),
          reason: if(bad != [], do: Enum.map_join(bad, " ", & &1["text"])),
          file: file,
          seconds: made.seconds,
          width: made.width,
          height: made.height,
          checks: made.checks,
          made_at: DateTime.utc_now(:second)
        )

      {:none, why, cost} ->
        save(video, state: "none", reason: why, cost: cost)

      {:error, text} ->
        save(video, state: "failed", reason: String.slice(to_string(text), 0, 1_000))
    end
  rescue
    error ->
      save(video, state: "failed", reason: "Koba had an error: #{Exception.message(error)}")
  end

  # The newest values of the line stay, so a later save does not put an old state back.
  defp save(video, changes) do
    video = Repo.get(Video, video.id) || video
    video = video |> Ecto.Changeset.change(changes) |> Repo.update!()
    broadcast()
    video
  end

  defp remove_file(video), do: if(path = path(video), do: File.rm(path))

  @doc "The name of the product in a video: the name of the repository, with a large first letter."
  def product(repository),
    do: repository |> String.split("/") |> List.last() |> String.capitalize()

  @doc "Removes a video and its file."
  def remove(id) do
    case get(id) do
      nil ->
        {:error, "Koba does not have this video any more"}

      video ->
        remove_file(video)
        Repo.delete!(video)
        broadcast()
        :ok
    end
  end

  @doc """
  The step after a release: each repository with `.koba/demo.json` gets the video of its newest release, when
  the release went out in the last #{@fresh} hours and has no line yet. An error here never stops a release.
  """
  def after_releases do
    since = DateTime.add(DateTime.utc_now(), -@fresh * 3600)

    newest =
      Repo.all(
        from(r in Release,
          where: r.tag != "" and r.published_at > ^since,
          distinct: r.repository,
          order_by: [asc: r.repository, desc: r.published_at]
        )
      )

    for release <- newest,
        Repo.get_by(Video, repository: release.repository, version: release.tag, size: "1:1") ==
          nil,
        match?({:ok, _}, config(release.repository)) do
      start(release, "1:1")
    end

    :ok
  rescue
    error ->
      require Logger
      Logger.warning("Koba could not start a demo video: #{Exception.message(error)}")
      :ok
  end

  @doc "The fields of a video for the API."
  def view(video) do
    video
    |> Map.take(
      ~w(id repository version size state reason scenes checks seconds width height cost made_at inserted_at)a
    )
    |> Map.put(:address, if(path(video), do: "/releases/demo/#{video.id}"))
  end
end
