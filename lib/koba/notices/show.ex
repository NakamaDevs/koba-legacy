defmodule Koba.Notices.Show do
  @moduledoc """
  What shows a notification outside the page: AppleScript on this computer, or each browser that the owner
  allowed and that has a page of Koba open (#87). One setting selects one of them, so that nothing comes two
  times.

  A browser gets no private content: the kind and the number of the ticket, and a path of Koba. The
  details are only on the page.
  """
  use Ecto.Schema

  alias Koba.Notices.Notice
  alias Koba.Repo

  @topic "browser_notices"
  @ways ~w(applescript browser)

  schema "notice_settings" do
    field :show_by, :string
  end

  def ways, do: @ways

  @doc "The process gets `{:browser_notice, map}` for each notification that a browser must show."
  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)

  @doc """
  `"applescript"` or `"browser"`. Without a saved choice, a computer that has AppleScript uses it, and
  each other one, for example a server on Linux, uses the browser.
  """
  def by do
    case saved() do
      %__MODULE__{show_by: way} when way in @ways -> way
      _ -> default()
    end
  end

  defp default do
    if not Koba.ServerMode.on?() and System.find_executable("osascript") != nil,
      do: "applescript",
      else: "browser"
  end

  # Before the migration, the table is not there. The default then applies.
  defp saved do
    Repo.one(__MODULE__)
  rescue
    _ -> nil
  end

  @doc "Saves the choice."
  def set(way) when way in @ways do
    result =
      case saved() do
        nil -> Repo.insert(%__MODULE__{show_by: way})
        row -> row |> Ecto.Changeset.change(show_by: way) |> Repo.update()
      end

    with {:ok, _row} <- result, do: :ok
  rescue
    _ -> {:error, "Koba could not save the setting. Its table is not there yet."}
  end

  def set(_way), do: {:error, "Use applescript or browser."}

  @doc "Sends one notification to the open pages. `path` is the path of Koba that a click opens."
  def push(path) when is_binary(path) do
    Phoenix.PubSub.broadcast(Koba.PubSub, @topic, {:browser_notice, message(path)})
  end

  @doc """
  What a browser shows for this path. Only the kind and the number of the ticket are in the text. The
  same event has the same `tag`, so that two pages of one browser show one notification.
  """
  def message("/notifications/" <> id = path) do
    case notice(id) do
      %Notice{} = notice ->
        %{
          tag: "koba-notice-#{notice.id}-#{notice.count}",
          title: "Koba",
          body: text(notice),
          path: path
        }

      nil ->
        general(path)
    end
  end

  def message(path), do: general(path)

  defp general(path) do
    safe = if String.starts_with?(path, "/") and not String.starts_with?(path, "//"), do: path
    minute = div(System.system_time(:second), 60)

    %{
      tag: "koba-general-#{minute}",
      title: "Koba",
      body: "A new notification is in Koba.",
      path: safe || "/notifications"
    }
  end

  defp notice(id) do
    with {number, ""} <- Integer.parse(id), do: Repo.get(Notice, number), else: (_ -> nil)
  rescue
    _ -> nil
  end

  defp text(%Notice{number: nil} = notice), do: sentence(kind(notice.kind))
  defp text(%Notice{number: number} = notice), do: "Ticket #{name(number)}: #{kind(notice.kind)}."

  defp name(number), do: if(number =~ ~r/\A\d+\z/, do: "#" <> number, else: number)

  defp kind("question"), do: "an agent needs your answer"
  defp kind("person"), do: "a step waits for you"
  defp kind("failed"), do: "a step stopped with an error"
  defp kind("done"), do: "all steps are done"
  defp kind("review"), do: "a review is ready"
  defp kind("warning"), do: "a task has a warning"
  defp kind("computer"), do: "a computer is not connected"
  defp kind(_kind), do: "a new notification is in Koba"

  defp sentence(text), do: String.capitalize(text) <> "."
end
