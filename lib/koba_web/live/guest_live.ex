defmodule KobaWeb.GuestLive do
  @moduledoc """
  The page of a guest: the open tickets of the projects that the owner selected for this account, and
  nothing else. A guest can only read. See decision 4 of #57.
  """
  use KobaWeb, :live_view

  alias Koba.{Accounts, Board}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Koba.Observer.subscribe()
    sign_in = socket.assigns[:sign_in]
    account = sign_in && Accounts.of(sign_in.session)
    {:ok, socket |> assign(page_title: "Projects", account_id: account && account.id) |> load()}
  end

  # The owner can change the list while the page is open, so each look reads the account again.
  defp load(socket) do
    account = Accounts.get(socket.assigns.account_id)
    projects = if account && account.role == "guest", do: account.projects, else: []

    # An empty list means all repositories to the board, so the page asks only with a name.
    tickets = if projects == [], do: [], else: Board.report(projects).tickets
    shown = Enum.filter(tickets, &Accounts.sees?(account, &1.repository))
    assign(socket, projects: projects, groups: Enum.group_by(shown, & &1.repository))
  end

  @impl true
  def handle_info(_message, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={assigns[:work]}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Projects</h1>
        <p class="text-sm text-muted-foreground">
          The open tickets of the projects that the owner selected for you. A guest can only read.
          Your passkeys are on the page <.link
            navigate={~p"/account"}
            class="underline underline-offset-2"
          >Account</.link>.
        </p>
      </div>

      <.card :if={@projects == []} id="guest-empty">
        <.card_content class="p-6 text-sm">The owner selected no project for you yet.</.card_content>
      </.card>

      <.card :for={name <- @projects} id={"guest-project-#{name}"}>
        <.card_header>
          <.card_title class="text-lg">{name}</.card_title>
          <.card_description>
            {plural(length(@groups[name] || []), "open ticket")}
          </.card_description>
        </.card_header>
        <.card_content>
          <ul class="divide-y text-sm">
            <li :for={ticket <- @groups[name] || []} class="flex flex-wrap items-baseline gap-2 py-2">
              <span class="font-medium">{ticket.number}</span>
              <span class="min-w-0 flex-1 break-words">{ticket.title}</span>
              <span class="text-muted-foreground">{Koba.Tickets.Finding.text(ticket.finding)}</span>
            </li>
          </ul>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
