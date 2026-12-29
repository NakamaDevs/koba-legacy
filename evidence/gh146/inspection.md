# K76 Rex inspection

Four tests passed with a synthetic Rex executable and a private test database. The initial two tests
failed before the inspection module existed. The tests cover a running pane, an ended pane, a missing
tab, an unknown response and a wrong scope. They check that no capture or send command ran.

```sh
KOBA_TEST_DATABASE=koba_test_rex_inspection ERL_FLAGS='+S 2:2 +SDcpu 2 +SDio 2' \
mise exec -- mix test test/koba/rex_inspection_test.exs
mise exec -- mix koba.rex_inspection --demo
```

The demo uses an in-memory adapter and contacts no Rex server. The library reads only tab IDs and the
pane process state. The caller must load the run and attempt from trusted ticket storage. It must
also authenticate the person and node before it exposes the result. The result says `verified: false`.
No terminal contents or input are exposed. No browser or real node was tested.

## Live terminal research

On 2026-12-29, [the `ghostty` Hex package](https://hex.pm/packages/ghostty) listed version 0.5.0.
Its [project documentation](https://github.com/dannote/ghostty_ex) describes a BEAM wrapper around
`libghostty-vt`, including NIFs, a LiveView renderer, PTY lifecycle and input handling. The
[upstream Ghostty project](https://github.com/ghostty-org/ghostty) describes `libghostty-vt` as an
embeddable terminal library. These are terminal rendering and interaction tools. They do not prove
a user's authorization, a ticket-to-session binding, or a trusted node identity. This increment adds
no dependency or terminal view. An interactive terminal needs a separate approved design and review.
