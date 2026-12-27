defmodule KobaWeb.Api do
  @moduledoc """
  Answers each request under `/api`. It is the first plug of the endpoint, so the page of errors for
  development and the parser of a body never get such a request, which has the key. See
  `docs/specs/k29-use-koba-from-outside.md`.

  The order is: where the request comes from, its key, its method, and then `Koba.Api`.
  """
  import Plug.Conn

  require Logger

  alias Koba.Api.Key
  alias KobaWeb.{Access, ApiRouter}

  @texts %{
    "refused" => "Koba does not answer this kind of request.",
    "no_key" => "This request does not have the key of Koba.",
    "only_get" => "Koba permits only GET here.",
    "wrong_address" => "The address has a part that Koba cannot read.",
    "no_address" => "Koba does not know this address.",
    "not_found" => "Koba does not know this ticket.",
    "error" => "Koba has an error. Its log has the reason."
  }

  def init(options), do: options

  def call(%{path_info: ["api" | path]} = conn, _options) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    cond do
      not (Access.local?(conn) and own_origin?(conn)) -> error(conn, 403, "refused")
      Key.check(key(conn)) != :ok -> error(conn, 401, "no_key")
      conn.method != "GET" -> conn |> put_resp_header("allow", "GET") |> error(405, "only_get")
      true -> read(conn, path)
    end
  end

  def call(conn, _options), do: conn

  defp own_origin?(conn) do
    own = "#{conn.scheme}://#{conn |> get_req_header("host") |> List.first(conn.host)}"
    Enum.all?(get_req_header(conn, "origin"), &(&1 == own))
  end

  defp key(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> key] -> key
      _ -> nil
    end
  end

  defp read(conn, path) do
    with {:path, true} <- {:path, Enum.all?(path, &readable?/1)},
         {:ok, query} <- query(conn, path) do
      # Ash gets no header, and only the parameter that Koba knows.
      %{
        conn
        | req_headers: [],
          query_string: query,
          query_params: %Plug.Conn.Unfetched{aspect: :query_params},
          path_info: path,
          script_name: conn.script_name ++ ["api"]
      }
      |> register_before_send(&finish/1)
      |> ask()
    else
      # No ticket has such a number.
      {:path, false} -> error(conn, 404, "not_found")
      :error -> error(conn, 400, "wrong_address")
    end
  end

  defp query(conn, path) do
    case {path, fetch_query_params(conn).query_params} do
      {["tickets"], %{"repository" => repository}} ->
        # A blank name is an error of the caller, and not a question for all repositories.
        if is_binary(repository) and String.printable?(repository) and
             String.trim(repository) != "",
           do: {:ok, URI.encode_query(repository: repository)},
           else: :error

      _ ->
        {:ok, ""}
    end
  rescue
    _ in [Plug.Conn.InvalidQueryError, ArgumentError] -> :error
  end

  defp readable?(part) do
    String.printable?(URI.decode(part))
  rescue
    ArgumentError -> false
  end

  defp ask(conn) do
    conn |> ApiRouter.call(ApiRouter.init([])) |> halt()
  catch
    kind, reason ->
      # Only the error, and not the request.
      Logger.error(
        "The API has an error: " <> Exception.format(kind, reason, places(__STACKTRACE__))
      )

      error(conn, 500, "error")
  end

  # The place of an error can have the values of a call.
  defp places(stack) do
    for {module, name, arguments, place} <- stack,
        do: {module, name, if(is_list(arguments), do: length(arguments), else: arguments), place}
  end

  # The errors of Ash have another form, and some have text of the request.
  defp finish(%{status: 200} = conn), do: put_resp_content_type(conn, "application/json")

  defp finish(%{status: 404} = conn) do
    code = if match?(["tickets", _, _, _], conn.path_info), do: "not_found", else: "no_address"
    body(conn, code)
  end

  defp finish(%{status: 500, resp_body: "{\"error\"" <> _} = conn), do: conn

  defp finish(conn) do
    Logger.error("The API has an error: Ash gave the status #{conn.status}")
    conn |> put_status(500) |> body("error")
  end

  defp error(conn, status, code),
    do: conn |> put_status(status) |> body(code) |> Map.put(:state, :set) |> send_resp() |> halt()

  defp body(conn, code) do
    conn
    |> put_resp_content_type("application/json")
    |> Map.put(:resp_body, Jason.encode!(%{error: %{code: code, text: @texts[code]}}))
  end
end
