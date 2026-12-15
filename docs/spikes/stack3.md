# Spike: an Elixir broker with a Node driver ("stack 3")

> A record, 2026-12-15. The spike's code was promoted to the repository root afterwards and this
> file moved here from the spike's own directory, so the paths and module names below are the
> spike's (`ApertureSpike.*`, `hand/`), as they were at commit 614e248. The spike called the broker
> "the brain" and the driver "the hand".

Started as one question: can an Elixir MCP server expose a browser, driven through a Node/Playwright
child, as a fixed set of named actions, and does real Claude Code work with it? It has since grown
the contained agent and a map file. It is still a spike: one browser session, one fixture site.

## What is here

- `maps/fixture-shop.yaml`: the map. States, the actions each exposes, how each finds its element.
- `lib/aperture_spike/map_file.ex`: reads and checks a map. Strict; reports every error at once.
- `lib/aperture_spike/site_map.ex`: pure functions over a loaded map: which state a URL is, and
  whether a call may go ahead.
- `lib/aperture_spike/session.ex`: one browser session. Owns the hand on a Port, checks every call,
  writes the audit log.
- `lib/aperture_spike/mcp.ex`: the MCP server (`anubis_mcp`, Streamable HTTP).
- `lib/aperture_spike/worker.ex`: starts the contained agent (images in `images/` at the repository
  root) and serves it MCP on a Unix socket behind a bearer token.
- `lib/aperture_spike/fixture.ex`: a three-page shop to drive. Its "Place Order" button is not in the map.
- `hand/hand.mjs`: the hand. One JSON line in, one out, no policy. Uses the system Chrome, headless.

## Running it

Hex and rebar are kept inside the repository (`.envrc` at the root sets `MIX_HOME` and `HEX_HOME`;
`direnv allow` once).

    cd spikes/stack3 && (cd hand && npm install) && mix deps.get
    mix test --no-start        # unit tests: the map validator, the checks, the container guard
    mix run --no-halt          # serves 127.0.0.1:4747
    node test/wire.mjs         # in another shell: a plain HTTP client against the running server

The contained agent needs the images (`bin/build-images` at the repository root, rootless podman)
and a Claude credential in the root `.env` (`CLAUDE_CODE_OAUTH_TOKEN` or `ANTHROPIC_API_KEY`):

    mix run -e 'ApertureSpike.Demo.contained()'

`APERTURE_MAP` names another map file. A map that does not validate stops the application.

## The map format (first draft)

Drawn from one small fixture, so expect it to change. What it can say today:

- a state is recognised by the page's path, on the map's one origin;
- an action clicks exactly one element, found by role and accessible name (a fixed name, a pattern,
  or a string argument constrained by length, pattern or a list);
- `commit: true` marks an action that cannot be undone. It is always refused until approval exists.

What it cannot say, and real sites will need: typing into a field, an action made of several steps,
recognising a state by what is on the page, waiting for a page to settle.

## Results

Latest state of the code (2026-12-15):

- Unit tests: 22 of 22.
- Wire check: 11 of 11. Every mapped action is listed on every page; one the page does not expose is
  refused and audited, as is an argument the map does not allow; `place_order`, `click` and `goto`
  do not exist.
- Claude Code 2.1.347 (Haiku) in the container: 3 of 3 runs added the item in 4 or 5 turns. None
  could place the order. The egress log shows only `api.anthropic.com:443` allowed.
- A map with four mistakes stopped the application and listed all four.

Earlier, kept because the failures shaped the design:

- **Killing the hand:** the supervisor restarted the session with a new browser within five
  seconds and no Chrome process was left behind. The page state is lost (back to start).
- **A tool list that followed the page state** was the first design. Claude Code speaks MCP revision
  2026-07-28, where every request is its own short session, so the change notice first went to a
  session that had ended; a browser session therefore cannot be keyed by MCP session. Once
  delivered, the notice still reached the model about a step late:

  | Tool list | On the host | In the container |
  |---|---|---|
  | Follows the page state | 5 of 5, one with a detour | 2 of 6 |
  | Every mapped action always listed | not run | 5 of 5 |

  The model acted before the new tool arrived, went elsewhere, and found the tool gone. The
  state-following mode was removed. The samples are small and from one model.
- **YAML typing:** the parser follows YAML 1.2, so `no` stays a string; `true`, numbers and `~` do
  not, and the validator refuses them where a string is expected. Checked by test.
- `yaml_elixir` before 2.13.0 has an advisory (CVE-2026-140436, memory exhaustion through aliases).
  `mix hex.audit` is clean at 2.13.1.

## Not tested

More than one browser session, a human approval gate, Claude Code's streaming input mode, and any
real site. A call to a tool name that is not in the map is rejected by the MCP library before
Aperture's code runs, so it is not in the audit log.
