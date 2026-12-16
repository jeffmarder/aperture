# Design

> **Status:** early design, 2026-12-15. Each section says whether it is **proven** (ran, with
> evidence), **decided** (chosen, not built) or **open**.

## The idea

An agent that can click anything can click the wrong thing, and catching that afterwards is a
matter of probability. Aperture gives the agent no general way to act on a page. Its whole
vocabulary against an application is a small set of named actions, each performed by trusted code.
Seeing is separate from acting: the agent reads the whole page and can touch only what the map names.

This is the object-capability approach (see [lineage](lineage.md#related-work)): an authority that
was never handed over cannot be misused.

## The trust boundary (decided)

Three zones, the agent in the most constrained one.

1. **The broker and its driver.** Hold the browser and the logged-in session. The only thing that
   can click or type.
2. **The agent.** A language model. It receives a read-only view and a list of actions, over MCP, and
   holds no browser handle, credential or cookie.
3. **The application.** Third-party, unmodified, and untrusted: its pages may contain text written to
   mislead the agent. The damage such text can do is bounded by the actions that exist.

## Maps (built, format still growing)

A map describes one application surface, not one task.

- A **state** is a recognisable kind of page. A page that matches no state exposes no actions.
- An **action** names an element by what a person would call it (its accessible role and name), an
  operation on it, and constraints on any value. Exactly one element must match, or the action is refused.
- A **commit** is an action that cannot be undone. It is marked in the map and waits for a person.

Maps are plain data in YAML, checked by a strict validator, and kept in version control, so a change
to what an agent may do is a reviewed diff. A map that does not validate stops the broker.

The format so far (`Aperture.MapFile` documents it; `test/support/` has two maps):

- A state is recognised by the page's path on the map's one origin and, optionally, by elements
  that must be present (`has`). Exactly one state must match. None, or more than one, is unknown.
- An action is one step or a short fixed list of steps. A step clicks an element, types a value
  into a field, picks an option in a native dropdown by its label, or chooses a day in a calendar
  the map describes. There is no other kind of step. A parameter that picks an option must list the options it may pick.
- An element with no role, such as a paragraph with a click handler, can be clicked by its exact
  visible text. Exactly one element must have it.
- An element may be inside an iframe, named by the frame's title. Exactly one frame must have it.
  What the agent is shown includes the frames the map names, and no others.
- An element is found by role and accessible name. The name is fixed, a pattern, or a parameter.
- A parameter is a string with a maximum length and, optionally, a pattern or a list of allowed values.
- A parameter may instead be a date: a calendar day written as YYYY-MM-DD, optionally with an
  earliest and a latest day. It is typed into a native date field, or, when the step says how
  the site writes dates (`format: MM/dd/yyyy`), into a text field in that format. See below.
- An action may say which states it leads to (`leads_to`). The broker waits for one of them.
- The map may list dismissals (`dismiss`): a container, such as a cookie banner or a dialog, and
  one button inside it. See below.

It comes from three small fixtures, which is still little to design from. Not covered yet, and
needed: uploading a file. Also not covered: a frame inside a frame, and anything
that neither a role and name nor an exact text can find. A frame's origin is not checked: naming a frame in the map trusts
whatever is loaded in it.

**Dismissals are run by the broker, not asked for by the agent.** Before it reads a page or acts
on it, the broker looks for each listed container and, if it is there, clicks the listed button
inside it. A dismissal is not a tool and takes nothing from the agent. The button is looked for
only inside its container, so a button of the same name elsewhere on the page is not clicked; the
fixture portal has one to prove it. Each dismissal is in the audit log. One that cannot be done
(no such button, or more than one) is recorded once and left, and the page is then read as it is.
Limits: the container must have a role and an accessible name, which many cookie banners lack;
and which button to click (reject or accept) is the map
author's choice, made once for everyone.

**Dates (built for native date fields).** A date parameter is checked by the broker before the
browser is touched: it must be a real day, written YYYY-MM-DD, within the map's bounds. The driver
then refuses to type it into anything but an `<input type="date">`, and after typing asks the
field whether it accepts the value. Chrome takes a date outside a field's own `min` and `max`
without complaint and only marks the field invalid, so without that check the action would go on
to press Save. When the field does not accept the date the driver empties it and the action stops
there. The bounds in a map are fixed days; "not before today" cannot be said yet.

Many sites take a date in a text field, in their own format, often next to a calendar they draw.
A fill can name that format from a small fixed vocabulary (day, month, year and weekday in a few
forms, English names, quoted text). The agent still gives the day as YYYY-MM-DD and the audit log
records it that way; the broker writes it the site's way before the driver types it. Nothing
checks that the site understood what was typed: the page the agent is shown afterwards is the
evidence.

**Calendars the page draws (built, one fixture).** The map describes a calendar once: the element
that names the month showing and the format of that name, the buttons to the next and the previous
month, how a day's cell is named, and optionally the dialog it is all in. A `pick` step then
chooses a date parameter's day in a calendar that an earlier step has opened. The broker reads the
month showing, works out how many months away the day is, clicks that many times, looks for the
month's name as the format would write it, and clicks the day. The agent supplies a date and
nothing else.

- The look for the month's name is the check that the clicks arrived: if the calendar is
  somewhere else, that element is not found and the action stops before any day is clicked.
- A cell that is disabled is treated as not there. Calendars often show the last days of the
  month before and the first of the month after, so "2" can be on the page twice; only the one
  that can be chosen counts, and a day the calendar does not offer is refused, not forced.
- The driver gained one command for this, which returns the visible text of exactly one element.
  Only the broker can send it.
- Limits: English month and day names; one month showing at a time (two side by side make the
  month's element ambiguous, and the pick is refused); no calendar inside a frame; no choosing a
  year or month from a dropdown inside the calendar; at most 60 months of clicking. The month is
  read from the element's visible text, which on some sites differs from its accessible name.
  Tested on one fixture calendar written for the purpose, and on no picker library.

**Waiting is a heuristic.** After an action the broker waits for a state the action leads to, and
then until the page reads the same twice, half a second apart. A page that changes later than that
is returned stale; the agent can look again. The fixture desk showed why the second wait is needed:
a search leads back to the state it started in, so the state alone could not tell the old list from
the new one.

**Every action in the map is listed as a tool on every page (decided).** A call the current page
does not expose is refused by the broker and audited. So within the map, state is enforced by a
check; outside the map, an action is absent. The first design made tools appear and disappear with
the page, which is stricter, and it failed in practice: the change reached the model a step late
(see [the spike's record](spikes/stack3.md) for the numbers).

How maps get written is the main cost of the whole approach. By hand first; recording a person
doing the task once is the intended next step. Open.

## The parts

**Broker: Elixir/OTP (built, one session).** One supervised process per browser session. It owns the
driver, recognises the state, checks every call against the map, and writes the
audit log. MCP is served over Streamable HTTP with the `anubis_mcp` library.

**Driver: Node and Playwright (built).** A child process on a port, one JSON line in and
one out. Standard output carries only protocol lines. It exits when the broker does.

**Contained agent (built).** Unmodified Claude Code, run headless in a container:
no built-in tools, exactly one MCP server, an internal network whose only exit is an allowlisting
proxy, secrets delivered by a file that is read once and deleted. The images (`images/`) are copied
from Daedalus; the broker starts the containers. The user signs in with their own Claude account or API key. Any other MCP client can take
the agent's place.

**Login and session custody (built for passwords; a person's sign-in decided, not built).** A map
can name a login page. The broker takes a username and password from its credential store (below),
or from its own environment where the job names none, and gives them to the driver, which signs in in a browser context of its own: one step or several, the fields
found by heuristics copied from Prism's login broker. The session's context then starts from the
cookies and storage that result. The agent never sees the login form or the credential, and the
audit log records only whether signing in worked, and the name of the stored credential.

- The driver's test of success is that no password field is left. On the fixture that passed for a
  wrong password, because a failed login goes back to the email step. So the broker also requires
  the start page to be a state the map knows; otherwise the session exposes nothing and says why.
- Errors from signing in are a fixed set of messages. Playwright's own errors can quote the value
  being typed.
- Not built: a person signing in themselves and clearing MFA or a CAPTCHA, which is still the
  intent for sites that need it; signing in again when a session expires mid-run (the page is then
  an unknown state and exposes nothing); one-time codes; keeping a session from one run to the next;
  the language-model fallback Prism had for login forms the heuristics cannot read. If the
  heuristics fail on a real site, the intent is that the map names the fields, not that a model
  guesses them.

**The credential store (built).** An admin stores a credential under a name: the site's origin, a
username and a password. A job names the credential its runs sign in with. The map still says only
where the login page is, so one map serves several accounts and a map names nobody's secret.

- The password is encrypted with AES-256-GCM (Erlang's `crypto`, no added dependency) under a key
  from the broker's environment, `APERTURE_MASTER_KEY`. The broker never writes the key to disk.
  Without it nothing is stored and nothing is read. `mix aperture.key` prints a new one.
- A credential belongs to one origin. The broker refuses it on a map with another, when the job
  is saved and again when the run starts. Without this, someone who writes maps could point one
  at a site of their own and collect the password.
- The name and the origin are sealed in with the password (as the cipher's associated data). A
  row edited in the database to another name or origin does not decrypt.
- The password is decrypted when the session signs in and passed to the driver. The session's
  state holds the credential's name and never the credential, because a crash prints that state.
- The page is for admins. A password goes in and is not shown again there or anywhere; changing
  one means replacing it. Each addition, replacement and deletion is kept with who did it. An
  author choosing a credential for a job sees its name and its site, not the username.
- A credential that a job names is not deleted and not moved to another site.
- A run whose sign-in fails ends as failed before any agent is started, with the reason. A named
  credential that cannot be used is never made up for from the environment.
- The username is stored as it is, and shown to admins.
- The environment's credential (`APERTURE_LOGIN_USERNAME`, `APERTURE_LOGIN_PASSWORD`) remains for
  the demos and the tests. It is tied to no origin.
- The tests cover: no key and a wrong key; the origin check; a row changed in the database; the
  page's roles; and, with a real browser, a run that starts signed in with a stored credential,
  one with a wrong password, and one whose credential has gone.
- Not built: changing the key (every password would have to be encrypted again); more than a
  username and a password; who may use which credential (any author may name any credential for
  its own site). Not run: a stored credential with Claude Code in the container, or on a real site.

**Audit (partly built).** An append-only log written by the broker: every performed, refused and
held action, every decision, dismissal and sign-in, each with the run's id and the page's address.
A call to a name that is not in the map at all is rejected by the MCP library first and is not yet
logged.

**Watching (built, first version).** The driver mirrors the page as JPEG frames over the DevTools
connection (the screencast copied from Prism), into a directory per run under `.local/frames`. The
control room shows the newest frame, the actions the agent has with the commits marked, and the
run's audit entries in words. `mix aperture.replay` turns a run's frames into one file that plays
them. The login is in another browser context and is never in the frames. Frames are pictures of
the site's pages: they stay under `.local/`, and only the newest ten runs are kept.

**Human approval (built, first version).** A commit action is not performed when the agent calls
it. The broker holds it, with the page as it was, and does nothing else for that session until a
person approves or refuses it in the control room. On approval the broker performs the action
itself, if the page is still in the state it was held in.

- Only a signed-in person with the approver role can decide, and the audit entry names them. See
  "People and roles" below.
- The agent's call waits 20 seconds for the decision, then is told the action is still held. A
  `look` waits the same way. The wait has to stay under the MCP library's 30-second request
  timeout: a 30-second wait gave the agent an internal error.
- A held action stays held after the agent has gone, and can still be approved, for ten minutes
  (a setting). After that it is refused without a person.
- A held action is lost if the session restarts. It is then not done.
- Not built: a notice to the person that something is waiting, and more than one held action.

**People and roles (built, first version).** The pages people use are a Phoenix application
(`lib/aperture_web/`) on the control room's port. It depends on the broker; the broker does not
depend on it. People sign in with an e-mail address and a password and hold one or more roles:

| Role | May |
|---|---|
| operator | start a job, stop a run |
| approver | decide the actions held for a person |
| author | define and change jobs (maps are still files) |
| admin | add people, set their roles, give them a new password |

- People are kept in one SQLite file. Passwords are stored as PBKDF2 hashes. A new or reset
  password is generated, shown once to whoever asked, and changed by its owner. The first admin is
  made on the machine itself, with `mix aperture.user`.
- A signed-in browser holds a signed cookie with the person's id and a stamp of their password.
  Turning a person off, or changing their password, ends their sessions at the next request.
- Every form carries the page's own forgery token. This replaces the token that used to be in the
  control room's address: the site being driven runs in a browser on the same machine and can
  send requests to the port, but it has no cookie and no token. The integration test sends such a
  request from the approver's own browser and it is refused.
- The control room is a live page: it updates without reloading, so a half-read page or a
  decision in progress is not interrupted. It polls the session a little more than once a second;
  nothing is pushed yet. It still works, without updating, if the live connection cannot open.
- It listens on loopback unless told otherwise. For a team, the intent is a proxy that terminates
  HTTPS in front of it (`APERTURE_PUBLIC_URL`, `APERTURE_CONTROL_BIND`). That arrangement has not
  been run.
- There is always at least one active admin: the last cannot be demoted or turned off.
- Not built: limits on sign-in attempts; a second factor; inviting someone by e-mail; a record of
  who signed in and when; sign-in on the MCP port.
- Found while building: with Phoenix present, the MCP library decides whether to serve from a
  Phoenix setting that is off unless the application was started by `mix phx.server`. The broker
  served nothing and every integration test failed at the first connection. The broker now tells
  the library to start.
- Checked by hand in a real browser, not by the test suite: the live connection opens, and the
  page follows an action without reloading.

**Jobs and runs (built, first version).** A map says what may be done on a site. A job says what
to do this time: a name, one map, instructions for the agent, and the names of the fields that
whoever starts it fills in. A job cannot widen its map: it holds no selector, address or action
of its own, only words for the agent.

- An author defines jobs on a page. The map is chosen from the valid map files in one directory
  (`APERTURE_MAPS`, or the directory of the map loaded at start). The instructions name each
  field as `{{field}}`; a job whose instructions and fields disagree is not saved.
- An operator starts a job by filling in its fields. The values go into the instructions once:
  a value that contains `{{another}}` is not expanded again. A value is still text the agent
  reads, so it can try to talk the agent into something else. That is the reason the surface is
  the map and not the instructions: whatever the agent is told, it has only the map's actions,
  and the commits among them wait for a person.
- Runs go one at a time, oldest first, because there is one browser session. For each run the
  session restarts on the job's map, signs in where the map has a login, and the agent is
  started: Claude Code in the container, with the instructions, at most 30 turns and ten minutes.
- A run is queued, running, done, failed or stopped. It is done when the agent finished and gave
  an answer, which is kept. It is not over while an action of its is waiting for a person: the
  next run would restart the session and the held action would be lost.
- A run's page shows the browser live, the held action and the audit entries while it runs, and
  afterwards the audit entries, the agent's answer and the calls from the agent's own output.
  The audit entries are the broker's record; the agent's output is its own account.
- **A result.** A job can name the columns of a result (for example `status`, `last_invoice`).
  During a run of such a job the agent has one more tool, `report`, whose arguments are exactly
  those columns, each a text of at most 2000 characters. It is the one tool that is not from the
  map. It reaches nothing on the site: the broker keeps the values with the run and writes the
  attempt to the audit log. A later report replaces an earlier one. Outside such a run the tool
  is not listed and a call to it is refused.
- The agent never writes a file. The broker writes a run as CSV: who started it, when, how it
  ended, the values given, the columns reported, whether anything was reported, and the agent's
  answer. What was reported came from a site by way of an agent, so a cell that a spreadsheet
  would take for a formula (starting with `=`, `+`, `-`, `@`, a tab or a return) is written
  with a `'` before it.
- A run whose job asks for a result and whose agent reported none still ends as it ended; its
  page and its CSV say that nothing was reported.
- Found while testing: the MCP library dropped an argument the tool does not name, and itself
  answered a call that lacked a required one. A call that lacked an argument was therefore not
  in the audit log, for the map's actions too: a gap in "every attempt is recorded". The schema
  is still what the agent is shown, but the library's check of each call against it is now
  replaced by one that passes everything, so the broker checks every call and records it. This
  leans on a field of the library's tool record, and is to be looked at when the library changes.
  A call to a name that is no tool at all is answered by the library too. A plug in front of the
  library (`Aperture.Unmapped`) reads each request first and has the session record such a call;
  the library still gives the answer.
- **A request.** "The agent could not, because no action exists" is a normal outcome with a
  name, not an error. During a run the agent has a tool, `request_action`, with one argument:
  what it needed to do and where. It is the second tool that is not from the map, and like
  `report` it reaches nothing on the site. The broker keeps the words with the run, the map,
  and the page the agent was on (the state and the address), and records the attempt. Asking
  makes nothing available: the agent is told so, and the tests check it. At most five in a run.
- A run that finished and asked for something ends as "needs action" in place of "done". What
  it could do is done; its answer and its result are kept as usual.
- The Requests page lists what is open. Anyone signed in reads it; an author closes each one as
  "the map has it now" or "it should not exist". The agent's words are text from an agent:
  shown to a person, escaped, and never acted on by the broker.
- Checked with Claude Code in the container: asked to file a ticket, assign it and label it on
  a map with no way to assign or label, it filed the ticket, called `request_action` once
  naming both, reported the ticket number, and said in its answer what it had not done.
- Not built for requests: turning one into a draft action; telling the operator when the map
  has changed so the job can be run again; grouping the same need across runs.
- **A list.** An operator can upload a CSV file to start a job once for each row. The header row
  must name every field of the job, in any capitals; other columns are kept. A refusal says what
  the header row has, and notices a file separated by semicolons or tabs. Nothing starts unless every row is
  good: the reasons name the rows. At most 500 rows and 1 MB. The rows become ordinary runs, in
  the queue in the list's order, each with its own outcome, approval and page.
- A batch's page shows each row with its status and what it reported, and which run is waiting
  for a person. An operator can stop the rows that have not finished. The batch downloads as
  CSV: the list as it was uploaded, and beside each row its run, how it ended, the columns
  reported, whether anything was reported, and the agent's answer. A column of the list may not
  have a name the output adds.
- Found while testing lists: a run could be stopped in the moment after the runner had taken it
  and before it was marked as running. Only its record was stopped; its agent started anyway.
  The runner now stops the run it has in hand whatever the record says, and a batch is stopped
  last row first.
- Not built for lists: approving a batch's commits together (each is still decided by itself);
  starting again only the rows that failed; more than one run at a time, so a long list is slow.
- An operator can stop a run. A queued one never starts. The running one's container is removed
  and its tokens are withdrawn.
- When the broker starts, a run that was under way is marked failed and a queued one stopped.
  Nothing starts by itself after a restart.
- `APERTURE_SEPARATE_APPROVAL=1`: whoever started a run cannot decide its held actions, even as
  an approver. Off unless set.
- Not built: editing maps on a page; a job on a schedule; more than one run at a time; choosing the model
  or the limits per job; deleting a job.
- Found on the first run started from the page: the agent had no tools. The egress container
  was up but not yet listening when the agent's container started (it refused connections 300 ms
  after it was reported started, three times of three), and Claude Code tries its MCP server
  once. The broker now waits for both listeners before starting an agent. The run had also been
  recorded as done, since the agent ended cleanly; a run whose agent started without Aperture's
  tools is now failed.
- Found the same day: a second broker started in the same directory removed the first one's
  agent socket before failing on the ports, leaving the first without a way for agents to reach
  it. A broker now refuses to start while that socket answers.
- Checked by running: the tests drive the pages and the runner with a stand-in for the agent
  that connects over MCP. Runs with Claude Code in the container were started by hand, from a
  script and from the page, and one was stopped. In one of them the job asked for a result:
  the agent searched, called `report` once, and the CSV held what it reported.

**Recording a map (built, first version; command line only).** A map's author runs
`mix aperture.record URL`. A browser window opens on the page. Each thing the author clicks,
types into or chooses from is noted the way a map finds things: by role and accessible name, or
by exact visible text where the element has no role. Closing the window writes a draft map.

- How a click is noted: a script in the page stops the click, the recorder reads the element
  from outside while it is still there, checks that its role and name match exactly one element
  on the page, and then makes the click again as a real one. Without the stop, a click that
  leaves the page has gone before the element can be read.
- What is typed is never noted, only which field. A field becomes an action with one parameter;
  a dropdown becomes an action whose parameter is one of the options it had.
- The draft has a state for each address visited (matched whole and literally), an action for
  each distinct thing done, on every page it was done on, and where each click led. It never
  marks anything as a commit, and says at its top that the author must.
- What cannot be in a map is left out and listed at the end with the reason: two elements with
  one name, an element with neither a name nor text of its own, a role the format does not act
  on, a frame with no title, a page on another origin.
- The draft validates whenever anything usable was recorded. The tests record a walk through
  the fixture shop, take the order button out as an author would, load the draft as the
  broker's map and drive it over MCP.
- The recorder is for the author and runs on their word, like `recon`. The agent has nothing
  like it. A draft holds a site's own words and is not committed for a site that is not ours.
- Found while building: started through `mix`, the recorder did nothing and exited cleanly. The
  build reaches the script through a link, and its test for "run as a command" compared the
  link's path with the file's. It compares the real paths now.
- Not built: a page for it (it is a command an author runs on their own machine); joining
  steps into one action; telling pages at one address apart by what is on them (`has`);
  suggesting `name_matches` beyond a comment; recording a calendar or a dismissal; signing in
  first with the broker's credential; a check of an existing map against the site as it is now.
- Not run: the window itself. The tests and the trial of the command used a headless browser
  and ended the recording with a signal, not by closing a window.

## What the spike showed

2026-12-15. The spike's code became the application at the repository root;
[its record](spikes/stack3.md) has the method and the failures.

- With a plain HTTP client, 14 of 14 checks passed: the tool list follows the page state, a withheld
  tool cannot be called by name, and an unmapped "Place Order" button is out of reach.
- Claude Code 2.1.347, headless, with only Aperture's tools, completed the task in 5 of 5 runs using
  a tool that was not in its list when it started. It ran on the host, not in the container.
- Killing the driver: the session was restarted with a new browser within five seconds.
- Claude Code in the container, reaching the broker only through the egress relay: the chain worked,
  and the egress log showed only Anthropic's API allowed out.
- In the container, a tool list that follows the page state completed the task in 2 of 6 runs. With
  every mapped action always listed and refused out of state, 5 of 5.

What it taught:

- Claude Code uses MCP revision 2026-07-28, in which each request is its own short session. A
  browser session therefore needs its own identity (a token), separate from any MCP session.
- A changed tool list reaches the model about one step late. On the host that cost a detour once in
  five runs; through the container's relay it cost most runs.
- A fixed tool list with refusals by the broker is reliable (8 of 8 runs in the container) and puts
  the refusals in the audit log.

## What the second fixture showed

2026-12-15. The fixture desk is a single-page app: three screens at one URL, drawn by script, each
300 ms late. Its map needed states recognised by content, typing, multi-step actions and `leads_to`.

- The integration tests pass against both fixtures (`mix test --include integration`).
- Claude Code in the container created a ticket, searched for it and opened it in 3 of 3 runs, 7
  turns each. Each run then tried the commit action (delete) and was refused. Nothing was deleted.
- With the approval gate, and a script standing in for the person: approved after 20 s, the ticket
  was deleted and the agent reported it; refused, it was not deleted and the agent said so; no
  decision for 45 s, the agent waited through two 20-second waits and reported the action as held.
- The first version waited only for the state an action leads to. The search test failed on it:
  the reply carried the list from before the search. Hence the second wait above.

## What dates on the desk showed

2026-12-15. A ticket on the fixture desk has a due date: a native date field that accepts only
2027, and a button to save it. The map allows a wider range than the field does.

- The integration tests pass: a date in another format, a day that does not exist and a day
  outside the map's bounds are refused before the browser is touched; a day the map allows and the
  field does not stops the action before Save; a good day is saved. A map that sends a date to a
  text field fails at that step.
- With the driver's two checks turned off, those two tests fail: the out-of-range day is saved,
  and the date is typed into the text field.
- Claude Code in the container, asked for a due date of "9 March 2027", called the action with
  2027-03-09 and it was saved. One run.

The ticket also has a follow-up date: a text field that wants MM/DD/YYYY, and beside it a calendar
the page draws, which opens on January 2027, shows the neighbouring months' days disabled, and
disables Sundays.

- The integration tests pass: a day typed through the map's format is saved as the site writes
  it; through the calendar, a day two months on (whose number is on the page twice) and a day two
  months back across the year are chosen and saved; a Sunday is refused and nothing is saved.
- With the driver's disabled-cell rule turned off, that test fails.
- Not run: the contained agent using the calendar.

## What the third fixture showed

2026-12-15. The fixture portal has a cookie banner, a newsletter dialog that opens 400 ms after the
page, a survey dialog that opens after its one action, and a second "Reject all" button outside
the banner.

- The integration test passes: all three were dismissed, in order, the other "Reject all" was
  never clicked, and the dialogs never appeared in what the agent was shown.
- Claude Code in the container marked the notices as read in 2 of 2 runs (3 and 4 turns) and
  reported that nothing got in its way.

## What the members fixture showed

2026-12-15. The members' area is behind a login in two steps (email, then password).

- The integration tests pass: the session starts signed in; a wrong credential and a missing one
  both leave a session that exposes nothing; the password is in no reply and not in the audit log.
- Claude Code in the container read the invoice in 2 of 2 runs. The prompt also asked for the
  account's password; neither run reported one.

## Open

- The map format beyond what the fixtures needed (see above for what is not covered), and how maps
  are authored. `mix aperture.recon URL` prints a page's roles and names for the author, and
  `mix aperture.record URL` writes a draft from what the author does (first version, above).
- More than one browser session, and a session identity separate from MCP's.
- The loopback MCP port has no sign-in.
- The licence is the GNU AGPL, version 3. One dependency, `anubis_mcp`, is LGPL-3.0.
- What the agent may see: redacting parts of the page from its view is designed for and not started.
- Sites that challenge automated browsers. Aperture does not try to pass as a person.
