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
         {token, 0} <- Koba.Program.cmd("gh", ["auth", "token"]) do
      String.trim(token)
    else
      token when is_binary(token) -> token
      {_output, status} -> raise "gh auth token failed with exit code #{status}"
    end
  end
end
