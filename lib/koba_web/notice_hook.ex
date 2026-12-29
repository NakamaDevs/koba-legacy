defmodule KobaWeb.NoticeHook do
  @moduledoc """
  The kept notifications on each page: `@work.notices` has the number of the open ones and the panel. It
  comes after `KobaWeb.WorkHook`, which makes `@work`. See `docs/specs/k49-notifications-and-discord.md`.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView

  alias Koba.Notices

  @shown 10

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket) do
      Notices.subscribe()
      Notices.Show.subscribe()
    end

    {:cont,
     socket
     |> put(%{count: Notices.open_count(), items: nil, by: Notices.Show.by()})
     |> attach_hook(:notice_events, :handle_event, &event/3)
     |> attach_hook(:notice_info, :handle_info, &info/2)}
  end

  defp info(:notices_changed, socket) do
    socket = load(socket, socket.assigns.work.notices.items != nil)
    # Only the page of the notifications also reads its list.
    {if(socket.view == KobaWeb.NoticesLive, do: :cont, else: :halt), socket}
  end

  # Each open page sends it to its browser. The browser shows it one time, and only when the owner allowed
  # it there. See `assets/js/notifications.js`.
  defp info({:browser_notice, message}, socket),
    do: {:halt, push_event(socket, "notify", message)}

  defp info(_message, socket), do: {:cont, socket}

  defp event("notices-open", _params, socket) do
    socket = load(socket, true)
    # The dots stay until the next change, so that the owner sees what is new.
    if may_act?(socket), do: Notices.see(for n <- socket.assigns.work.notices.items, do: n.id)
    {:halt, socket}
  end

  defp event("notices-close", _params, socket),
    do: {:halt, socket |> load(false) |> push_event("focus-on", %{id: "notices-button"})}

  defp event("notice-done", %{"id" => id}, socket) do
    act(socket, fn ->
      with {:ok, id} <- Ecto.Type.cast(:id, id), do: Notices.finish(id)
    end)
  end

  defp event("notices-done", _params, socket), do: act(socket, &Notices.finish_open/0)

  # What shows a notification: AppleScript or the browser.
  defp event("notify-by", %{"way" => way}, socket) do
    if may_act?(socket) do
      case Notices.Show.set(way) do
        :ok ->
          open? = socket.assigns.work.notices.items != nil
          {:halt, socket |> load(open?) |> put_flash(:info, "Saved")}

        {:error, text} ->
          {:halt, put_flash(socket, :error, text)}
      end
    else
      {:halt, put_flash(socket, :error, "Koba does not know you, so it changes nothing")}
    end
  end

  # The owner pressed the button of the page, and the browser shows this one as a check.
  defp event("notify-try", _params, socket) do
    message = %{
      tag: "koba-try-#{System.unique_integer([:positive])}",
      title: "Koba",
      body: "This browser shows the notifications of Koba.",
      path: "/notifications"
    }

    {:halt, push_event(socket, "notify", message)}
  end

  defp event(_name, _params, socket), do: {:cont, socket}

  defp act(socket, function) do
    if may_act?(socket) do
      function.()
      {:halt, socket}
    else
      {:halt, put_flash(socket, :error, "Koba does not know you, so it changes nothing")}
    end
  end

  # The owner of a server can also mark them there.
  defp may_act?(socket), do: socket.assigns.work.computers?

  defp load(socket, open?) do
    items = if open?, do: Notices.open(@shown)
    put(socket, %{count: Notices.open_count(), items: items, by: Notices.Show.by()})
  end

  defp put(socket, notices),
    do: assign(socket, :work, Map.put(socket.assigns.work, :notices, notices))
end
