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
    if connected?(socket), do: Notices.subscribe()

    {:cont,
     socket
     |> put(%{count: Notices.open_count(), items: nil})
     |> attach_hook(:notice_events, :handle_event, &event/3)
     |> attach_hook(:notice_info, :handle_info, &info/2)}
  end

  defp info(:notices_changed, socket) do
    socket = load(socket, socket.assigns.work.notices.items != nil)
    # Only the page of the notifications also reads its list.
    {if(socket.view == KobaWeb.NoticesLive, do: :cont, else: :halt), socket}
  end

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
    put(socket, %{count: Notices.open_count(), items: items})
  end

  defp put(socket, notices),
    do: assign(socket, :work, Map.put(socket.assigns.work, :notices, notices))
end
