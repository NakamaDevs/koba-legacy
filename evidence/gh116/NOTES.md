# Evidence for #116: "Done" does not start the panel again

`check.mjs` uses a real headless Chrome and a trial Koba with its own database, synthetic notifications, and one
synthetic computer. The changes come from the page, and from the server by `--rpc-eval`.

There is no test in `mix test` for this, because the suite has no browser. LiveView tests do not run the JavaScript.

Not checked: Safari and Firefox.

## Before the correction

The last line is a wrong expectation of the first form of the check: SaladUI turns Escape off for this question. Here
it passed only because the question had already closed by itself.

```text
pass  the panel opens with its animation  (overlay,content-panel)
pass  the panel is a dialog
pass  Done removes one row  (8 to 7)
FAIL  Done starts no animation  (overlay,content-panel)
pass  the scroll position stays  (60 to 60)
FAIL  after Done from the keyboard, the focus is on the next Done  (A)
FAIL  Done from the keyboard starts no animation
pass  the panel is still a dialog
pass  a new notification adds one row  (7 to 8)
FAIL  a new notification starts no animation
pass  Escape closes the panel
pass  a click outside closes the panel, also after Done
pass  the button Close closes the panel
pass  Start work shows the Rex server after a change
FAIL  Start work starts no animation  (content-panel,content-panel)
FAIL  Start work keeps the focus  (headless)
pass  Escape closes Start work
pass  Remove is closed at the start
pass  Remove opens
pass  the page of the computer changes
FAIL  Remove stays open
pass  Remove starts no animation  ()
pass  Escape closes Remove
```

## After the correction

```text
pass  the panel opens with its animation  (overlay,content-panel)
pass  the panel is a dialog
pass  Done removes one row  (8 to 7)
pass  Done starts no animation  ()
pass  the scroll position stays  (60 to 60)
pass  after Done from the keyboard, the focus is on the next Done  (panel-done-55)
pass  Done from the keyboard starts no animation
pass  the panel is still a dialog
pass  a new notification adds one row  (6 to 7)
pass  a new notification starts no animation
pass  Escape closes the panel
pass  a click outside closes the panel, also after Done
pass  the button Close closes the panel
pass  Start work shows the Rex server after a change
pass  Start work starts no animation  ()
pass  Start work keeps the focus  (rex)
pass  Escape closes Start work
pass  Remove is closed at the start
pass  Remove opens
pass  the page of the computer changes
pass  Remove stays open
pass  Remove starts no animation  ()
pass  Escape does not close Remove, as before
pass  Cancel closes Remove
```
