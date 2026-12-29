defmodule KobaWeb.SignedIn do
  @moduledoc """
  The check of the session in each live page of a server, because a move between pages makes no new request.
  At the end of the session, the page goes to the sign-in. See decisions 8 and 18 of
  `docs/specs/k36-sign-in-to-the-server.md`. On one computer, this does nothing.
  """
  use KobaWeb, :verified_routes

  import Phoenix.LiveView

  alias Koba.{ServerMode, SignIn}

  def on_mount(:default, _params, session, socket) do
    if settings = ServerMode.settings(),
      do: check(socket, SignIn.find_hash(settings, session["sign_in"], DateTime.utc_now())),
      else: {:cont, socket}
  end

  defp check(socket, nil), do: {:halt, redirect(socket, to: ~p"/sign-in")}

  defp check(socket, session) do
    role = Koba.Accounts.role(session)

    if role == :guest and not KobaWeb.GuestAccess.view?(socket.view) do
      {:halt, redirect(socket, to: ~p"/guest")}
    else
      if connected?(socket), do: watch(session)

      {:cont,
       socket
       |> Phoenix.Component.assign(:sign_in, %{role: role, session: session})
       |> attach_hook(:signed_in, :handle_info, &info/2)}
    end
  end

  defp info(:signed_out, socket), do: {:halt, redirect(socket, to: ~p"/sign-in")}
  defp info(_message, socket), do: {:cont, socket}

  # Another process waits for the end, because the page itself can be busy then.
  defp watch(session) do
    SignIn.subscribe(session.id_hash)
    page = self()
    left = max(DateTime.diff(session.ends_at, DateTime.utc_now(), :millisecond), 0)

    Task.Supervisor.start_child(Koba.Work.Programs, fn ->
      monitor = Process.monitor(page)

      receive do
        {:DOWN, ^monitor, :process, _, _} -> :ok
      after
        left -> SignIn.close(session.id_hash)
      end
    end)
  end
end
