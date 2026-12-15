# Aperture

Aperture lets an AI agent operate a web application through a fixed set of named actions, and
nothing else.

Most tools that let an agent use a browser hand it a general pointer (click here, type this, go
there) and then try to catch misuse. Aperture takes the pointer away. A trusted broker holds the
browser. The agent sees the page read-only and gets, as [MCP](https://modelcontextprotocol.io) tools,
only the actions that a **map** of the application allows in the page's current state: "open item",
"add to cart", "set quantity". An action that is not in the map is not blocked; there is nothing to
call. Actions that cannot be undone wait for a person, and every attempt is written to an audit log.

The cost of this is real: Aperture works only on applications someone has mapped.

> **Status (2026-12-15): early.** It drives four fixture sites in this repository through one
> browser session: maps in YAML, sign-in with a credential the agent never has, dismissal of
> banners and dialogs, approval of actions that cannot be undone, an audit log, and a page to watch
> it all on. It can run Claude Code as a contained agent. It has not been pointed at a real site.
> See [docs/design.md](docs/design.md).

## How it fits together

    agent (any MCP client, or the built-in contained Claude Code)
        |  MCP: a read-only view, and the actions this state allows
    broker (Elixir): sessions, the map, checks, approval, audit
        |  one resolved command at a time
    driver (Node + Playwright): the browser
        |
    the web application, unmodified

## Background

The idea is object-capability security applied to browser automation: withhold a capability instead
of policing its use. Aperture began as the operator subsystem of Prism, a private reporting
platform, and its contained agent comes from Daedalus. [docs/lineage.md](docs/lineage.md) has the
details and the related work.
