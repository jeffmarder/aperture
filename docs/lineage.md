# Lineage and related work

## Where Aperture comes from

Aperture began in 2026 as the operator subsystem of **Prism**, a private reporting platform by the
same author. Prism's agents already worked under directional, least-privilege grants on Prism's own
data. Aperture applied the same grant model to someone else's web application: the "resource" is an
element on a page instead of a database table. A prototype there ran a real reorder on a supplier's
portal through named actions only and stopped at the cart, because no action for placing the order
existed.

In December 2026 it was split out to stand alone. What carries over:

| From | What | How |
|---|---|---|
| Prism | The design: withheld capabilities, the three zones, maps per application surface, commit actions held for a person | Rewritten here |
| Prism | The login broker (Node, Playwright): signs in and returns a session | Field heuristics copied to `priv/driver/fields.mjs`; the sign-in adapted in `priv/driver/login.mjs` |
| Prism | The screencast of the page over the DevTools protocol, and the recorded replay | Adapted in `priv/driver/screencast.mjs`; the replay rewritten as `mix aperture.replay` |
| Prism | The control room: a page showing the observed run | Rewritten as a live page (`ApertureWeb.ControlRoomLive`), with the approval of held actions |
| Prism | Lessons from running a contained agent | Via Daedalus |
| Daedalus | The contained agent: unmodified Claude Code in a container, one MCP server, allowlisting egress, secrets by file | Images copied to `images/`; the container start-up rewritten in Elixir |

Nothing in Aperture depends on either project. Code is copied in and maintained here. The
supplier-portal prototype and anything captured from that site stay behind.

### What the Prism prototype did, and where it is here

| The prototype | Here |
|---|---|
| A fixed set of named actions for one site, written in code | Maps: any site, as data, checked by a validator |
| No action for placing the order, so it could not be placed | The same, and commit actions that are in a map are held for a person |
| An audit log per run | One log; each entry has the run's id and the page's address |
| Clicking an element with no role by its text | The `text` locator |
| Closing overlays with Escape and a list of common button names | Dismissals listed in the map, scoped to their container |
| Signing in with a credential the agent never has | The same; the credential comes from the broker's environment |
| Screencast to disk, a replay file, a control-room page | The same, with a live view |
| Scripts to explore a page before writing actions for it | `mix aperture.recon` |
| An agent loop calling a hosted model through OpenRouter | Not carried over: the agent is any MCP client, or Claude Code in the container |
| An HTTP service that Prism called to sign in | Not carried over: the broker signs in itself |
| Forwarding frames to Prism's own stage | Not carried over: the control room shows them |
| A language-model fallback for login forms the heuristics cannot read | Not carried over: it was untested there and needs an API key |

Prism's agent runner was derived from NanoClaw (MIT licensed); Daedalus replaced the runner by
driving the Claude Code binary directly, and that is the version Aperture takes.

## Related work

Aperture is one arrangement of existing ideas.

- **Object-capability security.** The principle that authority should be held as unforgeable
  references and that a component can only misuse what it was given. See Mark S. Miller, *Robust
  Composition* (2006), and Dennis and Van Horn, "Programming Semantics for Multiprogrammed
  Computations" (1966).
- **Browser and computer-use agents**, which give a model general control of a browser or desktop:
  Anthropic's computer use, OpenAI's Operator, Google's Project Mariner, and the open-source
  browser-use.
- **Browser automation over MCP**, such as Microsoft's Playwright MCP server, which exposes general
  browser operations as tools.
- **Robotic process automation** (UiPath and others), which scripts fixed workflows against
  application interfaces, traditionally addressed by selectors.
- **Accessibility-tree addressing.** Naming elements by role and accessible name follows Playwright's
  locators and the Testing Library family.
- **The Model Context Protocol**, including its notification that a server's tool list has changed.
