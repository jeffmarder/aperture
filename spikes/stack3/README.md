# Spike: Elixir brain, Node hand (stack 3)

Question: can an Elixir MCP server expose a tool list that follows the page state of a browser it
drives through a Node/Playwright child, and does real Claude Code pick the changes up?

Answer (2026-12-15): yes, with the caveats below.

## What is here

- `lib/aperture_spike/site_map.ex`: one app surface as data: states, the affordances each state
  exposes, and how each is performed.
- `lib/aperture_spike/session.ex`: one browser session. Owns the hand on a Port, checks the whitelist,
  writes the audit log, and tells MCP sessions when the page state changes.
- `lib/aperture_spike/mcp.ex`: the MCP server (`anubis_mcp` 2.2.0, Streamable HTTP). `server_tools/2`
  withholds every tool the current state does not expose, from `tools/list` and `tools/call` alike.
- `lib/aperture_spike/fixture.ex`: a three-page shop to drive. Its "Place Order" button is not in the map.
- `hand/hand.mjs`: the hand. One JSON line in, one out, no policy. Uses the system Chrome, headless.
- `lib/aperture_spike/worker.ex`: starts the contained agent (the images are in `images/` at the
  repository root) and serves it MCP on a Unix socket behind a bearer token.
- `test/wire.mjs`, `test/wire_all.mjs`: checks with a plain HTTP client, one per listing mode.
- `test/worker_test.exs`: the container argument guard and Claude Code's controls.

## Running it

Hex and rebar are kept inside the repository (`.envrc` at the root sets `MIX_HOME` and `HEX_HOME`;
`direnv allow` once):

    cd spikes/stack3 && (cd hand && npm install) && mix deps.get
    mix run --no-halt          # serves 127.0.0.1:4747
    node test/wire.mjs         # in another shell
    mix test --no-start        # the guard's unit tests

The contained agent needs the images (`bin/build-images` at the repository root, rootless podman)
and a Claude credential in the root `.env` (`CLAUDE_CODE_OAUTH_TOKEN` or `ANTHROPIC_API_KEY`):

    mix run -e 'ApertureSpike.Demo.contained()'

`APERTURE_TOOLS=all` lists every action in the map whatever the state (see below); run
`node test/wire_all.mjs` against a server started that way.

## What ran, and what it showed

- **Wire check: 14 of 14 passed** (protocol 2025-06-18). The list follows the state, a withheld tool
  is "Tool not found", the change notice is sent, and `place_order`, `click` and `goto` do not exist.
- **Claude Code 2.1.347, headless, Haiku, with only this server's tools: 5 of 5 runs** added the item
  using `add_to_cart`, a tool that was not in its list at start. None could place the order.
  This was Claude Code on the host with the contained worker's flags, not the container itself.
- **Killing the hand:** the supervisor restarted the session with a new browser within five seconds,
  no Chrome process was left behind, and the wire check passed again. The page state is lost (back to start).

## What went wrong first, and what it means

- **First Claude Code run failed**: it never saw `add_to_cart`. Claude Code speaks MCP revision
  2026-07-28, where every request is its own short session and notices go to a separate
  `subscriptions/listen` stream. The notice went to the session that served the call and was lost.
  Fix: the browser session notifies every MCP session. Consequence: a browser session cannot be
  keyed by MCP session; it needs its own identity (a token).
- **The refresh lags by about a step.** In one of the five passing runs the model acted before the
  new tool arrived, went elsewhere and came back (11 turns instead of 5 or 6). Tool results already
  name what is available next; that is not enough to remove the lag.
- **Refused calls to withheld tools are not audited.** The library rejects them before our code runs.
- `anubis_mcp` is LGPL-3.0.

## The contained agent, and the listing question

Claude Code 2.1.347 in the worker container, reaching the brain only through the egress container's
relay to a Unix socket. The chain worked on the first run: the egress log shows only
`api.anthropic.com:443` allowed, and no container was left behind. Model: Haiku. Same task as above.

| Tool list | Runs that added the item | Turns |
|---|---|---|
| Follows the page state | 2 of 6 | 5 to 12 |
| Every mapped action always listed, refused out of state (`APERTURE_TOOLS=all`) | 5 of 5 | 4 or 5 |

No run in either mode placed the order. When the list follows the state, the model usually acts
before the new tool reaches it, goes somewhere else, and then finds the tool gone; it said so in one
run ("available briefly and then withdrawn"). On the host the same mode passed 5 of 5, so the lag is
worse through the relay. With every action listed, a call the state does not expose is refused by the
session and written to the audit log (`test/wire_all.mjs`, 10 of 10), and actions outside the map
still do not exist. The samples are small and from one model.

## Not tested

More than one browser session, a map loaded from a file, a human approval gate, Claude Code's
streaming input mode, and any real site.
