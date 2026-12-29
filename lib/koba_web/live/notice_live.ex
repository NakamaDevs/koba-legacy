defmodule KobaWeb.NoticeLive do
  @moduledoc """
  The address of one notification, for a link in Discord and in macOS. It opens the place of the
  notification, and first its tab in Rex. See `docs/specs/k49-notifications-and-discord.md`.
  """
  use KobaWeb, :live_view

  alias Koba.Notices

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    notice = Notices.get(id)
    socket = assign(socket, page_title: "Notification", notice: notice)

    cond do
      notice == nil ->
        text = "Koba does not have this notification any more"
        {:ok, socket |> put_flash(:error, text) |> push_navigate(to: ~p"/notifications")}

      socket.assigns.live_action == :ticket ->
        # On a server, the owner can mark a notification, and nobody can use Rex.
        if socket.assigns.work.computers?, do: Notices.see([notice.id])
        {:ok, push_navigate(socket, to: notice.path)}

      not socket.assigns.work.allowed? ->
        text = "Koba does not know you, so it does not change the Rex app"
        text = KobaWeb.WorkHook.refusal(socket.assigns.work, text)
        {:ok, socket |> put_flash(:error, text) |> push_navigate(to: notice.path)}

      # A preview of the link has no connection, and it must not move the focus of the owner.
      connected?(socket) ->
        Notices.see([notice.id])
        {:ok, start_async(socket, :rex, fn -> Notices.show_in_rex(notice) end)}

      true ->
        {:ok, socket}
    end
  end

  @impl true
  def handle_async(:rex, result, socket) do
    socket =
      case result do
        {:ok, :ok} ->
          put_flash(socket, :info, "The Rex app shows the tab of this run")

        {:ok, :closed} ->
          text = "The tab of this run is closed. The Rex app shows the session of the ticket."
          put_flash(socket, :info, text)

        {:ok, {:error, message}} ->
          put_flash(socket, :error, message)

        _ ->
          put_flash(socket, :error, "Koba could not open Rex")
      end

    {:noreply, push_navigate(socket, to: socket.assigns.notice.path)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <p id="opens-rex" role="status" class="flex items-center gap-2 text-sm text-muted-foreground">
        <.lucide name="lucide-loader" class="size-4 motion-safe:animate-spin" />
        Koba opens the tab in the Rex app, and then the ticket.
      </p>
    </Layouts.app>
    """
  end
end
