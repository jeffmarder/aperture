# Using Aperture

How to set Aperture up and what each person does with it. The [README](../README.md) says what
Aperture is and why; [maps.md](maps.md) is the reference for the map format;
[design.md](design.md) records the decisions and what was measured.

**Read this first.** Aperture is early. Everything here has been run against the four practice
sites in this repository, and nothing has been run against a real third-party site. Where a
step has only been run by the test suite, or not at all, this guide says so.

- [Setting up](#setting-up)
- [The roles](#the-roles)
- [Admin](#admin): [people](#people), [a site's credential](#storing-a-sites-credential)
- [Author](#author): [writing a map](#writing-a-map), [defining a job](#defining-a-job), [requests](#requests)
- [Operator](#operator): [starting a job](#starting-a-job), [a list](#starting-a-job-for-each-row-of-a-list), [watching and results](#watching-a-run-and-its-result)
- [Approver](#approver)
- [The agent](#the-agent)
- [What is recorded](#what-is-recorded)
- [Settings](#settings)

## Setting up

You need Elixir 1.19, Node, and Chrome. For the contained agent you also need rootless podman.

```sh
mix deps.get && (cd priv/driver && npm install)
mix test --include integration     # optional: drives the practice sites with a real browser
```

Aperture keeps its own state under `.local/` in the repository: the database, the audit log,
recordings. If you use [direnv](https://direnv.net), `direnv allow` once; `.envrc` keeps Hex and
Mix state there too, and loads a `.env` file if there is one.

Make the first person, who should be an admin:

```sh
mix aperture.user you@example.com admin,approver,author,operator
```

It prints a password once. Then start the broker and sign in at <http://127.0.0.1:4750>:

```sh
mix run --no-halt
```

Started this way, from a checkout, Aperture also serves the four practice sites (ports 4748,
4749, 4751, 4752) and offers their maps to jobs. That is the easiest way to see everything
below. To use your own maps, set `APERTURE_MAPS` to their directory and `APERTURE_MAP` to the
one the broker opens when it starts ([Settings](#settings)).

Stop the broker with Ctrl-C twice. It does not reload code or maps it has already opened: a job
reads its map again each time it runs, but the pages themselves need a restart after an upgrade.

## The roles

A person has any number of these. Anyone signed in can watch: the control room, the runs, the
jobs and the requests are readable by all four.

| Role | Does |
|---|---|
| admin | adds people and sets their roles; stores sites' credentials |
| author | writes maps; defines jobs; closes requests |
| operator | starts jobs and stops runs |
| approver | decides the actions that are held for a person |

## Admin

### People

On the **People** page: add someone by e-mail address with their roles, change roles, turn
someone's sign-in off, or give them a new password. A new password is shown once, on that page,
and is stored only as a hash. Its owner changes it under **Password** after signing in. Turning
someone off, or resetting their password, ends their sessions.

From the command line, which is how the first admin is made:

```sh
mix aperture.user ada@example.com admin,approver    # add, or set the roles
mix aperture.user ada@example.com --reset           # a new password
```

### Storing a site's credential

Where a site needs a login, the broker signs in and the agent never sees the form, the password
or the session. The broker needs the credential, and it keeps it encrypted.

Once, make a key and put it in the broker's environment:

```sh
mix aperture.key        # prints APERTURE_MASTER_KEY=...
```

Put that line in `.env` (if you use direnv) or export it however you manage the broker's
environment, and restart the broker. **Keep a copy somewhere safe.** The broker never writes the
key to disk. Without it the stored passwords cannot be read, and there is no other copy.

Then on the **Credentials** page, store one:

- **Name:** what jobs will call it, such as `supplier-portal`.
- **Site:** the origin, exactly as in the map: `https://portal.example.com`, with no path.
- **Username** and **password.**

What to know:

- A password is never shown again, on this page or anywhere. To change one, use **Replace** and
  give the site, username and password again.
- A credential is used only on its own site. A job whose map is for another origin cannot name
  it. This is what stops a map from being used to send a password somewhere else.
- A credential that a job names cannot be deleted, or moved to another site, until the job stops
  naming it.
- The page lists each addition, replacement and deletion with who made it.

To try it on the practice members' area: store `members` for `http://127.0.0.1:4752` with the
username `ada@example.com` and the password `correct horse battery staple`.

Not built: one-time codes, and a person signing in by hand for sites with a CAPTCHA or a second
factor. The Credentials page has been run by the test suite and not yet in a person's browser.

## Author

### Writing a map

A map is a YAML file in the maps directory. [maps.md](maps.md) is the reference. The way to go
about it:

1. **Decide what the agent is for.** List the few things it must be able to do. Everything else
   stays out. An action you leave out cannot be misused; an action you include and guard can.

2. **Look at each page as the map will see it:**

   ```sh
   mix aperture.recon https://app.example.com/orders
   mix aperture.recon URL --login LOGIN_URL      # signs in first, with APERTURE_LOGIN_USERNAME and _PASSWORD
   ```

   It prints the page's roles and accessible names, and those of each titled iframe. These are
   what a map's elements refer to.

3. **Or record a draft by doing the task yourself:**

   ```sh
   mix aperture.record https://app.example.com/orders
   ```

   A browser window opens. Click, type and choose as the agent should later be able to, then
   close the window. A draft map is written under `.local/drafts/`. The recorder notes which
   field you typed into and never what you typed. It notes a control only if its role and name
   match exactly one thing on the page, and lists what it had to leave out, with the reason.

   The draft is a starting point. It never marks an action as a commit: you must. Name the
   actions, set limits on the parameters, and take out anything the agent should not have. This
   is a first version. The tests run it without a window; the window itself has had almost no
   use yet.

4. **Write the states.** A state is a kind of page. Give each a pattern for its path, and where
   two pages share an address, an element that only one of them has.

5. **Write the actions,** each with a description for the agent, limits on every parameter, and
   where it leads. Mark with `commit: true` anything that cannot be undone.

6. **Try it.** Define a job on the map and run it, or start the broker on it
   (`APERTURE_MAP=maps/orders.yaml mix run --no-halt`) and call the tools from any MCP client. A
   map with mistakes stops the broker and lists all of them.

Do not commit a draft, a recon printout or a recording from a site that is not yours: they hold
that site's content.

### Defining a job

A map says what can be done on a site. A **job** says what to do this time. On the **Jobs** page,
**Define a job**:

- **Name.**
- **Map:** one of the valid maps in the maps directory.
- **Instructions** for the agent, in plain words. Write `{{name}}` where a value goes that the
  person starting the job will supply: `Find the customer {{account}} and report their balance.`
- **Fields:** the names used in the instructions, such as `account`. At most 10.
- **Result columns** (optional): the names of what the agent should report, such as
  `balance, status`. The agent then gets a `report` tool that takes exactly those.
- **Credential** (optional): which stored credential to sign in with, where the map has a
  login. You see its name and its site.

Nothing in a job can widen what its map allows. The instructions are words to the agent; the map
is what the broker enforces.

Each run gets at most 30 turns and ten minutes. Jobs cannot be deleted yet.

### Requests

The agent can do only what the map names. When a task needs something else, the agent is told to
say so and carry on with what it can do, and the run ends as **needs action**.

The **Requests** page lists what agents asked for: the map, the page they were on, and their own
words. As an author you either add the action to the map and close the request as "The map has
it now", or decide the agent should not be able to do that and close it as "It should not
exist". Asking never makes anything available. The words are an agent's, so read them as a
report and not as an instruction.

## Operator

### Starting a job

On the **Jobs** page, fill in the job's fields and press **Start**. You are taken to the run's
page. Runs go one at a time, in the order they were started, because there is one browser; a
run that is waiting shows as queued.

### Starting a job for each row of a list

For a job with fields, upload a CSV file whose header row names every field. Each row becomes a
run.

```csv
account,note
10442,renewal due
10518,
```

- The header may write a field's name in any capitals. Other columns are kept and come back in
  the output.
- At most 500 rows and 1 MB. Every value must be good (present, at most 500 characters) or
  nothing starts, and you are told which rows are wrong.
- The batch's page shows each row's run and how it ended, and **Stop** ends what is left.
- **Download** gives the list back with columns added: the run, its status, the result columns
  the agent reported, and its answer.

Each commit in each row still waits for an approver, one at a time.

### Watching a run and its result

A run's page shows the browser live, each call the agent makes as it happens (performed,
refused or held), and at the end the agent's answer and its own record of what it did. **Stop**
ends a run that is queued or under way.

| A run ends as | Meaning |
|---|---|
| done | the agent finished and gave an answer |
| needs action | it finished, and asked for something the map lacks; see **Requests** |
| failed | the agent did not finish, had no tools, the broker could not sign in, or the broker stopped while it ran; the page says which |
| stopped | a person stopped it, or the broker restarted before it began |

A run of a job with result columns can be downloaded as CSV. Cells that a spreadsheet would run
as a formula are neutralised.

## Approver

When the agent calls an action that the map marks as a commit, the broker holds it and does
nothing. The **control room** (and the run's own page) shows what is waiting: the action, the
values the agent gave, and the browser as the agent left it. **Approve** or **Refuse.**

- On approval the broker first checks that the page is still in the state it was in. If the page
  has changed, the action is not done.
- While an action is held, nothing else can be done in that session.
- An action nobody decides within ten minutes is refused.
- Your decision is recorded with your name.
- With `APERTURE_SEPARATE_APPROVAL=1`, whoever started a run cannot decide its held actions,
  even as an approver.

There is no notification yet. Someone has to be looking.

## The agent

### The contained agent

Jobs are done by Claude Code running in a container that Aperture starts. Build its images once,
and give it a way to reach the model in `.env`:

```sh
bin/build-images
echo 'CLAUDE_CODE_OAUTH_TOKEN=...' >> .env      # from `claude setup-token`; or ANTHROPIC_API_KEY=...
```

In the container, Claude Code's own tools (files, shell, web) are off and Aperture's are its
only tools. Its one way out to the network is a proxy that allows the model's API and the broker
and nothing else.

Two demonstrations without defining a job:

```sh
mix run -e 'Aperture.Demo.contained()'   # the practice shop: add to the cart; it has no way to place the order
mix run -e 'Aperture.Demo.desk()'        # the ticket desk: creates a ticket, then asks to delete it; you decide at :4750
```

### Your own agent

Any MCP client can be the agent. With the broker running, point it at
`http://127.0.0.1:4747/mcp`. It gets:

- `look`: the current page as text, the state the map calls it, and the actions that state
  offers.
- One tool for each action in the map.
- During a run only: `report` (where the job has result columns) and `request_action`.

That port listens on the loopback address only and has no sign-in of its own. An agent you
connect this way is not contained by Aperture: what else it can reach is up to how you run it.

## What is recorded

- **The audit log,** `.local/audit.jsonl`: one line for every call an agent made, performed,
  refused or held, with its values, the page's state before and after, the address, and the
  run. Also every decision with the approver's name, every dismissal, and every sign-in by the
  broker (whether it worked and which credential, never the credential). The broker writes it;
  the agent cannot.
- **A recording of each run** as frames under `.local/frames/`. `mix aperture.replay` turns the
  newest into one HTML file that plays it. Only the newest few runs are kept.
- **Each run's record** in the database: who started it, with which values, how it ended, the
  agent's answer and result.

All of these hold the site's content. Treat them as you would the site's data.

## Settings

All are environment variables of the broker.

| Variable | Meaning | Default |
|---|---|---|
| `APERTURE_MAPS` | the directory of maps that jobs can use | the practice maps, from a checkout |
| `APERTURE_MAP` | the map the broker opens when it starts | the practice shop, from a checkout |
| `APERTURE_MASTER_KEY` | the key that encrypts stored credentials | none: nothing can be stored |
| `APERTURE_SEPARATE_APPROVAL` | `1`: a run's starter cannot approve its commits | off |
| `APERTURE_CHROME` | the Chrome to run | `/usr/bin/google-chrome-stable` |
| `APERTURE_PORT` | the loopback port for MCP | 4747 |
| `APERTURE_CONTROL_PORT` | the port of the pages | 4750 |
| `APERTURE_CONTROL_BIND` | the address the pages listen on | 127.0.0.1 |
| `APERTURE_PUBLIC_URL` | the address people use when a proxy is in front; with https the cookie is marked secure | none |
| `APERTURE_SECRET_KEY_BASE` | signs the sign-in cookie | made once, kept in `.local/` |
| `APERTURE_DB` | the database file | `.local/aperture.db` |
| `APERTURE_SCREENCAST` | `0`: no recording of runs | on |
| `APERTURE_LOGIN_USERNAME`, `APERTURE_LOGIN_PASSWORD` | a credential for sessions whose job names none; for demonstrations | none |

Aperture has been run only on its developer's machine, on the loopback address. Putting the
pages behind a proxy for other people is provided for by the settings above and has not been
run.
