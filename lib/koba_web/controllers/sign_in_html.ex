defmodule KobaWeb.SignInHTML do
  @moduledoc "The page of the sign-in. It has no data of Koba."
  use KobaWeb, :html

  def new(assigns) do
    ~H"""
    <main class="flex min-h-screen items-center justify-center px-4 py-8">
      <.card id="sign-in" class="w-full max-w-sm">
        <.card_header>
          <h1 class="text-2xl font-semibold tracking-tight">Koba</h1>
          <.card_description>Only the owner of this server can sign in.</.card_description>
        </.card_header>
        <.card_content class="space-y-4">
          <.alert :if={text = Phoenix.Flash.get(@flash, :error)} id="sign-in-error" role="alert">
            <.lucide name="lucide-circle-exclamation-point" />
            <.alert_title>{text}</.alert_title>
          </.alert>
          <.form for={%{}} id="sign-in-form" action={~p"/sign-in"} method="post">
            <input type="hidden" name="to" value={@to} />
            <.button type="submit" class="w-full">Sign in</.button>
          </.form>
        </.card_content>
      </.card>
    </main>
    """
  end
end
