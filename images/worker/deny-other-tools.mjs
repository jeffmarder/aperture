// PreToolUse hook for the contained agent: the last line of defence. Any tool that isn't one of
// Aperture's MCP tools is refused (exit 2 blocks the call and tells the model why). Reads the hook's
// JSON on stdin.
let input = ''
process.stdin.on('data', (d) => { input += d })
process.stdin.on('end', () => {
  let tool = '?'
  try { tool = JSON.parse(input).tool_name ?? '?' } catch { /* unparseable: refuse */ }
  if (/^mcp__aperture__[a-z0-9_]+$/.test(tool)) process.exit(0)
  process.stderr.write(`There is no ${tool} tool here: only the Aperture tools exist.`)
  process.exit(2)
})
