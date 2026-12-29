# K54: the queue of tickets

- `mix test test/koba/queue_test.exs` has one or more tests for each criterion from K54-AC1 to AC10, with a false `claude`.
- `test/koba_web/live/agents_live_test.exs` has K54-AC11.
- `test/koba/api_places_test.exs` has K54-AC12: MCP gives the same lines and texts as the page.
- `agents-1280.png` and `agents-375.png` show synthetic tickets on the page Agents. The page Agents and the page Tickets
  have no horizontal scroll at 375 pixels, measured in a frame of this width in Chrome.
- In Chrome, with only the keyboard: "down" two times, "Next", and "remove". The focus stayed on the button of the same
  ticket after each move, and went to the state of the queue after the removal.

Not proven: a real ticket with the real Claude, because only the owner starts one.
