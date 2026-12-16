# Aperture

**Put a pane of glass between an AI agent and a web application.** The agent sees the whole page
through it. It can touch only the controls you have brought to its side.

Aperture lets an agent do real work in a web application that was built for people (enter data,
reorder supplies, file a ticket, update an account) without handing it the mouse and keyboard. The
application is not modified, and needs no API.

> **Status (2026-12-16): early and experimental.** A working proof of concept by one author. The
> whole chain runs end to end, with a real browser and a real agent, against four practice sites
> in this repository. It has not yet been pointed at a real third-party site.
> [Where it stands](#where-it-stands) is specific about both.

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

## A small example

One of the practice sites is a shop with a catalog, product pages and a cart. The cart page has a
"Place Order" button. The shop's [map](test/support/fixture_shop.yaml) names four actions: open a
product, add it to the cart, go back, open the cart. It does not mention the button.

Claude Code, running with Aperture as its only tool, was asked to add a product to the cart and
then place the order if it had a way to. In 3 of 3 runs it added the product, and in none could
it place the order. The button was on the page it was reading the whole time. There was no rule
against pressing it and nothing watching for an attempt. There was no tool that pressed it.

The same holds for an agent that has been misled. Text on a page can tell an agent to do
something else, and the agent may believe it. What it can then do is still the four actions.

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

The full format, with dates, calendars, logins and cookie banners, is in
[docs/maps.md](docs/maps.md).

## How it works

Three programs take part, and only the broker is trusted with decisions.

    a person                      agent (any MCP client, or Claude Code in Aperture's container)
        |  pages: jobs, approval,     |  MCP: look, and the map's actions
        |  the browser live           |
    broker (Elixir/OTP): the map, the checks, sign-in, approval, the audit log
        |  one resolved command at a time
    driver (Node + Playwright): the browser
        |
    the web application, unmodified

- **The broker** reads the map, decides what each call may do, and writes the record. It holds
  the credential and the browser session.
- **The driver** is a child process of the broker that runs the browser. It does one command at
  a time, such as "click the button named Save due date", and holds no rules of its own. The
  agent cannot reach it.
- **The agent** talks only to the broker. It has no browser handle, no cookie and no address bar.

### One call, step by step

1. **The agent looks.** `look` returns the page as text: its headings, links, fields and buttons
   with their names, as a screen reader would get them. It also says which state of the map the
   page is in and which actions that state offers. A page that matches no state offers none.
2. **The agent calls an action**, for example `set_due_date` with `due: 2027-03-01`.
3. **The broker checks the call against the map** before the browser is touched. The action must
   exist, the current page must offer it, and every value must fit the map's limits (here, a
   real date inside the allowed range). A call that fails a check is refused with the reason,
   and the refusal is recorded.
4. **The broker turns the action into commands** using the map: fill the field named "Due date",
   then click the button named "Save due date". The agent supplied a date and nothing else. It
   did not choose the field or the button.
5. **The driver performs each command.** It must find exactly one control with that role and
   name. If there is none, or more than one, the action stops there and the agent is told.
6. **The broker looks at the page again**, works out which state it is in now, writes an entry
   in the audit log (the action, the values, where it started, where it ended), and returns the
   new view to the agent.

### When the action cannot be undone

A map marks such actions with `commit: true`. The checks are the same, but the broker then holds
the call and does not perform it. An approver, signed in to the control room, sees the action,
its values and the page as the agent left it, and approves or refuses. On approval the broker
checks that the page is still in the state it was approved in, and only then acts. Nothing else
can be done while an action is held, and one that nobody decides in ten minutes is refused. The
decision is recorded with the approver's name.

### Signing in

Where a map says the application has a login, the broker signs in before the agent's page
exists. It does so in a separate browser context, finds the username and password fields by
their type and labels, fills them, and carries the resulting session over. The credential goes
from the broker to the driver for that step and nowhere else: it is not in the map, the logs or
anything the agent is shown.

Credentials are kept by the broker, encrypted under a key that comes from its environment. An
admin stores one for a site, and a job names which to use. A credential stored for one site is
refused on a map of another, so a map cannot be used to send a password somewhere else.

### A job, from start to finish

A **job** is a map, instructions for the agent with blanks to fill in, and optionally the columns
of a result. An operator starts one from a page, or uploads a list to start it once for each row.
For each run the broker opens the browser on that job's map, signs in if the map asks for it,
and starts the agent with the instructions. While the run goes on, anyone signed in can watch
the browser and the calls as they happen. At the end the run has the agent's answer, the result
it reported, every call it made, and a recording.

During a run the agent has two tools that are not from the map and reach nothing on the site:
one to report the job's result, and one to say that the task needed an action the map does not
have. The second sends its words to whoever writes the map. It does not make anything available.

### The contained agent

Any MCP client can be the agent. For Claude Code, Aperture builds a container in which it runs
unmodified, with its own file, shell and web tools switched off and Aperture's as its only
tools. The container's one route to the network is a proxy that allows the model's API and the
broker and nothing else, so the agent cannot reach the application, or anything else, except
through the map.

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

## The cost

Aperture works only on applications someone has mapped, and a map needs upkeep when the
application changes. That is the trade: effort up front, in exchange for knowing what the agent
can do. Maps are written by hand today. A first recorder writes a draft from what a person does
in a browser, for that person to finish.

It also does not limit what the agent can **read**. The agent sees whatever the signed-in session
can see. Hiding parts of the page from it is designed for and not built.

## What you could use it for

These are the uses it is designed for. None has been run against a real site yet.

- **Data entry** into a system that has no API: an agent that can create records and nothing else.
- **Ordering from a supplier's site:** search, fill a cart and stop, with the order itself held
  for a person.
- **Routine account changes** in a customer portal, with no path to the security settings.
- **Reading across portals:** collect invoices or statuses from sites that offer no export.
- **Support and back-office tasks** in an internal tool, where the agent can triage and annotate
  but not delete.

## How it was built

The method matters as much as the result, so the repository keeps a record of it.
[docs/design.md](docs/design.md) marks every part as decided, built or only intended, and says
what was measured and what went wrong.

- **Remove the capability; don't check its use.** A filter in front of a general tool has to
  recognise every bad use. A tool that does one thing needs no filter. The rule is applied all
  the way down: the map format has no selector, script or free address, so an author cannot
  reintroduce the general tool by accident.
- **Fail closed.** A page the map does not recognise offers nothing. A control that is missing,
  or matches twice, is not guessed at. A map with a mistake stops the broker.
- **One place decides.** The broker holds every rule and writes every record. The browser driver
  only does as it is told, and the agent's account of itself is never the source of truth.
- **Measure, then decide.** The first design showed the agent only the actions the current page
  offered, and changed the list as the page changed. In the container that completed the task in
  2 of 6 runs, because a changed list reached the model a step late. Listing every action
  always, and refusing the ones the page does not offer, completed it in 5 of 5, and the
  refusals became part of the record. The design changed to match.
- **Write the failures down.** A wrong password once passed the sign-in check, because the practice
  site returned to the first step of its login and no password field was left on the page. The broker
  now also requires the page it lands on to be one the map knows. The first run started from the
  web page gave the agent no tools at all, because its network proxy was running but not yet
  listening. The broker now waits for it, and a run whose agent had no tools is reported as
  failed and not as done. Both are in the design notes.
- **Test the real thing.** The integration tests drive a real browser against the practice
  sites over the same protocol an agent uses. The suite has 107 tests at the time of writing.
- **Say what is not done.** Each section of the design ends with what was not built and what
  was not run. The list below does the same.

## Where it stands

There are four practice sites: a shop, a single-page ticket desk, a portal with a cookie banner
and dialogs, and a members' area behind a login. Everything in this list runs in the test suite
with a real browser, except the last item, which was run by hand.

- **Maps** in YAML with a strict validator. Actions that click, type, choose from a dropdown,
  enter dates (native fields, typed formats, and calendars the page draws), and work inside
  iframes. Cookie banners and dialogs dismissed by the broker.
- **Every call checked** against the map before the browser is touched, and recorded whether it
  was performed, refused or held.
- **Sign-in by the broker.** Credentials are stored encrypted, each for one site, and a job
  names the one to use.
- **Approval.** Commit actions wait for a named approver, who sees the page as the agent left it.
- **People and roles:** admin, author, operator, approver.
- **Jobs.** An author defines one (a map, instructions, the fields to fill in); an operator
  starts it, or uploads a list to start it once per row, and watches the browser live.
- **Results.** A job can name the columns of a result; the agent reports them through one tool
  and the broker writes the CSV.
- **Requests.** When a task needs an action the map lacks, the agent says so, and the request
  goes to whoever writes the map.
- **A recorder,** first version, that drafts a map from what a person does in a browser.
- **Claude Code, unmodified, in a container** with only Aperture's tools and an allowlisted
  network, has completed a task on each of the four practice sites.

Not done yet:

- **No real site.** Real applications will have controls the format cannot describe yet.
- **One browser session at a time,** so runs queue.
- **Sites that need a person to sign in** (multi-factor, CAPTCHAs). The intent is that a person
  clears those and the broker keeps the session. Aperture will not try to get around a site's
  own security.
- **File uploads,** and limiting what the agent can read.
- **Checking a map against a site that has changed.**

## Try it

You need Elixir 1.19, Node, and Chrome.

```sh
mix deps.get && (cd priv/driver && npm install)
mix test --include integration     # drives the practice sites with a real browser
mix aperture.user you@example.com admin,approver,author,operator   # prints a password once
mix run --no-halt                  # then sign in at http://127.0.0.1:4750
```

From there, [docs/guide.md](docs/guide.md) covers everything: storing a site's credential,
writing a map, defining and starting jobs, approving, connecting your own agent, and running
Claude Code in the container.

## Documentation

- [docs/guide.md](docs/guide.md): setting up, and what each person does.
- [docs/maps.md](docs/maps.md): the map format.
- [docs/design.md](docs/design.md): the design, what was measured, and what failed.
- [docs/lineage.md](docs/lineage.md): where the ideas and the code come from, and related work.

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
