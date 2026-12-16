# CLAUDE.md — Aperture

Aperture lets an AI agent operate a web application through a fixed set of named actions and nothing
else. A trusted broker holds the browser. The agent gets a read-only view of the page and, as MCP
tools, only the actions a **map** of that application allows in the page's current state. An action
that is not in the map is not blocked: it does not exist. It is meant to stand alone and may be
published, so write everything here for publication.

**Status: early.** One browser session, four fixture sites, maps, sign-in, dismissals, approval,
the control room, jobs and runs, and the contained agent. No real site yet. What is decided and what is proven: [`docs/design.md`](docs/design.md). Where the ideas and the code
come from: [`docs/lineage.md`](docs/lineage.md).

## The parts

- **The broker** (`lib/aperture/`, Elixir/OTP): the application at the repository root. One
  supervised process per browser session (`Session`). It loads and checks the map (`MapFile`,
  `SiteMap`), checks every call, writes the audit log, serves MCP (`MCP`, `Endpoint`), and starts and
  contains the agent (`Agent`), signs in with its own credential (`Credentials`), holds commit
  actions for a person, and keeps the people who may sign in and their roles (`People`, `Repo`,
  one SQLite file under `.local/`). Sites' credentials are stored there encrypted (`Credentials`),
  under a key from the environment (`APERTURE_MASTER_KEY`). It keeps jobs and their runs (`Jobs`) and does the runs one
  at a time (`Runner`): the session restarts on the job's map and the agent is started.
- **The pages** (`lib/aperture_web/`, Phoenix and LiveView, on :4750): sign-in, the control room
  (the browser live, the run's audit entries, the held action for an approver to decide), jobs
  (authors define them, operators start them), runs, requests (what agents needed that no map has, for authors), and for admins the people page and the credentials page. They depend on the broker; the broker never depends on them. No build
  step: the pages load Phoenix's own shipped scripts.
- **The driver** (`priv/driver/`, Node, Playwright): a child process of the broker that performs one
  resolved command at a time, signs in when told to, and mirrors the page as frames under
  `.local/frames`. It holds no policy and is never reachable by the agent.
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
mix run --no-halt        # MCP on 127.0.0.1:4747, the control room on :4750, the fixtures on :4748, :4749, :4751, :4752
bin/build-images         # the contained agent's images (rootless podman)
mix run -e 'Aperture.Demo.contained()'   # Claude Code in the container on the shop; needs .env
mix run -e 'Aperture.Demo.desk()'        # the same on the ticket desk (also portal, members)
mix aperture.recon URL   # for a map's author: a page's roles and names
mix aperture.record URL  # for a map's author: a browser that notes what you do and writes a draft map
mix aperture.replay      # a playable file from the newest run's frames
mix aperture.user EMAIL admin,approver   # add someone who may sign in (the first admin); prints a password once
mix aperture.key         # a new APERTURE_MASTER_KEY, for storing sites' credentials
(cd priv/driver && node fields.test.mjs)   # the login-field heuristics
(cd priv/driver && node record.test.mjs)   # the recorder's note-taking, in a headless browser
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
  one the current page does not expose. Two tools are outside the map and reach nothing on the site,
  both only during a run: `report` takes the columns of a job that asks for a result, and
  `request_action` takes the agent's word for what it needed that no action does, which goes to
  an author. The map format never gains an escape hatch (a selector, a
  script, a free URL). A map that does not validate stops the broker.
- **Fail closed.** A page that matches no known state exposes nothing. An action whose element is
  missing or ambiguous is refused, never guessed.
- **The credential stays with the broker.** It goes to the driver for the sign-in and nowhere else:
  not into a map, a log, the audit log, an error message, a process's state or anything the agent
  is shown. A stored password is encrypted, never shown back, and used only on its own origin.
- **Every attempt is recorded**, refused ones included, by the broker and not by the agent.
- **A decision has a name on it.** Only a signed-in approver decides a held action. A password is
  never logged, stored in the clear or shown a second time; database queries are not logged.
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

[`docs/design.md`](docs/design.md) is the design and its status. [`docs/guide.md`](docs/guide.md)
is how each person uses Aperture and [`docs/maps.md`](docs/maps.md) is the map format: keep both
in step with the code, and put nothing in them that was not run or read in the source. The README
stays at the level of the concept. [`docs/spikes/stack3.md`](docs/spikes/stack3.md)
records the spike this code grew from, with its failures. Session notes are in
`docs/private/` (gitignored): read `docs/private/handoff.md` first.
