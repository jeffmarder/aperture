# Aperture

**Put a pane of glass between an AI agent and a web application.** The agent sees the whole page
through it. It can touch only the controls you have brought to its side.

Aperture lets an agent do real work in a web application that was built for people (enter data,
reorder supplies, file a ticket, update an account) without handing it the mouse and keyboard. The
application is not modified, and needs no API.

> **Status (2026-12-16): early and experimental.** A working proof of concept by one author. The
> whole chain runs end to end, with a real browser and a real agent, against four practice sites
> in this repository. It has not yet been pointed at a real third-party site.
> [What works today](#what-works-today) is specific about both.

## The problem

Most tools that let an agent use a browser give it a general pointer: click here, type this, go
there. The agent can then do anything a person at that screen could do, including the wrong thing.
It can misread the task, or the page can contain text written to mislead it. The usual answer is
to watch the agent and try to catch bad actions as they happen, which is a matter of probability.

## The idea

Aperture does not police the pointer. It takes the pointer away.

A trusted **broker** holds the browser. The agent gets two things from it, over the
[Model Context Protocol](https://modelcontextprotocol.io):

- **A read-only view of the page**, so it can understand what is in front of it.
- **A short list of named actions**, such as `open_ticket`, `set_due_date` or `add_to_cart`. Each
  one is performed by the broker, on one specific control, with the agent's values checked first.

The list comes from a **map** of the application: a small file, written once by a person, that
says which pages exist, which controls on them an agent may use, and what values are acceptable.
Anything not in the map is not forbidden. It simply is not there: the agent has no way to click
by position, type freely, follow an arbitrary link or run a script.

This is [object-capability security](docs/lineage.md#related-work) applied to a browser: authority
that was never handed over cannot be misused, whoever is giving the instructions.

## What that buys you

- **A small blast radius.** The most an agent can do is the most the map allows. If it misreads
  the task, or a page tries to talk it into something, it can only move among actions you already
  chose to offer.
- **Narrow access to a broad application.** An agent can reorder stock without being able to
  reach billing, or update a mailing address without being able to change a password, even though
  the account it works in can do all of those.
- **The task done the same way each time.** The agent chooses which action to take; trusted code
  performs it, on the one control the map names, with the agent's values checked against the
  map's limits first.
- **A person decides what cannot be undone.** Actions marked as commits (place, pay, send, delete)
  are held until someone approves them, looking at the page as the agent left it.
- **The agent never holds the keys.** The broker signs in with its own credential. The agent
  never sees the login form, the password or the session cookie.
- **A complete record.** Every attempt is written down by the broker, including the ones it
  refused. The record does not depend on the agent's account of itself.
- **Any agent.** The agent is whatever speaks MCP. Aperture can also run Claude Code for you in a
  locked-down container whose only tool is Aperture and whose only way out to the network is an
  allowlist.

## What you could use it for

These are the uses it is designed for. None has been run against a real site yet.

- **Data entry** into a system that has no API: an agent that can create records and nothing else.
- **Ordering from a supplier's site:** search, fill a cart and stop, with the order itself held
  for a person.
- **Routine account changes** in a customer portal, with no path to the security settings.
- **Reading across portals:** collect invoices or statuses from sites that offer no export.
- **Support and back-office tasks** in an internal tool, where the agent can triage and annotate
  but not delete.

## What a map looks like

From the map of the practice ticket desk in this repository, abridged:

```yaml
states:
  ticket:
    url: ^/desk$
    has: [{role: heading, name_matches: '^Ticket #\d+$'}]
    actions: [back_to_tickets, set_due_date, delete_ticket]

actions:
  set_due_date:
    description: Set this ticket's due date, written as YYYY-MM-DD.
    params:
      due: {type: date, min: 2027-01-01, max: 2028-06-30}
    steps:
      - fill: {role: textbox, name: Due date, value: {param: due}}
      - click: {role: button, name: Save due date}
    leads_to: [ticket]
  delete_ticket:
    description: Delete this ticket. This cannot be undone.
    commit: true
    click: {role: button, name: Delete ticket}
```

Controls are named the way a person would name them, by role and label, not by position or CSS
selector. Exactly one control must match, or the action is refused: Aperture never guesses. A page
the map does not recognise offers no actions at all. The format has no escape hatch (no selector,
no script, no free address), and a map that does not validate stops the broker from starting.

## The cost

Aperture works only on applications someone has mapped, and a map needs upkeep when the
application changes. That is the trade: effort up front, in exchange for knowing what the agent
can do. Maps are written by hand today; recording one by demonstration is planned.

It also does not limit what the agent can **read**. The agent sees whatever the signed-in session
can see. Hiding parts of the page from it is designed for and not built.

## What works today

There are four practice sites: a shop, a single-page ticket desk, a portal with a cookie banner
and dialogs, and a members' area behind a login. Everything in this list but the last item runs in
the test suite, with a real browser; the last was run by hand.

- Maps in YAML with a strict validator. Pages recognised by address and content. Actions that
  click, type, choose from a dropdown, enter dates (native date fields, typed formats, and
  calendars the page draws), and work inside iframes.
- Every mapped action offered as an MCP tool, refused with a reason when the current page does not
  allow it, and checked against the map's limits before the browser is touched.
- Sign-in by the broker, in a separate browser context, with a credential the agent never has.
- Cookie banners and dialogs dismissed by the broker, as the map lists them.
- Commit actions held for a person, approved or refused in a **control room** that also shows the
  browser live and the audit entries as they happen.
- People who sign in, with roles: an approver decides held actions and is named in the audit log,
  an admin manages who has access.
- **Jobs.** An author writes a job: a map, instructions for the agent, and the fields to fill in.
  An operator starts it from a page, and watches the run: the browser live, each call, the action
  waiting for approval, and the agent's answer at the end. Runs go one at a time.
- **Results.** A job can name the columns of a result. The agent reports them through one tool
  that takes those columns and nothing else, and the broker writes the run out as CSV. The agent
  never writes a file.
- **Requests.** When a task needs something no action does, the agent says so through one tool,
  and carries on with what it can do. The run ends as "needs action", and what it asked for is
  on a page for whoever writes the map: add the action, or decide it should not exist.
- **Lists.** An operator can upload a CSV file to start a job once for each row, and download the
  list again with what each row found and how it ended.
- An audit log of every attempt, a recording of each run, and a tool that lists a page's controls
  for whoever is writing a map.
- Claude Code, unmodified, running in a container with only Aperture's tools, has completed a task
  on each of the four practice sites.

Not done yet:

- **No real site.** Everything above is against sites written for the purpose. Real applications
  will have controls the format cannot describe yet.
- **One browser session at a time** and one credential, so runs queue.
- **Sites that need a person to sign in** (multi-factor, CAPTCHAs). The intent is that a person
  clears those and the broker keeps the session. Aperture will not try to get around a site's own
  security.
- **File uploads.**
- **Recording a map** is at a first version: `mix aperture.record URL` opens a browser, notes
  what the author clicks, types into and chooses from, and writes a draft map. The draft is for
  a person to finish. There is no page for it yet, and nothing checks a map against a site that
  has since changed.

[docs/design.md](docs/design.md) has the design, what was measured, and what failed along the way.

## How it fits together

    agent (any MCP client, or Claude Code in Aperture's container)
        |  MCP: a read-only view of the page, and the map's actions
    broker (Elixir/OTP): the map, the checks, sign-in, approval, the audit log
        |  one resolved command at a time
    driver (Node + Playwright): the browser
        |
    the web application, unmodified

## Try it

You need Elixir 1.19, Node, and Chrome (set `APERTURE_CHROME` if it is not at
`/usr/bin/google-chrome-stable`).

```sh
mix deps.get && (cd priv/driver && npm install)
mix test --include integration    # drives the practice sites through MCP with a real browser
mix aperture.user you@example.com admin,approver   # someone to sign in as; prints a password once
mix run --no-halt                 # the broker on the practice shop; sign in at http://127.0.0.1:4750

mix aperture.user you@example.com admin,approver,author,operator   # to define and start jobs too
```

With the broker running, point any MCP client at `http://127.0.0.1:4747/mcp`.

To watch Claude Code do a task in the container, you also need rootless podman and a Claude
credential in `.env` (`CLAUDE_CODE_OAUTH_TOKEN` or `ANTHROPIC_API_KEY`):

```sh
bin/build-images
mix run -e 'Aperture.Demo.desk()'   # creates a ticket, then asks to delete it: you approve or refuse at :4750
```

## Licence

Copyright (C) 2026 Jeff Marder.

Aperture is free software under the [GNU Affero General Public License, version 3](LICENSE). You
may use, change and share it. If you distribute a changed version, or let others use one over a
network, you must offer them its source under the same licence. It comes with no warranty.

## Background

Aperture is one arrangement of existing ideas: object-capability security, accessibility-tree
addressing as used by Playwright and Testing Library, and the Model Context Protocol. It began as
part of Prism, a private project by the same author, and its contained agent comes from another,
Daedalus. [docs/lineage.md](docs/lineage.md) says what came from where and lists the related work,
including the browser agents and automation tools that take the other approach.
