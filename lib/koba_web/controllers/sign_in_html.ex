defmodule KobaWeb.SignInHTML do
  @moduledoc "The page of the sign-in. It has no data of Koba."
  use KobaWeb, :html

  def new(assigns) do
    ~H"""
    <main class="flex min-h-screen items-center justify-center px-4 py-8">
      <.card id="sign-in" class="w-full max-w-sm">
        <.card_header>
          <h1 class="text-2xl font-semibold tracking-tight">Koba</h1>
          <.card_description>
            Sign in with a passkey first. An account needs an invite.
          </.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <.alert :if={text = Phoenix.Flash.get(@flash, :error)} id="sign-in-error" role="alert">
            <.lucide name="lucide-circle-exclamation-point" />
            <.alert_title>{text}</.alert_title>
          </.alert>
          <%!-- `assets/js/passkey.js` asks the device, and shows an error in the paragraph. --%>
          <.button
            type="button"
            id="passkey-sign-in"
            class="w-full"
            data-passkey-sign-in
            data-to={@to}
          >
            Sign in with a passkey
          </.button>
          <p
            id="passkey-sign-in-error"
            role="alert"
            class="hidden text-sm text-red-700 dark:text-red-400"
          >
          </p>
          <.form
            :if={@github?}
            for={%{}}
            id="sign-in-github-form"
            action={~p"/sign-in/github"}
            method="post"
          >
            <input type="hidden" name="to" value={@to} />
            <.button type="submit" variant="outline" class="w-full">Sign in with GitHub</.button>
          </.form>
          <.form for={%{}} id="sign-in-form" action={~p"/sign-in"} method="post">
            <input type="hidden" name="to" value={@to} />
            <.button type="submit" variant="outline" class="w-full">
              Sign in with the service of the owner
            </.button>
          </.form>
          <p class="text-sm">
            <.link href={~p"/sign-in/invite"} class="underline underline-offset-2">
              Have an invite? Make an account
            </.link>
          </p>
          <p class="text-sm">
            <.link href={~p"/sign-in/recovery"} class="underline underline-offset-2">
              Use a recovery code
            </.link>
          </p>
        </.card_content>
      </.card>
    </main>
    """
  end
end
