# CLAUDE.md — Aperture

Aperture lets an AI agent operate a web application through a fixed set of named actions and nothing
else. A trusted broker holds the browser. The agent gets a read-only view of the page and, as MCP
tools, only the actions a **map** of that application allows in the page's current state. An action
that is not in the map is not blocked: it does not exist. It is meant to stand alone and may be
published, so write everything here for publication.

**Status: early.** One browser session, three fixture sites, a small map format, and the
contained agent. What is decided and what is proven: [`docs/design.md`](docs/design.md). Where the ideas and the code
come from: [`docs/lineage.md`](docs/lineage.md).

## The parts

- **The broker** (`lib/aperture/`, Elixir/OTP): the application at the repository root. One
  supervised process per browser session (`Session`). It loads and checks the map (`MapFile`,
  `SiteMap`), checks every call, writes the audit log, serves MCP (`MCP`, `Endpoint`), and starts and
  contains the agent (`Agent`), and holds commit actions for a person (`Approvals`, a local page on
  :4750 whose address the broker logs). Planned: login custody.
- **The driver** (`priv/driver/`, Node, Playwright): a child process of the broker that performs one
  resolved command at a time. It holds no policy and is never reachable by the agent.
- **Maps** (YAML, validated): one per application surface. States, the actions each state exposes,
  how each action finds its element, and which actions are commits.
- **The contained agent** (`images/`): unmodified Claude Code, headless, in a container whose only
  tool is Aperture's MCP server and whose only way out is an allowlisting egress proxy. Any other MCP
  client can be the agent instead.
- **The fixtures** (`test/support/`): a three-page shop, a single-page ticket desk and a portal
  with a cookie banner and dialogs, their maps, and a demo. Compiled and started in dev and test only; `lib/` never names them.

## Commands

`direnv allow` once: `.envrc` keeps Hex and Mix state in `.local/`. An agent's shell must set
`MIX_HOME` and `HEX_HOME` itself.

```sh
mix deps.get && (cd priv/driver && npm install)
mix test                 # unit tests; no application, no browser
mix test --include integration   # also drives the fixtures over MCP with a real browser
mix run --no-halt        # MCP on 127.0.0.1:4747, the fixtures on :4748, :4749 and :4751
bin/build-images         # the contained agent's images (rootless podman)
mix run -e 'Aperture.Demo.contained()'   # Claude Code in the container on the shop; needs .env
mix run -e 'Aperture.Demo.desk()'        # the same on the ticket desk
MIX_ENV=prod mix compile --warnings-as-errors   # catches lib/ depending on test/support
mix hex.audit
```

Don't leave `mix run --no-halt` running: stop what you start.

## Rules

- **Withhold, don't police.** The agent's surface never gains a general primitive: no click by
  coordinate or selector, no free navigation, no script evaluation, no keyboard. Not for debugging
  either. If a task needs something the map lacks, the map grows.
- **The broker decides, the driver acts.** No policy in the driver. The agent never holds a browser
  handle, a credential or a session cookie.
- **The map is the whole surface.** Every action in it is a tool on every page; the broker refuses
  one the current page does not expose. The map format never gains an escape hatch (a selector, a
  script, a free URL). A map that does not validate stops the broker.
- **Fail closed.** A page that matches no known state exposes nothing. An action whose element is
  missing or ambiguous is refused, never guessed.
- **Every attempt is recorded**, refused ones included, by the broker and not by the agent.
- **Commit actions wait for a person.** Anything that cannot be undone (place, pay, send, delete) is
  marked in the map and held for approval.
- **Never get around a site's own security.** A person clears MFA, CAPTCHAs and bot checks; Aperture
  keeps the resulting session.
- **Prism and Daedalus are references, never dependencies.** Copy from the sibling repositories
  `../prism` and `../daedalus` and edit here. Nothing in Aperture may need either to build, run or
  test, and neither is edited or run from here.
- **Every language earns its place.** Elixir for the broker, TypeScript or JavaScript only where
  Playwright or Claude Code requires it, Python only in the copied egress proxy. A new language needs
  its reason written down. If Elixir turns out to be the wrong choice, the fallback is Clojure with
  EDN maps.
- **Tests drive the fixture site in this repository.** A real third-party site is touched only when
  the maintainer asks, and nothing captured from one (names, ids, screenshots, sessions) is committed.
- **Browsers and containers:** the driver may run the host's Chrome headless. Containers are rootless
  podman.

## Docs

[`docs/design.md`](docs/design.md) is the design and its status. [`docs/spikes/stack3.md`](docs/spikes/stack3.md)
records the spike this code grew from, with its failures. Session notes are in
`docs/private/` (gitignored): read `docs/private/handoff.md` first.
