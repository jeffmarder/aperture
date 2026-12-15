// The contained agent's entrypoint: read /run/aperture/secrets.json ONCE and delete it, so nothing
// later in the container can read it back; write the MCP config (it carries the MCP token) where only
// this user can read it; then run Claude Code with the controls the broker passed as this container's
// arguments. The Claude credential goes into Claude Code's own environment and nowhere else: never
// argv, never the container's configured env (`podman inspect`).
import { spawn } from 'node:child_process'
import { mkdirSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'

const SECRETS = '/run/aperture/secrets.json'
let s
try { s = JSON.parse(readFileSync(SECRETS, 'utf8')) } catch (e) { console.error(`agent: no readable ${SECRETS}: ${e.message}`); process.exit(78) }
try { unlinkSync(SECRETS) } catch (e) { console.error(`agent: couldn't delete ${SECRETS}: ${e.message}`); process.exit(78) }
if (!(s.claudeToken || s.anthropicApiKey) || !s.mcpToken || !s.mcpUrl || !s.proxyUrl) { console.error('agent: the secrets file is missing a field'); process.exit(78) }

// The MCP relay is the egress's own address on the internal network, reached directly; everything
// else goes through the proxy. Anything else as the MCP host is refused (fail closed).
const mcpHost = (() => { try { return new URL(s.mcpUrl).hostname } catch { return '' } })()
if (!/^10\.90\.0\.(\d{1,3})$/.test(mcpHost)) { console.error('agent: the MCP URL is not on the internal network'); process.exit(78) }
const dir = '/home/node/.aperture'
mkdirSync(dir, { recursive: true, mode: 0o700 })
writeFileSync(`${dir}/mcp.json`, JSON.stringify({ mcpServers: { aperture: { type: 'http', url: s.mcpUrl,
  headers: { Authorization: `Bearer ${s.mcpToken}` } } } }), { mode: 0o600 })

// An allowlisted environment: only what Claude Code needs, plus the credential.
const env = { PATH: process.env.PATH, HOME: '/home/node', LANG: 'C.UTF-8', TERM: 'dumb',
  HTTPS_PROXY: s.proxyUrl, NO_PROXY: mcpHost,
  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1', DISABLE_AUTOUPDATER: '1',
  // all of Claude Code's state (its config file too, not just ~/.claude) in the persisted folder
  CLAUDE_CONFIG_DIR: '/home/node/.claude',
  // either of Claude Code's own sign-ins, as the user configured it: a subscription token or an API key
  ...(s.claudeToken ? { CLAUDE_CODE_OAUTH_TOKEN: s.claudeToken } : { ANTHROPIC_API_KEY: s.anthropicApiKey }) }
s = null

const args = process.argv.slice(2).map((a) => (a === '@MCP_CONFIG' ? `${dir}/mcp.json` : a))
const child = spawn('claude', args, { stdio: 'inherit', env })
for (const sig of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(sig, () => child.kill(sig))
child.on('exit', (code, sig) => process.exit(code ?? (sig ? 128 : 1)))
