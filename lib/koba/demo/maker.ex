defmodule Koba.Demo.Maker do
  @moduledoc """
  Makes the file of a demo video on this computer, without a paid service (#41).

  1. Chrome without a window takes a picture of each page of the scenes, from an address of this computer that
     has example data.
  2. A template with the look of the product makes one frame for each scene: the page close up, and one
     sentence in large type. Chrome draws the frame, and says if a text is cut.
  3. `ffmpeg` makes the video from the frames. It has no sound, so it is clear without sound.
  4. `check/3` controls the length, the size, the reading time, and that no text is cut.

  The programs are Chrome or Chromium, `ffmpeg`, and `ffprobe`. When one is missing, the result says which one.
  """

  alias Koba.{Command, Work}
  alias Koba.Demo.Scenes

  @sizes %{"1:1" => {1080, 1080}, "16:9" => {1920, 1080}, "9:16" => {1080, 1920}}
  @shortest 20
  @longest 60
  @browsers [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "chromium",
    "chromium-browser",
    "google-chrome"
  ]

  def sizes, do: Map.keys(@sizes) |> Enum.sort()
  def size(name), do: @sizes[name]

  @doc """
  Makes the video `target` from the scenes. `config` has `url` and `pages` of `.koba/demo.json`. Gives
  `{:ok, result}` with `seconds`, `width`, `height`, and `checks`, or `{:error, text}`. A check that fails is
  in `checks`, and the file is there, so the owner can see the fault.
  """
  def make(scenes, config, product, size, target, progress \\ fn _state -> :ok end) do
    {width, height} = @sizes[size]
    folder = Path.join(System.tmp_dir!(), "koba-demo-#{System.unique_integer([:positive])}")
    File.mkdir_p!(folder)
    File.chmod!(folder, 0o700)

    try do
      with {:ok, browser} <- browser(),
           :ok <- program("ffmpeg"),
           :ok <- program("ffprobe"),
           _ = progress.("pictures"),
           {:ok, pictures} <- pictures(browser, scenes, config, folder),
           {:ok, frames, cut} <-
             frames(browser, scenes, pictures, product, {width, height}, folder),
           _ = progress.("video"),
           :ok <- encode(frames, scenes, {width, height}, target),
           {:ok, seen} <- probe(target) do
        {:ok, Map.put(seen, :checks, check(scenes, seen, {width, height}, cut))}
      end
    after
      File.rm_rf(folder)
    end
  end

  ## The programs

  defp browser do
    wanted = Application.get_env(:koba, :demo_browser) || System.get_env("KOBA_CHROME")

    found =
      Enum.find_value(List.wrap(wanted) ++ @browsers, fn name ->
        if String.contains?(name, "/"),
          do: File.regular?(name) && name,
          else: System.find_executable(name)
      end)

    if found,
      do: {:ok, found},
      else:
        {:error,
         "Koba finds no Chrome and no Chromium on this computer, so it can take no picture."}
  end

  defp program(name) do
    if System.find_executable(name),
      do: :ok,
      else: {:error, "The program #{name} is not installed, so Koba can make no video."}
  end

  defp chrome(browser, folder, arguments, timeout \\ 60) do
    # Each start has its own profile. A second start with the profile of the first one waits for a lock.
    profile = Path.join(folder, "profile-#{System.unique_integer([:positive])}")

    Command.run(
      [
        browser,
        "--headless=new",
        "--disable-gpu",
        "--hide-scrollbars",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-extensions",
        "--user-data-dir=#{profile}"
      ] ++ arguments,
      timeout: timeout,
      env: Work.environment()
    )
  end

  ## The pictures of the pages

  # One picture for each page that a scene names. Only an address of this computer, so the data is example data.
  defp pictures(browser, scenes, config, folder) do
    names = scenes |> Enum.map(& &1["page"]) |> Enum.filter(& &1) |> Enum.uniq()

    Enum.reduce_while(names, {:ok, %{}}, fn name, {:ok, done} ->
      file = Path.join(folder, "page-#{map_size(done)}.png")
      address = address(config, name)

      result =
        address &&
          chrome(browser, folder, [
            "--window-size=1040,720",
            "--force-device-scale-factor=2",
            "--virtual-time-budget=5000",
            "--screenshot=#{file}",
            address
          ])

      cond do
        address == nil ->
          {:halt, {:error, "The page #{name} has no safe address in .koba/demo.json."}}

        File.regular?(file) ->
          {:cont, {:ok, Map.put(done, name, file)}}

        true ->
          {_, status} = result

          {:halt,
           {:error, "Chrome took no picture of the page #{name}. Its status was #{status}."}}
      end
    end)
  end

  @doc "The address of a page of the configuration, or nil. Only `http` on this computer, and a path."
  def address(%{"url" => url, "pages" => pages}, name) when is_binary(url) and is_map(pages) do
    uri = URI.parse(url)
    path = pages[name]

    if uri.scheme == "http" and uri.host in ["127.0.0.1", "localhost"] and is_binary(path) and
         String.starts_with?(path, "/") and not String.starts_with?(path, "//") do
      "http://#{uri.host}:#{uri.port || 80}#{path}"
    end
  end

  def address(_config, _name), do: nil

  ## The frames

  defp frames(browser, scenes, pictures, product, {width, height}, folder) do
    scenes
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], []}, fn {scene, index}, {:ok, frames, cut} ->
      page = Path.join(folder, "frame-#{index}.html")
      file = Path.join(folder, "frame-#{index}.png")
      File.write!(page, template(scene, pictures[scene["page"]], product, {width, height}))
      address = "file://" <> page
      window = "--window-size=#{width},#{height}"

      {dom, _} =
        chrome(browser, folder, [window, "--virtual-time-budget=2000", "--dump-dom", address])

      chrome(browser, folder, [
        window,
        "--force-device-scale-factor=1",
        "--virtual-time-budget=2000",
        "--screenshot=#{file}",
        address
      ])

      if File.regular?(file) do
        cut = if dom =~ ~s(data-cut="true"), do: [index + 1 | cut], else: cut
        {:cont, {:ok, [file | frames], cut}}
      else
        {:halt, {:error, "Chrome did not draw scene #{index + 1}."}}
      end
    end)
    |> case do
      {:ok, frames, cut} -> {:ok, Enum.reverse(frames), Enum.reverse(cut)}
      error -> error
    end
  end

  @doc """
  The page of one frame: the look of the product, the picture of the page close up, and the sentence in large
  type. Its small script marks the page when the text does not fit, and Koba reads the mark.
  """
  def template(scene, picture, product, {width, height}) do
    text = scene["text"] || ""
    unit = min(width, height) / 1080
    letters = String.length(text)

    type =
      cond do
        scene["kind"] == "name" -> 150
        picture == nil and letters <= 40 -> 92
        picture == nil -> 76
        letters <= 34 -> 70
        letters <= 60 -> 58
        true -> 50
      end

    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <style>
      * { box-sizing: border-box; margin: 0; }
      html, body { width: #{width}px; height: #{height}px; overflow: hidden; }
      body {
        background: #0a0a0a; color: #fafafa; display: flex; flex-direction: column;
        font-family: -apple-system, BlinkMacSystemFont, "Inter", "Segoe UI", Helvetica, Arial, sans-serif;
        padding: #{round(56 * unit)}px; gap: #{round(40 * unit)}px;
      }
      .mark { display: flex; align-items: center; gap: #{round(14 * unit)}px; font-size: #{round(30 * unit)}px;
        font-weight: 600; color: #a3a3a3; letter-spacing: 0.01em; }
      .dot { width: #{round(22 * unit)}px; height: #{round(22 * unit)}px; border-radius: 6px; background: #fafafa; }
      .page { flex: 1 1 0; min-height: 0; border: 1px solid #262626; border-radius: #{round(24 * unit)}px;
        overflow: hidden; background: #171717; box-shadow: 0 30px 80px rgba(0, 0, 0, 0.6); }
      .page img { width: 100%; height: 100%; object-fit: cover; object-position: left top; display: block; }
      .words { flex: #{if picture, do: "0 0 auto", else: "1 1 0"}; display: flex; align-items: center;
        #{if picture, do: "", else: "justify-content: center; text-align: center;"} overflow: hidden;
        max-height: #{if picture, do: "34%", else: "100%"}; }
      .words p { font-size: #{round(type * unit)}px; line-height: 1.12; font-weight: 700; letter-spacing: -0.02em;
        text-wrap: balance; }
      .name p { letter-spacing: -0.04em; }
    </style>
    </head>
    <body>
      <div class="mark"><span class="dot"></span><span>#{escape(product)}</span></div>
      #{if picture, do: ~s(<div class="page"><img src="file://#{escape(picture)}" alt=""></div>), else: ""}
      <div class="words #{if scene["kind"] == "name", do: "name", else: ""}" id="words"><p id="text">#{escape(text)}</p></div>
      <script>
        var box = document.getElementById("words"), text = document.getElementById("text");
        var why = [];
        if (text.scrollWidth > box.clientWidth + 1 || box.scrollWidth > box.clientWidth + 1) why.push("wide");
        if (text.offsetHeight > box.clientHeight + 1) why.push("high");
        if (document.body.scrollHeight > #{height} + 1 || document.body.scrollWidth > #{width} + 1) why.push("page");
        document.documentElement.setAttribute("data-cut", why.length ? "true" : "false");
        document.documentElement.setAttribute("data-cut-why", why.join(" "));
      </script>
    </body>
    </html>
    """
  end

  defp escape(text), do: text |> to_string() |> Plug.HTML.html_escape()

  ## The video

  defp encode(frames, scenes, {width, height}, target) do
    File.mkdir_p!(Path.dirname(target))
    File.rm(target)

    inputs =
      frames
      |> Enum.zip(scenes)
      |> Enum.flat_map(fn {frame, scene} ->
        ["-loop", "1", "-framerate", "30", "-t", to_string(scene["seconds"]), "-i", frame]
      end)

    count = length(frames)
    streams = Enum.map_join(0..(count - 1), "", &"[#{&1}:v]")

    filter =
      "#{streams}concat=n=#{count}:v=1:a=0,scale=#{width}:#{height}:flags=lanczos,format=yuv420p[v]"

    arguments =
      ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y"] ++
        inputs ++
        ["-filter_complex", filter, "-map", "[v]", "-r", "30", "-an"] ++
        ["-c:v", "libx264", "-preset", "medium", "-crf", "20", "-movflags", "+faststart", target]

    case Command.run(arguments, timeout: 600, env: Work.environment()) do
      {_, 0} -> :ok
      {text, _} -> {:error, "ffmpeg made no video. " <> String.slice(text, -300, 300)}
    end
  end

  defp probe(file) do
    arguments =
      ~w(ffprobe -v error -select_streams v:0 -show_entries stream=width,height:format=duration -of json) ++
        [file]

    with {text, 0} <- Command.run(arguments, timeout: 60, env: Work.environment()),
         {:ok, %{"streams" => [stream | _], "format" => %{"duration" => duration}}} <-
           Jason.decode(text),
         {seconds, _} <- Float.parse(duration) do
      {:ok, %{seconds: Float.round(seconds, 1), width: stream["width"], height: stream["height"]}}
    else
      _ -> {:error, "ffprobe could not read the video."}
    end
  end

  ## The check

  @doc "The checks of a finished video. `cut` has the numbers of the scenes whose text does not fit."
  def check(scenes, seen, {width, height}, cut) do
    short = for {scene, i} <- Enum.with_index(scenes, 1), too_short?(scene), do: i
    faults = Scenes.check(scenes)

    [
      line(
        "length",
        seen.seconds >= @shortest - 0.5 and seen.seconds <= @longest + 0.5,
        "The video has #{seen.seconds} seconds. It must have #{@shortest} to #{@longest} seconds."
      ),
      line(
        "size",
        seen.width == width and seen.height == height,
        "The video has #{seen.width} x #{seen.height} points. It must have #{width} x #{height}."
      ),
      line(
        "reading time",
        short == [],
        if(short == [],
          do: "Each text stays long enough to read.",
          else: "The text of scene #{Enum.join(short, ", ")} does not stay long enough to read."
        )
      ),
      line(
        "text",
        cut == [],
        if(cut == [],
          do: "No text is cut.",
          else: "The text of scene #{Enum.join(cut, ", ")} is cut."
        )
      ),
      line(
        "scenes",
        faults == [],
        if(faults == [], do: "The scenes have the correct order.", else: Enum.join(faults, " "))
      )
    ]
  end

  defp too_short?(scene),
    do: (scene["seconds"] || 0) + 0.05 < Scenes.reading_time(scene["text"] || "")

  defp line(name, ok?, text), do: %{"name" => name, "ok" => ok?, "text" => text}
end
