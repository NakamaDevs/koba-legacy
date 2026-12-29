# Independent acceptance of the issues in QA

Date: 2026-12-29. Input: the integrated candidate `wave2`. The tester changed no program file.
All data is synthetic. No real Rex, Koba, tracker or home folder was in use.
The tests are in `test/koba_web/s119_acceptance_test.exs`.

| Criterion | How it was tested | Result | Limit |
|---|---|---|---|
| #121, K57-AC2: a computer that is only in the inventory stays read-only | A connected computer with a new read and Rex has the best status, `Inventory only`. The test starts a run with its name and with its ID. Then it adds a folder for this name in Agents. | Pass. Each start is refused. There is no run, and Rex gets no command. | The workspace has a registry. Without a registry, a folder in Agents permits a named server, as before. |
| #121, K76-AC4: the check runs again before dispatch | The test holds the work server after the start is accepted. It removes `work` from the policy, then releases the server. | Pass. The run fails with the scope message. Rex gets no command to start a session. | The false Rex and one run without steps. A change after the last check and before the Rex command was not tested. |
| #123, K58-AC2: the same preview two times | The test sends the form two times, the second time with spaces around the name. | Pass. The two results are the same. The registry file does not change. | One browser page. No test of two pages at the same time. |
| #123, K58-AC3: a request for another workspace | The test sends a save with the ID of a workspace on another node, with mixed IDs and versions, and with an unknown ID. | Pass. Each save gives an error. The registry file does not change. | The preview form has no workspace field, so the test uses the save of the same page. |
| #124, K56-AC1 and K56-AC3: an omitted count is not zero | A false release omits a count, gives `null`, or gives no output. The check uses a temporary folder and a free port. | Pass for `local:check`. A missing Rex count is `unknown`. A missing headless count stops the check. | A false release, not an old real build. |
| #124, K56-AC3: a silent release | A false server accepts the connection and sends nothing. | Pass. The check stops after its time limit and shows no count. | One time limit of 5 seconds. |
| #124, `local:back` with an omitted headless count | A copy of the K51-AC7 test removes `flow` from the answer of the version before. | **Defect.** The way back continues and restores the database. It reads the omitted count as zero. | The test is not in the commit, because it fails. No known release omits this count. |
| #138, K63-AC1: a proxied request and server mode | Six proxy headers, a false host name, and server mode with the opt-in on. | Pass. The tool stays closed. | The header `Via` alone does not close the tool. A proxy that adds no known header and uses a local host name looks like a direct request. |
| #138, K63-AC1: a foreign origin | A script calls the access check and then the Tidewave 0.9.2 plug, in the order of the endpoint. | Pass. `GET /mcp`, `POST /mcp` and `GET /ws` give 403. A direct request reaches the plug. | No running development server and no browser. The source of Tidewave lets each origin read `/config`: the project name, port and versions. |
| #147, K67-AC1: the size of `AGENTS.md` | Count the bytes. | Pass. 7,476 bytes of 32,768. It was 26,351 bytes. | The instructions of a parent folder are not in this count. |
| #147, K67-AC2: each extracted rule is still there | Compare the generated block with the block in `AGENTS.md` before the change. Compare each other line with the two files. | Pass. The two blocks are the same: 19,568 bytes and 65 list items. No other line is missing. | The test in the repository checks only the sections and that each one has a rule. |
