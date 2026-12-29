defmodule Koba.SignIn.Http do
  @moduledoc """
  The requests to the OpenID provider, for `assent`. Koba asks one time, follows no redirect, and waits 5
  seconds for the complete answer. The limit of `Req` is only for each part of an answer.

  A request has the secret and the code. So an error has only a kind, and no process ends with one.
  """
  @behaviour Assent.HTTPAdapter

  alias Assent.HTTPAdapter.HTTPResponse

  # In milliseconds, and in bytes.
  @limit 5_000
  @longest 1_000_000

  @impl true
  def request(method, address, body, headers, _options) do
    task = Task.async(fn -> ask(method, address, body, headers) end)

    case Task.yield(task, @limit) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, :timeout}
    end
  end

  defp ask(method, address, body, headers) do
    [
      method: method,
      url: address,
      body: body,
      headers: [{"user-agent", "koba"}, {"accept", "application/json"} | headers],
      retry: false,
      redirect: false,
      compressed: false,
      decode_body: false,
      receive_timeout: @limit,
      connect_options: [timeout: @limit],
      into: &collect/2
    ]
    |> Req.new()
    |> Koba.Outside.guard()
    |> Req.request()
    |> case do
      {:ok, %{private: %{too_long: true}}} -> {:error, :too_long}
      {:ok, response} -> {:ok, given(response)}
      {:error, _} -> {:error, :no_answer}
    end
  catch
    _kind, _reason -> {:error, :no_answer}
  end

  defp collect({:data, data}, {request, response}) do
    body = response.body <> data

    if byte_size(body) > @longest,
      do: {:halt, {request, Req.Response.put_private(response, :too_long, true)}},
      else: {:cont, {request, %{response | body: body}}}
  end

  defp given(response) do
    headers = for {name, values} <- response.headers, value <- values, do: {name, value}
    %HTTPResponse{status: response.status, headers: headers, body: response.body}
  end
end
