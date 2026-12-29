defmodule KobaWeb.SignInsLive do
  @moduledoc "The tries to sign in to a server. See decision 20 of `docs/specs/k36-sign-in-to-the-server.md`."
  use KobaWeb, :live_view

  @results %{
    "signed_in" => {"Signed in", "lucide-circle-check", "text-emerald-700 dark:text-emerald-400"},
    "no_access" => {"No access", "lucide-ban", "text-red-700 dark:text-red-400"},
    "refused" => {"Refused", "lucide-circle-x", "text-red-700 dark:text-red-400"},
    "no_answer" =>
      {"The service did not answer", "lucide-hourglass", "text-amber-700 dark:text-amber-400"}
  }

  @ways %{
    "service" => "The service of the owner",
    "passkey" => "A passkey",
    "github" => "GitHub",
    "invite" => "An invite",
    "recovery" => "A recovery code",
    "request" => "A request for access"
  }

  @impl true
  def mount(_params, _session, socket) do
    tries = for try <- Koba.SignIn.list(), do: {try.at, @results[try.result], @ways[try.way]}
    {:ok, assign(socket, page_title: "Sign-ins", tries: tries)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Sign-ins</h1>
        <p class="text-sm text-muted-foreground">
          Each try that came back from the sign-in service: the newest 100 good ones, and the newest 100
          other ones. Koba does not know the account of a try.
        </p>
      </div>

      <.card id="sign-in-tries">
        <.card_content class="p-6">
          <.table id="sign-ins">
            <.table_header>
              <.table_row>
                <.table_head>Time</.table_head>
                <.table_head>Way</.table_head>
                <.table_head>Result</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row :for={{at, {text, icon, color}, way} <- @tries} data-try>
                <.table_cell class="whitespace-nowrap">{local_time(at)}</.table_cell>
                <.table_cell>{way}</.table_cell>
                <.table_cell>
                  <span class={["inline-flex items-center gap-1.5 font-medium", color]}>
                    <.lucide name={icon} class="size-4 shrink-0" /> {text}
                  </span>
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
          <p :if={@tries == []} class="pt-4 text-sm text-muted-foreground">There is no try yet.</p>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
