# K57. Compare clones across computers and roots

Issue [#121](https://github.com/NakamaDevs/koba/issues/121). Target release `v0.32.0`. This extends [K34](k34-many-computers.md).

## Goal and limits

An owner can find copies of the same repository on the Computers page.
Use the last inventory, the connection list and the time of the full read.
The first part of the connector folder names the root. The computer ID and full folder identify one clone.
A root filter does not grant access. A workspace can later include several roots under #122.
A full read normally comes every five minutes. After two intervals, flag its age.
Only show reported state. Never send commands, select a default target or assume that a connector supports dispatch.
Use the same projection for local Koba and the server. Keep the API read-only.

## Criteria

```gherkin
Scenario: K57-AC1 Names repeat
  Given two computers and two roots with copies of one repository
  Then the list preserves each copy and marks the ambiguity
  And the owner can filter by root and repository
  And an unknown repository never matches a known one

Scenario: K57-AC2 A computer disconnects
  Then the list keeps its last read and shows that the computer is offline
  And a reconnect changes the connection state without another clone
  And an old read or missing Rex is visible
  And no row offers to start a step

Scenario: K57-AC3 The list has no match
  Then the page explains the empty result and can clear its filters
  And the read API gives the same facts without keys or absolute paths
```

## Proof

Test the inventory projection, `KobaWeb.ComputersLive` and `Koba.Api.Pages.Places.computers/1`.
Use synthetic connectors. Check the responsive layout in a browser.
