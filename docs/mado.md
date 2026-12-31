# The contract of Mado

Mado (窓, window) is the client of Koba. Koba decides what the screen shows, and the client draws it. This
file is all that the client must know. [K102](specs/k102-mado-a2ui.md) has the decisions.

## The address

| What | Address |
|---|---|
| The files of the web client | `/mado/` (the folder `priv/static/mado` of Koba) |
| The connection | `ws://HOST/mado/socket`, or `wss://` on a server |

The client is a page that Koba serves, so the address of the socket is the origin of the page with the path
`/mado/socket`. Koba refuses a connection with another `Origin` or without one (403). On a server, it also
asks for the session of the owner (401 without it). The client sends no key.

Koba sends a ping every 5 seconds. When the connection ends, connect again: Koba sends all surfaces again.

## The messages

Each frame is a JSON text. Koba sends a list of A2UI v1.0 messages:

```json
[{"version": "1.0", "createSurface": {"surfaceId": "tell", "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"}}]
```

| Message | When |
|---|---|
| `createSurface` | At the start for `tell` and `timeline`, and for `more` when the owner opens it |
| `updateComponents` | All components of one surface, when the surface changed. The root has the ID `root` |
| `updateDataModel` | The value of a text field: `/request/text`, `/talk/cID`, `/more/search`, `/form` |
| `deleteSurface` | For `more`, when the owner goes back |

The client sends the `action` of a button, as `a2ui_core` writes it:

```json
{"messages": [{"version": "1.0", "action": {"name": "do", "surfaceId": "tell", "context": {"conversation": 12}}}]}
```

A value `{"@path": "/request/text"}` in the context of a button is a binding. The client sends the value of
that path of the data model of the surface. An ID of a component has only letters, digits, and `_`.

## The surfaces

| Surface | Place | Content |
|---|---|---|
| `tell` | Left on a wide screen, first on a narrow one | The field "What do you want done?", and the conversations |
| `timeline` | Right on a wide screen | What occurred, the newest first, with the questions that wait |
| `more` | Over the two regions while it exists | All actions and pages, the form of an action, the data of a page |

## The catalog

From the basic catalog of A2UI v1.0: `Column`, `Row`, `Card`, `Button`, `TextField`, `Divider`. Koba does
not send `Text`, because it reads Markdown.

From the own catalog `https://koba.invalid/catalogs/simple/v1/catalog.json` (a component names it in
`@catalogId`):

| Component | Properties |
|---|---|
| `PlainText` | `text`; `tone`: `heading`, `title`, `body`, `muted`, `notice`, `inherit`; `weight` (in a `Row`) |
| `StepProgress` | `step`, `total`, `label`, `state` |

Each text of a ticket, an agent, a notification, or a model is the `text` of a `PlainText`. Draw it as
characters only: no Markdown, no link, no HTML. The label of a button is a `PlainText` with the tone `inherit`.

`TextField` has `label`, `value` (a binding), `variant` (`shortText` or `longText`), and at times `placeholder`.
`Button` has `child`, `action.event`, and at times `variant` (`primary` or `borderless`).

## The actions

The client sends them as they are in the button. It builds none itself. Koba checks each name and each value.

| Name | Surface | Context | Effect |
|---|---|---|---|
| `request` | `tell` | `text`, and `conversation` for more words | A new conversation, or more words in one. Koba proposes |
| `do` | `tell` | `conversation` | Runs the proposal of the conversation |
| `change` | `tell` | `conversation` | Opens the form of the proposal in `more` |
| `choose` | `tell` | `conversation`, `index` | Selects one of the candidates |
| `answer` | `tell`, `timeline` | `question`, `answer` | Answers a question of an agent |
| `open_talk`, `hide_talk`, `close_talk` | `tell`, `timeline` | `conversation` | Shows, hides, or ends a conversation |
| `more_timeline` | `timeline` | | 50 more entries |
| `more`, `home` | `tell`, `more` | | Opens and closes `more` |
| `search` | `more` | `text` | Makes the lists short |
| `open_action`, `open_page` | `more` | `name` | The form of an action, or the data of a page |
| `run_action` | `more` | `name`, `conversation`, and `f_FIELD` for each field | Runs an action of Koba |
| `read_page` | `more` | `name`, and `f_FIELD` or `next` | Reads a page, or its next items |
| `more_back`, `more_items` | `more` | | Back to the lists, or longer lists |

While Koba works on a press, `tell` has a `PlainText` with the tone `notice`. Another press waits for the result.
