# The map format

A map is one YAML file that describes one web application for Aperture: which pages exist, what
an agent may do on each, how each action finds its control, and which actions cannot be undone.
The agent can do what the map names and nothing else.

This is the reference for version 1 of the format. For how to go about writing a map, see the
[guide](guide.md#writing-a-map). The examples are from the practice sites in
[`test/support/`](../test/support), whose maps are complete and worth reading whole.

The format has grown only as far as the practice sites needed. A real application will have
controls it cannot describe yet; [design.md](design.md) lists what is known to be missing.

## The whole shape

```yaml
aperture_map: 1
app: fixture-desk                  # a name, shown to people and to the agent
origin: http://127.0.0.1:4749      # the only origin a page may be on
start: /desk                       # where a session begins
login: {start: /members/login}     # optional
dismiss: {...}                     # optional
calendars: {...}                   # optional
states: {...}
actions: {...}
```

## The validator is strict

A map is checked when it is loaded, and all its mistakes are reported together.

- An unknown key is an error. So is a value of the wrong type, and a name that is used but not
  defined (a state in `leads_to`, an action in a state's list, a parameter in a step).
- Patterns for paths must be anchored (`^...$`).
- YAML's guesses do not slip through: a `true` where a text belongs is an error.
- Names of states, actions and parameters are lowercase letters, digits and `_`, starting with a
  letter, at most 40 characters. `look`, `report` and `request_action` are taken.

A broker started on a map that does not validate stops, and prints the list. A job whose map has
stopped validating fails its runs with the same list.

## Elements

Every control is found the way a person, or a screen reader, would name it:

```yaml
{role: button, name: Save due date}        # a role and its exact accessible name
{role: heading, name_matches: '^Ticket #\d+$'}   # or a pattern for the name
{text: Add to Cart}                        # or, for a thing with no role, its exact visible text
{frame: Feedback, role: textbox, name: Comment}  # any of them, inside the iframe with this title
```

There is no CSS selector, no XPath, no position and no script, and there will not be.

When an action runs, its element must match **exactly one** thing on the page. None, or more
than one, and the action is refused. `mix aperture.recon URL` prints a page's roles and names.

Which roles may be used where:

| Use | Roles |
|---|---|
| `click` | link, button, checkbox, radio, option, tab, menuitem, switch |
| `fill` | textbox, searchbox |
| `select` | combobox, listbox |
| a state's `has` | heading, link, button, textbox, searchbox, combobox, form, dialog, table, list, navigation, main, region, alert, status |
| a container (`in`) | dialog, alertdialog, region, banner, complementary, form |

## States

A state is a recognisable kind of page. The agent is told which state the page is in, and each
state lists the actions it offers.

```yaml
states:
  list:
    url: ^/desk$
    has: [{role: heading, name: Tickets}]
    actions: [new_ticket, search_tickets, open_ticket]
  ticket:
    url: ^/desk$
    has: [{role: heading, name_matches: '^Ticket #\d+$'}]
    actions: [back_to_tickets, set_due_date, delete_ticket]
```

- `url` is a pattern for the path. The page must also be on the map's `origin`.
- `has` lists elements that must be present. It is how pages at one address are told apart, as
  in a single-page application.
- A page that matches no state is `unknown` and offers nothing. That includes a page on another
  origin, an error page, and a login page the session was sent back to.

## Actions

Every action is offered to the agent as a tool, under its own name, with its description and
parameters. A call made on a page whose state does not list the action is refused with the
reason, and the refusal is recorded.

```yaml
actions:
  open_ticket:
    description: Open a ticket from the list, by its title exactly as shown (for example "#1 Printer jam").
    params:
      title: {type: string, max_length: 100, pattern: '^#\d+ .+$'}
    click: {role: link, name: {param: title}}
    leads_to: [ticket]
```

| Key | Meaning |
|---|---|
| `description` | What the agent is told the action does. Write it for the agent. |
| `params` | The values the agent supplies, each with its limits. |
| `commit` | `true` if it cannot be undone. The call is then held for a person. |
| `leads_to` | The states the page should be in afterwards. The broker waits for one of them, and tells the agent if the page ended up elsewhere. |
| `click`, `fill`, `select`, `pick` | What the action does, when it does one thing. |
| `steps` | A list of those, when it does several (at most 10). They run in order and stop at the first that fails. |

### What an action can do

```yaml
click: {role: button, name: Create}
fill: {role: textbox, name: Subject, value: {param: subject}}
select: {role: combobox, name: Priority, option: {param: priority}}   # a native dropdown, by the option's label
pick: {calendar: follow_up, date: {param: day}}                       # see Calendars
```

A value, an option or a name is either fixed text or `{param: <name>}`.

### Parameters

```yaml
params:
  subject:  {type: string, max_length: 80}
  priority: {type: string, max_length: 10, enum: [Low, Normal, High]}
  title:    {type: string, max_length: 100, pattern: '^#\d+ .+$'}
  due:      {type: date, min: 2027-01-01, max: 2028-06-30}
```

The broker checks every value before the browser is touched. A call with a value outside its
limits, a missing parameter, or one the action does not have is refused and recorded.

- A parameter that chooses a dropdown's option must have an `enum`.
- Limits are how a map narrows an action. "Set the priority" with `enum: [Low, Normal]` is an
  agent that cannot escalate.

### Dates

A `date` parameter is a calendar day written as `YYYY-MM-DD`, optionally bounded by `min` and
`max`. It can be used in three ways.

A native date field (`<input type="date">`) is filled directly:

```yaml
fill: {role: textbox, name: Due date, value: {param: due}}
```

A text field that wants the date as the site writes it needs a `format`:

```yaml
fill: {role: textbox, name: Follow-up date, value: {param: day}, format: MM/dd/yyyy}
```

A format is made from a fixed vocabulary; other letters must be quoted (`'Choose' EEEE`):

| Token | Meaning |
|---|---|
| `d` `dd` `do` | the day: 9, 09, 9th |
| `M` `MM` `MMM` `MMMM` | the month: 3, 03, Mar, March |
| `yyyy` | the year |
| `EEE` `EEEE` | the weekday: Tue, Tuesday |

Month and weekday names are English only.

A calendar the page draws is described once, at the top level, and chosen from with `pick`.

### Calendars

```yaml
calendars:
  follow_up:
    in: {role: dialog, name: Choose date}      # optional: the dialog or region it is in
    month: {role: heading, format: MMMM yyyy}  # the one element that says which month is showing
    next: {role: button, name: Next month}
    previous: {role: button, name: Previous month}
    day: {role: button, format: d}             # how a day's cell is named
```

```yaml
pick_follow_up:
  params:
    day: {type: date, min: 2026-01-01, max: 2028-12-31}
  steps:
    - click: {role: button, name: Open calendar}
    - pick: {calendar: follow_up, date: {param: day}}
    - click: {role: button, name: Save follow-up}
```

For a `pick`, the broker reads the month showing, clicks to the month wanted, checks that it
arrived, and clicks the day. A day's cell that is disabled is never chosen, which matters when
a calendar also shows days of the neighbouring months. The calendar must already be open, and
its elements cannot be in a frame.

## Commits

```yaml
delete_ticket:
  description: Delete this ticket. This cannot be undone.
  commit: true
  click: {role: button, name: Delete ticket}
  leads_to: [list]
```

A commit is checked like any call and then held. An approver sees the action, its values and
the page, and approves or refuses. Mark anything that places, pays, sends or deletes.

The strongest way to keep an agent from doing something is to leave it out. The practice shop's
map has no action for the "Place Order" button, so no agent can place an order there, with or
without approval.

## Login

```yaml
login: {start: /members/login}
```

With a `login`, the broker signs in on that page before the agent's page exists, and the session
starts from the result. The map says only where the login page is. The username and password
come from a stored credential that the job names
([guide](guide.md#storing-a-sites-credential)), and are never written in a map.

Signing in, and signing out, are not actions. Leave the site's "Sign out" link out of the map.

## Dismissals

Things that get in the way (cookie banners, newsletter dialogs) are listed once, and the broker
gets rid of them by itself before it reads a page or acts on it. The agent does not see them
and has no tool for them.

```yaml
dismiss:
  cookies:
    in: {role: region, name: Cookie consent}    # the banner or dialog
    click: {role: button, name: Reject all}     # one button inside it
  privacy:
    in: {frame: Privacy choices, role: dialog, name: Privacy choices}
    click: {role: button, name: Decline}
```

The button is looked for only inside its container, is fixed text (never a parameter), and each
dismissal is recorded.

## What the format cannot do

By design, and permanently: a selector, a script, a free address, a click by position, free
typing on the keyboard.

Not yet: file uploads, hover menus, drag and drop, choosing a table row by its content, month
names in other languages, nested frames, one-time codes at sign-in.
