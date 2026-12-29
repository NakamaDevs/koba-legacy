defmodule KobaWeb.AccountSignInHTML do
  @moduledoc "The pages of an invite, a recovery code, and a request for access. They have no data of Koba."
  use KobaWeb, :html

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :text, :string, required: true
  attr :flash, :map, required: true
  slot :inner_block, required: true

  defp page(assigns) do
    ~H"""
    <main class="flex min-h-screen items-center justify-center px-4 py-8">
      <.card id={@id} class="w-full max-w-sm">
        <.card_header>
          <h1 class="text-2xl font-semibold tracking-tight">{@title}</h1>
          <.card_description>{@text}</.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <.alert :if={text = Phoenix.Flash.get(@flash, :error)} id={"#{@id}-error"} role="alert">
            <.lucide name="lucide-circle-exclamation-point" />
            <.alert_title>{text}</.alert_title>
          </.alert>
          {render_slot(@inner_block)}
          <p class="text-sm">
            <.link href={~p"/sign-in"} class="underline underline-offset-2">Back to the sign-in</.link>
          </p>
        </.card_content>
      </.card>
    </main>
    """
  end

  def invite(assigns) do
    ~H"""
    <.page
      id="invite"
      title="Make an account"
      text="An invite works one time, for 7 days. After this step, add a passkey."
      flash={@flash}
    >
      <.form for={%{}} id="invite-form" action={~p"/sign-in/invite"} method="post" class="space-y-3">
        <div class="space-y-1">
          <label for="invite-code" class="text-sm font-medium">The code of the invite</label>
          <.input type="text" id="invite-code" name="code" value={@code} autocomplete="off" required />
        </div>
        <div class="space-y-1">
          <label for="invite-name" class="text-sm font-medium">Your name in Koba</label>
          <.input type="text" id="invite-name" name="name" value="" maxlength="60" required />
        </div>
        <.button type="submit" class="w-full">Make an account</.button>
      </.form>
    </.page>
    """
  end

  def recovery(assigns) do
    ~H"""
    <.page
      id="recovery"
      title="Use a recovery code"
      text="A recovery code works one time. After the sign-in, add a passkey and make a new code."
      flash={@flash}
    >
      <.form
        for={%{}}
        id="recovery-form"
        action={~p"/sign-in/recovery"}
        method="post"
        class="space-y-3"
      >
        <div class="space-y-1">
          <label for="recovery-code" class="text-sm font-medium">The recovery code</label>
          <.input type="text" id="recovery-code" name="code" value="" autocomplete="off" required />
        </div>
        <.button type="submit" class="w-full">Sign in</.button>
      </.form>
    </.page>
    """
  end

  def access(assigns) do
    ~H"""
    <.page
      id="access"
      title="No access"
      text="This account is not invited. You can ask the owner for access one time in 30 days."
      flash={@flash}
    >
      <.form
        :if={@state == :none}
        for={%{}}
        id="access-form"
        action={~p"/sign-in/access"}
        method="post"
      >
        <.button type="submit" class="w-full">Ask for access</.button>
      </.form>
      <p :if={@state == :asked} id="access-state" class="text-sm">
        The owner has your request. After a yes, sign in again.
      </p>
      <p :if={match?({:wait, _}, @state)} id="access-state" class="text-sm">
        This account has no access. The next request is possible on {Date.to_iso8601(elem(@state, 1))}.
      </p>
      <p :if={@state == :closed} id="access-state" class="text-sm">This account has no access.</p>
      <p :if={@state == :later} id="access-state" class="text-sm">
        Koba cannot take a request now. Try again later.
      </p>
    </.page>
    """
  end
end
