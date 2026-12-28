# The browser of the proof, through the proxy with HTTPS. The cookies stay in /tmp/cookies between two calls.
#
#   client.exs closed          asks for data without a session
#   client.exs sign-in         signs in through the provider
#   client.exs add             adds a computer in the live page, writes its code to /tmp/code, and waits until
#                              the same page says that the computer is connected
#   client.exs see TEXT PATH   the page has this text, with the session of before
#   client.exs hold SECONDS    keeps a live page open
defmodule Proof.Client do
  @moduledoc false
  use WebSockex

  @address "https://koba.example.test"
  @authority "/tmp/authority.crt"

  def run(["closed"]) do
    for path <- ["/", "/tickets", "/computers", "/repositories"] do
      %{status: 302, headers: headers, body: ""} = get(@address <> path, %{})
      ["/sign-in" <> _] = headers["location"]
    end

    for path <- ["/api/status", "/api/tickets", "/no-such-address"] do
      answer = get(@address <> path, %{})
      true = answer.status in [302, 401]
      "" = answer.body
    end

    {:error, %WebSockex.RequestError{code: code}} = connect("vsn=2.0.0", %{})
    true = code in [401, 403]
  end

  def run(["sign-in"]) do
    page = get(@address <> "/sign-in?to=%2Fcomputers", %{})
    cookies = cookies(%{}, page)
    [_, token] = Regex.run(~r/name="_csrf_token"[^>]* value="([^"]+)"/, page.body)

    answer =
      request(:post, @address <> "/sign-in", cookies, form: [_csrf_token: token, to: "/computers"])

    %{status: 302, headers: %{"location" => ["https://id.example.test/" <> _ = provider]}} = answer
    cookies = cookies(cookies, answer)
    %{status: 302, headers: %{"location" => [back]}} = get(provider, %{})
    @address <> "/sign-in/callback?" <> _ = back
    answer = get(back, cookies)
    %{status: 302, headers: %{"location" => ["/computers"]}} = answer
    cookies = cookies(cookies, answer)
    true = is_map_key(cookies, "__Host-koba")
    File.write!("/tmp/cookies", :erlang.term_to_binary(cookies))
    %{status: 200} = get(@address <> "/computers", cookies)
  end

  def run(["see", text, path]) do
    answer = get(@address <> path, saved())
    %{status: 200} = answer
    true = answer.body =~ text
  end

  def run(["add"]) do
    live = open("/computers")
    false = live.text =~ "invented-computer"
    event(live, "2", %{type: "click", event: "open", value: %{}})
    event(live, "3", %{type: "form", event: "add", value: "computer[name]=invented-computer"})
    text = until(live, ~r/[A-Z2-7]{4}-[A-Z2-7]{4}-[A-Z2-7]{4}-[A-Z2-7]{4}/)
    File.write!("/tmp/code.new", text)
    File.rename!("/tmp/code.new", "/tmp/code")
    # The connector comes now. The page gets the change through the same connection.
    until(live, ~r/\bConnected</)
    until(live, ~r/1 clone/)
  end

  def run(["hold", seconds]) do
    live = open("/computers")
    beat(live, System.monotonic_time(:second) + String.to_integer(seconds), 10)
  end

  # The live page

  defp open(path) do
    cookies = saved()
    page = get(@address <> path, cookies)
    %{status: 200} = page
    [_, csrf] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, page.body)
    [main] = Regex.run(~r/<div[^>]*data-phx-main[^>]*>/, page.body)
    value = fn name -> Regex.run(~r/ #{name}="([^"]*)"/, main) |> List.last() end

    query = URI.encode_query(_csrf_token: csrf, _mounts: 0, vsn: "2.0.0")
    {:ok, socket} = connect(query, cookies(cookies, page))
    live = %{socket: socket, topic: "lv:" <> value.("id"), text: page.body}

    push(live, "1", "phx_join", %{
      url: @address <> path,
      params: %{_csrf_token: csrf, _mounts: 0},
      session: value.("data-phx-session"),
      static: value.("data-phx-static")
    })

    until(live, ~r/"rendered"/)
    live
  end

  defp event(live, ref, payload), do: push(live, ref, "event", payload)

  defp push(live, ref, name, payload),
    do: WebSockex.cast(live.socket, {:send, Jason.encode!(["1", ref, live.topic, name, payload])})

  # The found text in all messages of this page. An error of the page ends the client.
  defp until(live, pattern) do
    case Regex.run(pattern, Process.get(:messages, "")) do
      [found | _] ->
        found

      nil ->
        receive do
          {:text, text} ->
            if text =~ ~s("status":"error") or text =~ "phx_error",
              do: raise("the page has an error")

            Process.put(:messages, Process.get(:messages, "") <> text <> "\n")
            until(live, pattern)

          :closed ->
            raise "the live connection ended"
        after
          60_000 -> raise "the page did not show #{inspect(pattern)}"
        end
    end
  end

  defp beat(live, stop, ref) do
    if System.monotonic_time(:second) < stop do
      text = Jason.encode!([nil, "#{ref}", "phoenix", "heartbeat", %{}])
      WebSockex.cast(live.socket, {:send, text})
      until(live, ~r/"#{ref}","phoenix","phx_reply"/)
      Process.sleep(5_000)
      beat(live, stop, ref + 1)
    end
  end

  defp connect(query, cookies) do
    address = "wss://koba.example.test/live/websocket?" <> query
    headers = [{"Cookie", header(cookies)}, {"Origin", @address}]
    conn = WebSockex.Conn.new(address, extra_headers: headers, cacerts: [authority()])
    WebSockex.start(conn, __MODULE__, self())
  end

  @impl true
  def handle_frame({:text, text}, owner) do
    send(owner, {:text, text})
    {:ok, owner}
  end

  def handle_frame(_frame, owner), do: {:ok, owner}

  @impl true
  def handle_cast({:send, text}, owner), do: {:reply, {:text, text}, owner}

  @impl true
  def handle_disconnect(_reason, owner) do
    send(owner, :closed)
    {:ok, owner}
  end

  # The requests

  defp get(address, cookies), do: request(:get, address, cookies, [])

  defp request(method, address, cookies, options) do
    [
      method: method,
      url: address,
      redirect: false,
      retry: false,
      headers: [{"cookie", header(cookies)}, {"origin", @address}],
      connect_options: [transport_opts: [cacertfile: @authority]]
    ]
    |> Keyword.merge(options)
    |> Req.request!()
  end

  defp cookies(cookies, answer) do
    for line <- answer.headers["set-cookie"] || [], reduce: cookies do
      cookies ->
        [name, value] = line |> String.split(";") |> hd() |> String.split("=", parts: 2)
        if value == "", do: Map.delete(cookies, name), else: Map.put(cookies, name, value)
    end
  end

  defp header(cookies), do: Enum.map_join(cookies, "; ", fn {name, value} -> "#{name}=#{value}" end)
  defp saved, do: "/tmp/cookies" |> File.read!() |> :erlang.binary_to_term()

  defp authority do
    [{:Certificate, authority, :not_encrypted}] = :public_key.pem_decode(File.read!(@authority))
    authority
  end
end

{:ok, _} = Application.ensure_all_started([:req, :websockex, :jason])
Proof.Client.run(System.argv())
IO.puts("good")
