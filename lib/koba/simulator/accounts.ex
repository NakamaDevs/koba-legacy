defmodule Koba.Simulator.Accounts do
  @moduledoc """
  The simulated GitHub for the accounts of #57: the numeric ID of a name, and the sign-in of the person of
  the pilot. Each user of the seed has an ID from its place in the list, so a name always has the same ID.
  """

  alias Koba.Simulator.World

  @first 7_000_001

  @doc "Answers `GET /users/NAME`."
  def user(login) do
    case find(login) do
      nil -> {404, %{"message" => "Not Found"}}
      user -> {200, user}
    end
  end

  @doc "Answers `GET /user`: the person of the token of the simulated sign-in, or the person of the pilot."
  def viewer(["Bearer sim-login-" <> login]), do: user(login)
  def viewer(_other), do: user(World.get(& &1["viewer"]))

  @doc "The page where GitHub asks the person. The simulator says yes at once, as the person of the pilot."
  def authorize(%{"redirect_uri" => back, "state" => state}) do
    viewer = World.get(& &1["viewer"])
    World.update(&World.record(&1, "GitHub", "Sign-in", viewer, %{"scope" => "none"}))
    World.tell()
    {:ok, back <> "?" <> URI.encode_query(code: "sim-code-" <> viewer, state: state)}
  end

  def authorize(_other), do: {400, %{"message" => "The request has no redirect_uri or no state"}}

  @doc "Changes the code of `authorize/1` to a token."
  def token(%{"code" => "sim-code-" <> login}),
    do: {200, %{"access_token" => "sim-login-" <> login, "token_type" => "bearer", "scope" => ""}}

  def token(_other), do: {200, %{"error" => "bad_verification_code"}}

  defp find(login) do
    name = String.downcase(to_string(login))

    World.get(fn state ->
      state
      |> users()
      |> Enum.with_index(@first)
      |> Enum.find_value(fn {{known, kind}, id} ->
        if String.downcase(known) == name,
          do: %{"id" => id, "login" => known, "type" => kind}
      end)
    end)
  end

  # The state has the users as a map from the name to the kind. The order of the names gives the IDs.
  defp users(state) do
    case state["users"] do
      %{} = users -> Enum.sort(users)
      list when is_list(list) -> for user <- list, do: {user["login"], user["kind"] || "User"}
      _ -> []
    end
  end
end
