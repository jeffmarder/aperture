# CLAUDE.md — Aperture

Aperture lets an AI agent operate a web application through a fixed set of named actions and nothing
else. A trusted broker holds the browser. The agent gets a read-only view of the page and, as MCP
tools, only the actions a **map** of that application allows in the page's current state. An action
that is not in the map is not blocked: it does not exist. It is meant to stand alone and may be
published, so write everything here for publication.

**Status: founding.** Nothing is built except a spike (`spikes/stack3`) that proved the stack.
What is decided and what is proven: [`docs/design.md`](docs/design.md). Where the ideas and the code
come from: [`docs/lineage.md`](docs/lineage.md).

## The parts (planned)

- **Brain** (Elixir/OTP): one supervised process per browser session. It recognises the page state,
  decides which actions exist, checks every call, waits for a person on commit actions, writes the
  audit log, and serves MCP. It also starts and contains the agent.
- **Hand** (Node, Playwright): a child process of the brain that performs one resolved command at a
  time. It holds no policy and is never reachable by the agent.
- **Maps** (YAML or JSON, validated): one per application surface. States, the actions each state
  exposes, how each action finds its element, and which actions are commits.
- **Contained agent**: unmodified Claude Code, headless, in a container whose only tool is Aperture's
  MCP server and whose only way out is an allowlisting egress proxy. Any other MCP client can be the
  agent instead.

## Commands

`direnv allow` once: `.envrc` keeps Hex and Mix state in `.local/`. The only runnable thing today:

```sh
cd spikes/stack3 && (cd hand && npm install) && mix deps.get
mix run --no-halt        # MCP server and the fixture shop on 127.0.0.1:4747
node test/wire.mjs       # the wire check, in another shell
mix test --no-start      # unit tests: map validator, checks, container argument guard
../../bin/build-images   # the contained agent's images (rootless podman)
mix run -e 'ApertureSpike.Demo.contained()'   # Claude Code in the container; needs .env
```

## Rules

- **Withhold, don't police.** The agent's surface never gains a general primitive: no click by
  coordinate or selector, no free navigation, no script evaluation, no keyboard. Not for debugging
  either. If a task needs something the map lacks, the map grows.
- **The brain decides, the hand acts.** No policy in the hand. The agent never holds a browser
  handle, a credential or a session cookie.
- **The map is the whole surface.** Every action in it is a tool on every page; the brain refuses
  one the current page does not expose. The map format never gains an escape hatch (a selector, a
  script, a free URL). A map that does not validate stops the brain.
- **Fail closed.** A page that matches no known state exposes nothing. An action whose element is
  missing or ambiguous is refused, never guessed.
- **Every attempt is recorded**, refused ones included, by the brain and not by the agent.
- **Commit actions wait for a person.** Anything that cannot be undone (place, pay, send, delete) is
  marked in the map and held for approval.
- **Never get around a site's own security.** A person clears MFA, CAPTCHAs and bot checks; Aperture
  keeps the resulting session.
- **Prism and Daedalus are references, never dependencies.** Copy from the sibling repositories
  `../prism` and `../daedalus` and edit here. Nothing in Aperture may need either to build, run or
  test, and neither is edited or run from here.
- **Every language earns its place.** Elixir for the brain, TypeScript or JavaScript only where
  Playwright or Claude Code requires it, Python only in the copied egress proxy. A new language needs
  its reason written down. If Elixir turns out to be the wrong choice, the fallback is Clojure with
  EDN maps.
- **Tests drive the fixture site in this repository.** A real third-party site is touched only when
  the maintainer asks, and nothing captured from one (names, ids, screenshots, sessions) is committed.
- **Browsers and containers:** the hand may run the host's Chrome headless. Containers are rootless
  podman.

## Docs

[`docs/design.md`](docs/design.md) is the design and its status. Session notes are in
`docs/private/` (gitignored): read `docs/private/handoff.md` first.
