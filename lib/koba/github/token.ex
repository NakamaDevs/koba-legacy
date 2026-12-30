defmodule Koba.GitHub.Token do
  @moduledoc "The token stays in memory. Koba does not write it to a file or a log."

  @doc "On a server, the token comes only from the environment. Without it, this gives nil."
  def read, do: if(Koba.ServerMode.on?(), do: given(), else: find())

  defp given do
    token = String.trim(System.get_env("GITHUB_TOKEN") || "")
    if token != "", do: token
  end

  defp find do
    with nil <- System.get_env("GITHUB_TOKEN"),
         {token, 0} when token not in ["", "\n"] <-
           Koba.Program.cmd("gh", ["auth", "token"] ++ user()) do
      String.trim(token)
    else
      token when is_binary(token) -> token
      {_output, status} -> raise "gh auth token#{named()} failed with exit code #{status}"
    end
  end

  @doc "The account of `gh` that Koba uses, or nil for the active one. See `docs/specs/k230-one-github-account.md`."
  def account, do: Application.get_env(:koba, :github_account)

  @doc "The variables for one command that signs in with `gh`, so that it uses the account of Koba."
  def environment do
    given = for name <- ~w(GITHUB_TOKEN GH_TOKEN), value = System.get_env(name), do: {name, value}
    if given == [] && account(), do: [{"GH_TOKEN", read()}], else: given
  end

  defp user, do: if(account(), do: ["--user", account()], else: [])
  defp named, do: if(account(), do: " for the account #{account()}")
end
