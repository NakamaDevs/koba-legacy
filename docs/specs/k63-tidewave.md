# K63. Inspect the preview with Tidewave

Issue [#138](https://github.com/NakamaDevs/koba/issues/138). Target release `v0.32.0`.

## Goal

Point at a control in Koba. Share the source location with a coding agent.
Use the same development instance for the IDE, the toolbar and MCP.

## Decisions and limits

- Add the Phoenix package to development builds only. Keep the HEEx source annotations.
- Use direct requests on loopback and explicit opt-in. Keep the Tidewave origin checks.
  A proxy, a tailnet device and a server session cannot use this tool.
- Run the example with a separate test database, sample issues and no background dispatch.
  Do not start an agent or change a real project in this example.
- Tidewave gives the connected client access to code, files, tools and the development database.
  A separate example database does not isolate the host. Use a trusted client.
  The toolbar uses the vendor client. IDE accounts and limits stay with the user.

## Criteria

```gherkin
Scenario: K63-AC1 Local development only
  Given the owner enabled Tidewave for development
  Then only a direct loopback request can use it
  And other builds exclude the package
  And no server or forwarded request can use the tool

Scenario: K63-AC2 Inspect an example
  Given a separate example database
  Then the IDE and the toolbar can open the development page
  And an MCP client can list tools and find the source of a page
  And the browser can read HEEx source locations
```

## Proof

Test the request boundary. Check the running IDE, browser and MCP on the same port.
Keep secrets, device paths and real work outside the evidence.
