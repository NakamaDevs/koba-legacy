defmodule KobaWeb.Api do
  @moduledoc """
  Answers each request under `/api`. It is the first plug of the endpoint, so the page of errors for
  development and the parser of a body never get such a request, which has the key. See
  `docs/specs/k29-use-koba-from-outside.md`, and `docs/specs/k31-act-from-outside.md` for the addresses
  that act. `/api/mcp` is for an AI application, see `docs/specs/k33-use-koba-through-mcp.md`, and
  `/api/pages` has what the pages show, see `docs/specs/k52-read-everything-through-mcp.md`. `/api/actions` has
  what the pages do, see `docs/specs/k84-act-through-mcp.md`.

  The order is: where the request comes from, its key, its method, its body, and then `Koba.Api`. On a server,
  the session of the owner is in place of the first two. See `docs/specs/k36-sign-in-to-the-server.md`.
  """
  import Plug.Conn

  require Logger

  alias Koba.Api.{Act, Actions, Fault, Key, Pages, State}
  alias Koba.ServerMode
  alias KobaWeb.{Access, ApiRouter, Guard, Mcp}

  @texts %{
    "refused" => "Koba does not answer this kind of request.",
    "no_key" => "This request does not have the key of Koba.",
    "only_get" => "Koba permits only GET here.",
    "only_post" => "Koba permits only POST here.",
    "wrong_type" => "The body must have the type application/json.",
    "too_long" => "The body has more than 16,000 bytes.",
    "wrong_body" => "The body must be a JSON object.",
    "wrong_address" => "The address has a part that Koba cannot read.",
    "no_address" => "Koba does not know this address.",
    "not_found" => "Koba does not know this ticket.",
    "error" => "Koba has an error. Its log has the reason."
  }

  # The other errors of an action have the status 409.
  @missing ~w(not_found unknown_question)
  # In bytes.
  @longest 16_000

  def init(options), do: options

  def call(%{path_info: ["api" | path]} = conn, _options) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    server? = ServerMode.on?()

    cond do
      # `KobaWeb.Guard` already checked the session, the name, and the origin.
      server? and Guard.session(conn) == nil ->
        error(conn, 401, "refused")

      not server? and not (Access.local?(conn) and own_origin?(conn)) ->
        error(conn, 403, "refused")

      not server? and Key.check(key(conn)) != :ok ->
        error(conn, 401, "no_key")

      action = action(path) ->
        act(conn, path, action)

      conn.method != "GET" ->
        conn |> put_resp_header("allow", "GET") |> error(405, "only_get")

      true ->
        read(conn, path)
    end
  end

  def call(conn, _options), do: conn

  # The addresses that act. All others only read.
  defp action(["tickets", _owner, _name, _number, action]) when action in ~w(start stop),
    do: action

  defp action(["questions", _id, "answer"]), do: "answer"
  defp action(["mcp"]), do: "mcp"
  defp action(["actions", _name]), do: "act"
  defp action(_path), do: nil

  defp act(%{method: "POST"} = conn, path, action) do
    with {:path, true} <- {:path, Enum.all?(path, &readable?/1)},
         {:type, true} <- {:type, json?(conn)},
         {:ok, text, conn} <- text(conn),
         {:ok, body} <- Jason.decode(text),
         {:ok, fields} <- check(action, body) do
      if action == "mcp",
        do: mcp(conn, fields),
        else: run(conn, input(action, Enum.map(path, &URI.decode/1), fields))
    else
      {:path, false} -> error(conn, 404, "not_found")
      {:type, false} -> error(conn, 415, "wrong_type")
      {:long, conn} -> error(conn, 413, "too_long")
      # This text names a field that Koba knows, and never a value.
      {:error, "" <> text} -> error(conn, 400, "wrong_body", text)
      {:error, _} -> error(conn, 400, "wrong_body")
    end
  end

  defp act(conn, _path, _action),
    do: conn |> put_resp_header("allow", "POST") |> error(405, "only_post")

  # `ash_ai` reads this field as a list of messages, and one request has one message.
  defp check("mcp", %{"_json" => _}), do: {:error, "The body must be one message."}
  defp check("mcp", %{} = message), do: {:ok, message}
  # Ash checks these fields.
  defp check("act", %{} = fields), do: {:ok, fields}
  defp check(action, body), do: Act.check(action, body)

  defp mcp(conn, message) do
    Mcp.call(conn, message)
  catch
    kind, reason -> broken(conn, kind, reason, __STACKTRACE__)
  end

  defp input("answer", ["questions", id, _], fields),
    do: {:answer, %{id: id, answer: fields["answer"]}}

  defp input("start", ["tickets", owner, name, number, _], fields),
    do: {:start, %{repository: "#{owner}/#{name}", number: number, fields: fields}}

  defp input("stop", ["tickets", owner, name, number, _], _fields),
    do: {:stop, %{repository: "#{owner}/#{name}", number: number}}

  defp input("act", ["actions", name], fields), do: {:act, name, fields}

  defp run(conn, input, private \\ %{})

  defp run(conn, {:act, name, fields}, _private) do
    case Actions.run(name, fields) do
      {:ok, answer} -> done(answer, conn)
      {:error, code, text} -> done(%{error: %{code: code, text: text}}, conn)
    end
  catch
    kind, reason -> broken(conn, kind, reason, __STACKTRACE__)
  end

  defp run(conn, {action, arguments}, private) do
    State
    |> Ash.ActionInput.for_action(action, arguments, private_arguments: private)
    |> Ash.run_action!()
    |> done(conn)
  catch
    kind, reason -> broken(conn, kind, reason, __STACKTRACE__)
  end

  defp done(answer, conn) do
    status =
      case answer do
        %{error: %{code: code}} when code in @missing -> 404
        %{error: %{code: "wrong_arguments"}} -> 400
        %{error: _} -> 409
        _ -> 200
      end

    conn |> put_status(status) |> answer(answer)
  end

  defp json?(conn) do
    with [type] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", more} <- Plug.Conn.Utils.content_type(type) do
      String.downcase(Map.get(more, "charset", "utf-8")) == "utf-8"
    else
      _ -> false
    end
  end

  defp text(conn) do
    case read_body(conn, length: @longest) do
      {:ok, text, conn} when byte_size(text) <= @longest -> {:ok, text, conn}
      {:error, reason} -> {:error, reason}
      {_more, _text, conn} -> {:long, conn}
    end
  end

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

  # A page has its own check of its fields, and `ApiRouter` does not know it.
  defp read(conn, ["pages" | name]) when length(name) < 2 do
    with true <- Enum.all?(name, &readable?/1),
         {:ok, fields} <- fields(fetch_query_params(conn).query_params, name),
         {:ok, fields} <- Pages.check(fields) do
      run(conn, {:page, %{fields: fields}})
    else
      {:error, text} -> error(conn, 400, "wrong_address", text)
      _ -> error(conn, 400, "wrong_address")
    end
  rescue
    # The query is not a text that Koba can read.
    _ in [Plug.Conn.InvalidQueryError, ArgumentError] -> error(conn, 400, "wrong_address")
  end

  defp read(conn, ["actions"]), do: run(conn, {:act, nil, %{}})

  defp read(conn, path) do
    with {:path, true} <- {:path, Enum.all?(path, &readable?/1)},
         {:now, false} <- {:now, now?(conn, path)},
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
      {:path, false} ->
        error(conn, 404, "not_found")

      # This reads the tracker, so it has errors that `ApiRouter` does not know.
      {:now, true} ->
        ["tickets", owner, name, number] = Enum.map(path, &URI.decode/1)
        run(conn, {:ticket, %{owner: owner, name: name, number: number}}, %{now: true})

      _error ->
        error(conn, 400, "wrong_address")
    end
  end

  # The name is in the path. A query has only texts, so the numbers come from them.
  defp fields(query, name) do
    if is_map_key(query, "name") do
      :error
    else
      fields =
        Map.new(query, fn {key, value} ->
          number? = key in ~w(offset run item) and is_binary(value) and value =~ ~r/\A\d{1,10}\z/
          {key, if(number?, do: String.to_integer(value), else: value)}
        end)

      {:ok, for(part <- name, into: fields, do: {"name", URI.decode(part)})}
    end
  end

  # Only `now=true` reads a tracker. Another value is an error of the caller.
  defp now?(conn, ["tickets", _, _, _]) do
    case fetch_query_params(conn).query_params do
      %{"now" => "true"} -> true
      %{"now" => _} -> :error
      _ -> false
    end
  rescue
    _ in [Plug.Conn.InvalidQueryError, ArgumentError] -> :error
  end

  defp now?(_conn, _path), do: false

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
    kind, reason -> broken(conn, kind, reason, __STACKTRACE__)
  end

  # Only the error, and not the request. The text of an error can have a value of a body.
  defp broken(conn, kind, reason, stack) do
    Fault.log(kind, reason, stack, text: conn.method == "GET")
    error(conn, 500, "error")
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

  defp error(conn, status, code, text \\ nil),
    do: conn |> put_status(status) |> answer(%{error: %{code: code, text: text || @texts[code]}})

  defp answer(conn, answer) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(conn.status, Jason.encode!(answer))
    |> halt()
  end

  defp body(conn, code) do
    conn
    |> put_resp_content_type("application/json")
    |> Map.put(:resp_body, Jason.encode!(%{error: %{code: code, text: @texts[code]}}))
  end
end
