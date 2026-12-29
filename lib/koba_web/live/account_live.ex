defmodule KobaWeb.AccountLive do
  @moduledoc """
  The account of the person who is signed in: the passkeys, the recovery code, and the sessions. See #57.
  On one computer, Koba has no sign-in, so this page only says that.
  """
  use KobaWeb, :live_view

  alias Koba.{Accounts, ServerMode, SignIn}
  alias Koba.Accounts.Passkeys

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Accounts.subscribe()
    sign_in = socket.assigns[:sign_in]

    {:ok,
     socket
     |> assign(page_title: "Account", challenge: nil, name: nil, code: nil)
     |> assign(account_id: sign_in && id(Accounts.of(sign_in.session)))
     |> assign(session_id: sign_in && sign_in.session.id)
     |> load()}
  end

  defp id(nil), do: nil
  defp id(account), do: account.id

  defp load(%{assigns: %{account_id: nil}} = socket),
    do: assign(socket, account: nil, passkeys: [], sessions: [])

  defp load(socket) do
    id = socket.assigns.account_id

    assign(socket,
      account: Accounts.get(id),
      passkeys: Accounts.passkeys(id),
      sessions: SignIn.sessions(id, DateTime.utc_now())
    )
  end

  @impl true
  def handle_info(:accounts_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event(_event, _params, %{assigns: %{account: nil}} = socket), do: {:noreply, socket}

  def handle_event("add-passkey", %{"name" => name}, socket) do
    {challenge, options} = Passkeys.start_new(socket.assigns.account)

    {:noreply,
     socket
     |> assign(challenge: challenge, name: name)
     |> push_event("passkey-create", %{options: options, reply: "passkey-created"})}
  end

  def handle_event("passkey-created", %{"answer" => answer}, socket) do
    %{account: account, challenge: challenge, name: name} = socket.assigns
    socket = assign(socket, challenge: nil, name: nil)

    case challenge && Passkeys.finish_new(account, challenge, answer, name) do
      :ok ->
        # A new passkey is also a proof that the person is here.
        SignIn.confirm(socket.assigns.sign_in.session.id_hash, DateTime.utc_now())
        {:noreply, socket |> put_flash(:info, "Koba added the passkey") |> load()}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}

      nil ->
        {:noreply, put_flash(socket, :error, "The passkey did not work")}
    end
  end

  def handle_event("passkey-failed", %{"text" => text}, socket),
    do:
      {:noreply,
       socket |> assign(challenge: nil) |> put_flash(:error, String.slice(text, 0, 200))}

  def handle_event("remove-passkey", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id),
         do: Accounts.remove_passkey(socket.assigns.account.id, id)

    {:noreply, load(socket)}
  end

  def handle_event("new-recovery", _params, socket),
    do: {:noreply, assign(socket, code: Accounts.new_recovery(socket.assigns.account.id))}

  def handle_event("hide-recovery", _params, socket), do: {:noreply, assign(socket, code: nil)}

  def handle_event("end-session", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id),
         do: SignIn.close_one(socket.assigns.account.id, id)

    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={assigns[:work]}>
      <div id="account-page" phx-hook="Passkey">
        <h1 class="text-2xl font-semibold tracking-tight">Account</h1>
        <p :if={@account} class="text-sm text-muted-foreground">
          {@account.name} · {if @account.role == "owner",
            do: "Owner",
            else: "Guest, who can only read"}
          <span :if={@account.github_login}>· GitHub: {@account.github_login}</span>
        </p>
      </div>

      <.card :if={!@account} id="account-local">
        <.card_content class="p-6 text-sm">
          Koba on one computer has no sign-in. The person at this computer is the owner. A server has
          accounts with passkeys.
          <span :if={!ServerMode.on?()}>
            The owner prepares the invites on the page <.link
              navigate={~p"/accounts"}
              class="underline underline-offset-2"
            >Accounts</.link>.
          </span>
        </.card_content>
      </.card>

      <.card :if={@account} id="account-passkeys">
        <.card_header>
          <.card_title class="text-lg">Passkeys</.card_title>
          <.card_description>
            A passkey stays on your device. Koba has only its public key. Add a second passkey on
            another device, so that you can sign in without the first one.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3">
          <p :if={@passkeys == []} class="text-sm text-muted-foreground">
            This account has no passkey yet.
          </p>
          <ul class="divide-y text-sm">
            <li
              :for={key <- @passkeys}
              id={"passkey-#{key.id}"}
              class="flex flex-wrap items-center gap-3 py-2"
            >
              <.lucide name="lucide-key-round" class="size-4 shrink-0" />
              <span class="font-medium">{key.name}</span>
              <span class="text-muted-foreground">
                added {local_time(key.inserted_at)} · last use {local_time(key.used_at)}
              </span>
              <.button
                id={"passkey-remove-#{key.id}"}
                type="button"
                variant="ghost"
                size="sm"
                class="ml-auto"
                phx-click="remove-passkey"
                phx-value-id={key.id}
                data-confirm={"Remove the passkey #{key.name}?"}
              >
                Remove
              </.button>
            </li>
          </ul>
          <form id="passkey-add-form" phx-submit="add-passkey" class="flex flex-wrap items-end gap-3">
            <div class="min-w-56 flex-1 space-y-1 text-sm">
              <label for="passkey-name" class="font-medium">The name of the device</label>
              <.input id="passkey-name" type="text" name="name" value="" maxlength="60" required />
            </div>
            <.button type="submit" size="sm">Add a passkey</.button>
          </form>
        </.card_content>
      </.card>

      <.card :if={@account} id="account-recovery">
        <.card_header>
          <.card_title class="text-lg">Recovery code</.card_title>
          <.card_description>
            One code that signs you in one time, when you have no passkey. Koba shows it only now, and
            keeps only its hash. A new code replaces the old one.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-3 text-sm">
          <p>
            {if @account.recovery_hash,
              do: "This account has a code.",
              else: "This account has no code."}
          </p>
          <div
            :if={@code}
            id="recovery-code-shown"
            class="space-y-2 rounded-lg border bg-muted/40 p-3"
          >
            <p>Write this code down now. Koba does not show it again.</p>
            <code class="block break-all text-base font-semibold">{@code}</code>
            <.button type="button" variant="outline" size="sm" phx-click="hide-recovery">
              I have the code
            </.button>
          </div>
          <.button
            :if={!@code}
            id="recovery-new"
            type="button"
            variant="outline"
            size="sm"
            phx-click="new-recovery"
          >
            Make a new recovery code
          </.button>
        </.card_content>
      </.card>

      <.card :if={@account} id="account-sessions">
        <.card_header>
          <.card_title class="text-lg">Sessions</.card_title>
          <.card_description>Each browser where this account is signed in now.</.card_description>
        </.card_header>
        <.card_content>
          <ul class="divide-y text-sm">
            <li
              :for={session <- @sessions}
              id={"session-#{session.id}"}
              class="flex flex-wrap items-center gap-3 py-2"
            >
              <span>
                Started {local_time(session.started_at)} · ends {local_time(session.ends_at)}
              </span>
              <.badge :if={session.id == @session_id} variant="secondary">This browser</.badge>
              <.button
                :if={session.id != @session_id}
                id={"session-end-#{session.id}"}
                type="button"
                variant="ghost"
                size="sm"
                class="ml-auto"
                phx-click="end-session"
                phx-value-id={session.id}
              >
                Sign out
              </.button>
            </li>
          </ul>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
