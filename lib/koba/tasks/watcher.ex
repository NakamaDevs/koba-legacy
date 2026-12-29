defmodule Koba.Tasks.Watcher do
  @moduledoc "Looks at the runs each minute, and shows a notification for new warnings."
  use GenServer

  alias Koba.{Command, Tasks}
  alias Koba.Tasks.Watch

  @interval :timer.minutes(1)

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    now = DateTime.utc_now()
    Process.send_after(self(), :look, @interval)
    {:ok, %{awake: now, last: now}}
  end

  @impl true
  def handle_info(:look, state) do
    Process.send_after(self(), :look, @interval)
    now = DateTime.utc_now()
    # A long time between two looks means that the computer was asleep.
    awake = if DateTime.diff(now, state.last) > 180, do: now, else: state.awake
    alerts = Watch.look(awake, now)
    Koba.Notices.warnings(alerts)
    notify(alerts)
    {:noreply, %{awake: awake, last: now}}
  end

  @doc "One notification for all new warnings. `show` gets the title and the text."
  def notify(alerts, show \\ &tell/2)
  def notify([], _show), do: :ok

  def notify([first | others], show) do
    name = (Tasks.find(first.task_id) || %{"name" => first.task_id})["name"]
    more = if others == [], do: "", else: ". And #{length(others)} more"
    show.("Koba: #{name}", first.text <> more)
    :ok
  end

  @doc """
  Shows a notification, if the configuration does not turn them off. One setting selects what shows it:
  AppleScript on this computer, or the browsers that the owner allowed (#87). Never both, so that nothing
  comes two times. With `terminal-notifier`, a click opens this path of Koba. A browser does not get the
  title and the text, because they can have private content: `Koba.Notices.Show` makes its text from the path.
  """
  def tell(title, text, path \\ "/notifications") do
    case Application.get_env(:koba, :notify, true) do
      false -> :off
      true -> by(Koba.Notices.Show.by(), title, text, path)
      show when is_function(show, 3) -> show.(title, text, path)
      # A test looks at the text.
      show -> show.(title, text)
    end
  end

  # The text goes in as arguments, so it is never a part of the script.
  @script ~s|on run a\ndisplay notification (item 2 of a) with title (item 1 of a) sound name "Glass"\nend run|

  defp by("browser", _title, _text, path), do: Koba.Notices.Show.push(path)
  defp by(_applescript, title, text, path), do: show(title, text, path)

  defp show(title, text, path) do
    cond do
      # The program of macOS itself has no address for a click.
      System.find_executable("terminal-notifier") ->
        Command.run(click(title, text, path), timeout: 10)

      System.find_executable("osascript") ->
        Command.run(["osascript", "-e", @script, "--", title, text], timeout: 10)

      true ->
        nil
    end
  end

  @doc false
  def click(title, text, path) do
    port = :koba |> Application.get_env(KobaWeb.Endpoint, []) |> get_in([:http, :port])
    address = "http://localhost:#{port}#{path}"
    ~w(terminal-notifier -sound Glass -title) ++ [title, "-message", text, "-open", address]
  end
end
