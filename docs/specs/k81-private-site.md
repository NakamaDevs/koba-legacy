# K81. Keep the delivery site and its evidence private

Issue [#135](https://github.com/NakamaDevs/koba/issues/135). Target release `v0.32.0`.

## Goal

Use one private origin from a phone or a desktop. Keep development access on the local computer.

## Decisions

- Terminate HTTPS at a private gateway. Bind the host port to loopback or an explicit tailnet address.
  Deny direct clients on the home network. Keep a private service network between containers.
- Validate the configured host and the actual peer. Ignore client claims about identity or a forwarded address.
  Keep the existing application sign-in, device revocation and connector authentication.
- Apply the same rule to browser, WebSocket, file, status and API requests.
  Keep development tools off the deployed site. Mark a disconnected Work view as stale.
- Keep Rex sockets on each node. Guest machines receive no host or network identity.

## Phoenix access check

`config/runtime.exs` reads `KOBA_PRIVATE_SITE_PEERS` only with `KOBA_SERVER=true` in a production build.
It sets `:private_site_peers` in the `:koba` application to a list of approved IP address tuples.
Use the addresses that the socket sees. A missing or empty list denies all requests in server mode,
except the health check of the container. An IPv4 address also matches its IPv6 form, `::ffff:172.20.0.2`.
If a gateway ends HTTPS, it must check each client before it forwards the request.
Koba checks the gateway address in that case. A forwarded address or a login header grants no access.

The setting has exact IP addresses, with a comma between them. Koba does not start with a range, a name, a port,
an address for all computers (`0.0.0.0` or `::`), a group address or a malformed value. The error gives only the
name of the setting. Development and the local release do not read the setting.

`KobaWeb.Endpoint.call/2` does this check before Phoenix handles a socket or a file.

```elixir
def call(conn, options) do
  KobaWeb.PrivateAccess.call(conn, fn conn ->
    KobaWeb.Guard.call(conn, fn conn ->
      KobaWeb.ComputerAccess.call(conn, &super(&1, options))
    end)
  end)
end
```

**Health check.** The image asks `http://127.0.0.1:4000/health` in its own container. Koba permits `GET /health` from a
loopback address when the `Host` is not the name of the site. The answer is only `ok`. A gateway on loopback sends the
name of the site, so its address must be in the list. Another container is not on loopback, so it gets 403.

The owner still needs a current session. A connector still needs its own key or a code.
K64 keeps local evidence files off the server.

## Change an existing server

Do these steps before you deploy this version. Without them, each page, file and connector gets 403.
The container is still healthy, because its health check uses loopback.

1. Give the gateway a fixed address on the network that it shares with Koba. With Compose, use `ipv4_address`.
   An automatic address can change after a restart, and then Koba denies the gateway.
2. Set `KOBA_PRIVATE_SITE_PEERS` to this address, for example `KOBA_PRIVATE_SITE_PEERS=172.20.0.2`.
   With more than one gateway, write each address. Do not write the address of a phone or a desktop behind the gateway.
3. Add the setting to the environment of the service `app`, and deploy.
4. Open the site through the gateway. A 403 on each page shows that the address or the `Host` is wrong.
5. If a monitor asks `/health` from another container, send its request through the gateway.

## Limits

The list approves the gateway, and not a person. Each client of an approved gateway reaches the sign-in.
Tests use synthetic clients. They cannot prove the route, DNS, certificate, access grants or firewall on a real installation.
Track the actual installation checks in #113. Keep all deployment details on the private system.

## Criteria

```gherkin
Scenario: K81-AC1 Reject unsafe published addresses
  Given a public or LAN binding
  Then configuration validation rejects it before the service starts

Scenario: K81-AC2 Keep identity checks separate
  Given a request with a forged identity or a revoked device
  Then the client cannot read protected evidence or access the controls

Scenario: K81-AC4 The health check of the container
  Given an empty list of peers
  When a program in the container asks for /health on loopback
  Then the answer is only "ok"
  And each other address, and /health with the name of the site, gives 403

Scenario: K81-AC5 One computer
  Given development or the local release
  Then Koba does not read the list, and loopback works as before

Scenario: K81-AC3 Show a lost connection
  When the browser loses its connection
  Then Work clearly marks the saved results and does not claim a new success
```
