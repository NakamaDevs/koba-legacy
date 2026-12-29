defmodule KobaWeb.AccountsLive do
  @moduledoc """
  The page of the owner for the accounts of a server: the list of invited GitHub accounts, the requests for
  access, the invites, and what each guest sees. See #57. On one computer, the owner prepares the lists here.
  """
  use KobaWeb, :live_view

  alias Koba.{Accounts, Observer, ServerMode, SignIn}
  alias Koba.Accounts.Passkeys

  @states %{
    "invited" => "Invited",
    "asked" => "Asks for access",
    "refused" => "Refused",
    "blocked" => "Blocked"
  }

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Accounts.subscribe()
    sign_in = socket.assigns[:sign_in]

    {:ok,
     socket
     |> assign(page_title: "Accounts", owner?: sign_in == nil or sign_in.role == :owner)
     |> assign(challenge: nil, pending: nil, invite: nil, states: @states)
     |> load()}
  end

  defp load(socket) do
    assign(socket,
      accounts: Accounts.list(),
      people: Accounts.people(),
      invites: Accounts.invites(),
      names: Observer.names() |> Enum.sort_by(&String.downcase/1)
    )
  end

  @impl true
  def handle_info(:accounts_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event(_event, _params, %{assigns: %{owner?: false}} = socket),
    do: {:noreply, put_flash(socket, :error, "Only the owner can change the accounts")}

  # These two give a person access, so the owner uses the passkey again first.
  def handle_event("invite-person", %{"login" => login}, socket),
    do: {:noreply, confirmed(socket, {:person, login})}

  def handle_event("new-invite", _params, socket), do: {:noreply, confirmed(socket, :invite)}

  def handle_event("passkey-used", %{"answer" => answer}, socket) do
    %{challenge: challenge, pending: pending, sign_in: sign_in} = socket.assigns
    socket = assign(socket, challenge: nil, pending: nil)
    own = Accounts.of(sign_in.session)

    case challenge && Passkeys.finish_use(challenge, answer) do
      {:ok, %{id: id}} when own != nil and id == own.id ->
        SignIn.confirm(sign_in.session.id_hash, DateTime.utc_now())
        {:noreply, act(socket, pending)}

      _ ->
        {:noreply, put_flash(socket, :error, "Koba does not know this passkey")}
    end
  end

  def handle_event("passkey-failed", %{"text" => text}, socket) do
    {:noreply,
     socket
     |> assign(challenge: nil, pending: nil)
     |> put_flash(:error, String.slice(text, 0, 200))}
  end

  def handle_event("hide-invite", _params, socket), do: {:noreply, assign(socket, invite: nil)}

  def handle_event("revoke-invite", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id), do: Accounts.revoke_invite(id)
    {:noreply, load(socket)}
  end

  def handle_event("answer", %{"id" => id, "answer" => answer}, socket)
      when answer in ["yes", "no", "block"] do
    with {id, ""} <- Integer.parse(id), do: Accounts.answer(id, String.to_existing_atom(answer))
    {:noreply, load(socket)}
  end

  def handle_event("remove-person", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id), do: Accounts.remove_person(id)
    {:noreply, load(socket)}
  end

  def handle_event("projects", %{"account" => id} = params, socket) do
    names = Enum.filter(List.wrap(params["projects"]), &(&1 in socket.assigns.names))
    with {id, ""} <- Integer.parse(id), do: Accounts.set_projects(id, names)
    {:noreply, socket |> put_flash(:info, "Koba saved the projects of the guest") |> load()}
  end

  def handle_event("remove-account", %{"id" => id}, socket) do
    socket =
      with {id, ""} <- Integer.parse(id), {:error, text} <- Accounts.remove(id) do
        put_flash(socket, :error, text)
      else
        _ -> socket
      end

    {:noreply, load(socket)}
  end

  # On one computer, the person at the computer is the owner, and there is no passkey to ask for.
  defp confirmed(socket, action) do
    sign_in = socket.assigns[:sign_in]

    cond do
      sign_in == nil ->
        act(socket, action)

      SignIn.confirmed?(fresh(sign_in.session), DateTime.utc_now()) ->
        act(socket, action)

      own = Accounts.of(sign_in.session) ->
        if Accounts.passkeys(own.id) == [] do
          put_flash(
            socket,
            :error,
            "Add a passkey on the page Account first. Koba asks for it here."
          )
        else
          {challenge, options} = Passkeys.start_use(own)

          socket
          |> assign(challenge: challenge, pending: action)
          |> push_event("passkey-use", %{options: options, reply: "passkey-used"})
        end

      true ->
        put_flash(socket, :error, "Sign in again")
    end
  end

  defp fresh(session),
    do: SignIn.find_hash(ServerMode.settings(), session.id_hash, DateTime.utc_now())

  defp act(socket, {:person, login}) do
    case Accounts.invite_person(login) do
      {:ok, name} -> socket |> put_flash(:info, "#{name} can sign in with GitHub now") |> load()
      {:error, text} -> put_flash(socket, :error, text)
    end
  end

  defp act(socket, :invite), do: socket |> assign(invite: Accounts.invite("guest")) |> load()
  defp act(socket, _none), do: socket

  defp invite_link(code) do
    if ServerMode.on?(),
      do: ServerMode.origin() <> "/sign-in/invite?" <> URI.encode_query(code: code),
      else: code
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div id="accounts-page" phx-hook="Passkey">
        <h1 class="text-2xl font-semibold tracking-tight">Accounts</h1>
        <p class="text-sm text-muted-foreground">
          Who can sign in to the server of Koba. A guest can only read, and sees only the projects that
          you select. Koba sends no email. A request for access gives no access.
        </p>
      </div>

      <.card id="accounts-people">
        <.card_header>
          <.card_title class="text-lg">GitHub accounts</.card_title>
          <.card_description>
            An invited account signs in with GitHub, without a code. Koba keeps the numeric ID of the
            account, so another account that takes the same name later gets no access. A person can ask
            for access one time in {Accounts.request_days()} days.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3">
          <form id="person-form" phx-submit="invite-person" class="flex flex-wrap items-end gap-3">
            <div class="min-w-56 flex-1 space-y-1 text-sm">
              <label for="person-login" class="font-medium">A GitHub name</label>
              <.input id="person-login" type="text" name="login" value="" maxlength="39" required />
            </div>
            <.button type="submit" size="sm" disabled={!@owner?}>Invite</.button>
          </form>
          <p :if={@people == []} class="text-sm text-muted-foreground">The list is empty.</p>
          <ul class="divide-y text-sm">
            <li
              :for={person <- @people}
              id={"person-#{person.id}"}
              data-state={person.state}
              class="flex flex-wrap items-center gap-2 py-2"
            >
              <span class="font-medium">{person.login || "An account"}</span>
              <span class="text-muted-foreground">ID {person.github_id}</span>
              <.badge variant={if person.state == "asked", do: "default", else: "outline"}>
                {@states[person.state]}
              </.badge>
              <span :if={person.asked_at} class="text-muted-foreground">
                asked {local_time(person.asked_at)}
              </span>
              <span class="ml-auto flex flex-wrap gap-1">
                <.button
                  :for={{answer, text} <- answers(person.state)}
                  id={"person-#{answer}-#{person.id}"}
                  type="button"
                  variant="outline"
                  size="sm"
                  phx-click="answer"
                  phx-value-id={person.id}
                  phx-value-answer={answer}
                  disabled={!@owner?}
                >
                  {text}
                </.button>
                <.button
                  id={"person-remove-#{person.id}"}
                  type="button"
                  variant="ghost"
                  size="sm"
                  phx-click="remove-person"
                  phx-value-id={person.id}
                  disabled={!@owner?}
                  data-confirm="Remove this account from the list? A guest account from it also goes away."
                >
                  Remove
                </.button>
              </span>
            </li>
          </ul>
        </.card_content>
      </.card>

      <.card id="accounts-invites">
        <.card_header>
          <.card_title class="text-lg">Invites</.card_title>
          <.card_description>
            For a person without GitHub. An invite makes one guest account, one time, in 7 days. Koba
            shows its code only now.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <div :if={@invite} id="invite-shown" class="space-y-2 rounded-lg border bg-muted/40 p-3">
            <p>Give this to the person now. Koba does not show it again.</p>
            <code class="block break-all font-semibold">{invite_link(@invite)}</code>
            <.button type="button" variant="outline" size="sm" phx-click="hide-invite">Done</.button>
          </div>
          <.button id="invite-new" type="button" size="sm" phx-click="new-invite" disabled={!@owner?}>
            Make an invite
          </.button>
          <ul class="divide-y">
            <li
              :for={invite <- @invites}
              id={"invite-#{invite.id}"}
              class="flex flex-wrap items-center gap-3 py-2"
            >
              <span>Made {local_time(invite.inserted_at)} · works until {local_time(invite.ends_at)}</span>
              <.button
                type="button"
                variant="ghost"
                size="sm"
                class="ml-auto"
                phx-click="revoke-invite"
                phx-value-id={invite.id}
                disabled={!@owner?}
              >
                Remove
              </.button>
            </li>
          </ul>
        </.card_content>
      </.card>

      <.card id="accounts-list">
        <.card_header>
          <.card_title class="text-lg">Accounts</.card_title>
          <.card_description>
            The owner can start work, answer a question, add a computer, and invite a person. A guest
            reads the open tickets of the selected projects.
          </.card_description>
        </.card_header>
        <.card_content class="divide-y text-sm">
          <p :if={@accounts == []} class="text-muted-foreground">
            There is no account yet. The first sign-in to the server makes the account of the owner.
          </p>
          <div :for={account <- @accounts} id={"account-#{account.id}"} class="space-y-2 py-3">
            <p class="flex flex-wrap items-center gap-2">
              <span class="font-medium">{account.name}</span>
              <.badge variant="outline">
                {if account.role == "owner", do: "Owner", else: "Guest"}
              </.badge>
              <span class="text-muted-foreground">
                {plural(length(account.passkeys), "passkey")}
                <span :if={account.github_login}>· GitHub: {account.github_login}</span>
                · since {local_time(account.inserted_at)}
              </span>
              <.button
                id={"account-remove-#{account.id}"}
                type="button"
                variant="ghost"
                size="sm"
                class="ml-auto"
                phx-click="remove-account"
                phx-value-id={account.id}
                disabled={!@owner?}
                data-confirm={"Remove the account #{account.name}? Its sessions end now."}
              >
                Remove
              </.button>
            </p>
            <form
              :if={account.role == "guest"}
              id={"account-projects-#{account.id}"}
              phx-submit="projects"
              class="space-y-2"
            >
              <input type="hidden" name="account" value={account.id} />
              <fieldset class="flex flex-wrap gap-x-4 gap-y-1">
                <legend class="pb-1 font-medium">The projects that this guest sees</legend>
                <label :for={name <- @names} class="inline-flex items-center gap-1.5">
                  <input
                    type="checkbox"
                    name="projects[]"
                    value={name}
                    checked={name in account.projects}
                    class="size-4 rounded border-input"
                  />
                  {name}
                </label>
              </fieldset>
              <.button type="submit" variant="outline" size="sm" disabled={!@owner?}>Save</.button>
            </form>
          </div>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end

  defp answers("asked"), do: [{"yes", "Yes"}, {"no", "No"}, {"block", "Block"}]
  defp answers("invited"), do: [{"block", "Block"}]
  defp answers("refused"), do: [{"yes", "Yes"}, {"block", "Block"}]
  defp answers(_blocked), do: [{"yes", "Invite"}]
end
