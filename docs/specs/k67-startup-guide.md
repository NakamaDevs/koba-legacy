# K67. Keep the startup guide short

Issue [#147](https://github.com/NakamaDevs/koba/issues/147). Target release `v0.32.0`.

## Goal

Leave room for workspace instructions. Keep all authority and safety rules visible at startup.

## Decisions and limits

Keep the repository contract and the short Phoenix guidance in `AGENTS.md`.
Move the generated usage rules as one block to `docs/phoenix-usage.md`.
Read the block before editing code or tests. When a generator replaces the rules, update that file.
Never commit a local agent configuration or an MCP connection link.
The workspace may change independently. The test limits this repository to 12 KiB.
This limit leaves 20 KiB in a 32 KiB budget.

## Criteria

```gherkin
Scenario: K67-AC1 An agent opens this repository
  Then the startup guide fits the repository budget
  And it contains the public input, authorization and delivery rules

Scenario: K67-AC2 An agent changes Phoenix code
  Then the guide links to the complete generated rules
  And the reference includes all sections and the generator markers

Scenario: K67-AC3 An agent changes a page
  Then the reference has the accessibility rules, outside the generated block
  And the startup guide names them
```
