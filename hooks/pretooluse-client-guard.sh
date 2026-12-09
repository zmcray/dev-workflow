#!/usr/bin/env bash
# PreToolUse hook (matcher Bash|mcp__.*), installed once per Mac. Refuses a WRITE to the McRay Group Well
# (project ref below) when the session sits in a client place:
#   - a working folder under ~/Documents/Work/10_Clients/, or
#   - a git repo with a remote in the Absorption-Lab GitHub organization.
# A write is the Supabase connector's SQL (anything but a plain select), migration, edge-function, branch,
# project or notebook tools, a `supabase` / `psql` call, or personal-well/apply.sh, whose input names the ref.
# Reads pass everywhere. When a read cannot be told from a write it is a write.
#
# This hook sees every Bash and connector call in every session, so the first thing it does is look for the
# ref in the raw input: no ref, exit 0 at once, with no JSON parse, no node and no git. Only a call that
# names the ref goes on. Of those, it fails closed: if it cannot tell where the session is, it refuses.
# Exit 2 with a one-line reason on stderr is Claude Code's block.
REF="juzehwpsaxaovgyzbjnk"
payload="$(cat)"
case "$payload" in *"$REF"*) ;; *) exit 0 ;; esac

read -r -d '' SCRIPT <<'NODE'
const fs = require('node:fs')
const path = require('node:path')
const { spawnSync } = require('node:child_process')
const block = why => { process.stderr.write(`Blocked: ${why}\n`); process.exit(2) }
let p
try { p = JSON.parse(fs.readFileSync(0, 'utf8')) } catch { p = null }
if (!p || typeof p !== 'object' || Array.isArray(p)) block('the McRay Group Well is named in a tool call this hook cannot read; refusing.')

const tool = String(p.tool_name ?? '')
const input = p.tool_input && typeof p.tool_input === 'object' ? p.tool_input : {}

// Is it a write? A tool call that only mentions the ref (grep, git commit, another connector) is not.
const WRITE_TOOLS = new Set(['apply_migration', 'deploy_edge_function', 'create_branch', 'delete_branch', 'merge_branch',
  'rebase_branch', 'reset_branch', 'pause_project', 'restore_project', 'create_project', 'create_notebook',
  'delete_notebook', 'run_notebook', 'delete_feedback', 'submit_feedback', 'confirm_cost'])
const SQL_BAD = /\b(insert|update|delete|drop|alter|create|truncate|grant|revoke|merge|copy|vacuum|analyze|call|do|lock|into|refresh|reindex|cluster|comment|set|reset|begin|commit|rollback|execute|prepare|listen|notify|nextval|setval|set_config|dblink|lo_import|lo_export|pg_terminate_backend|pg_cancel_backend|for\s+(update|share|no\s+key\s+update|key\s+share))\b/i
function sqlIsRead(query) {
  if (typeof query !== 'string') return false
  // Drop comments, then quoted strings and identifiers, so keywords inside text do not count and a comment cannot hide a statement.
  const bare = query.replace(/\/\*[\s\S]*?\*\//g, ' ').replace(/--[^\n]*/g, ' ')
    .replace(/'(?:[^']|'')*'/g, "''").replace(/"(?:[^"]|"")*"/g, '""').replace(/\$([A-Za-z_]*)\$[\s\S]*?\$\1\$/g, "''")
  const stmts = bare.split(';').map(s => s.trim()).filter(Boolean)
  if (!stmts.length) return false
  return stmts.every(s => /^\(*\s*select\s+\S/i.test(s) && !SQL_BAD.test(s))
}
let write
if (tool === 'Bash') {
  const cmd = typeof input.command === 'string' ? input.command : ''
  write = /(^|[\s;&|(`'"=\/])(supabase|psql)(\s|$)/.test(cmd) || /apply\.sh(\s|$|["'])/.test(cmd)
} else if (tool.startsWith('mcp__')) {
  const name = tool.split('__').pop()
  if (name === 'execute_sql') write = !sqlIsRead(input.query)
  else write = WRITE_TOOLS.has(name)
} else write = false
if (!write) process.exit(0)

// Where is the session?
const cwd = p.cwd
if (typeof cwd !== 'string' || !cwd) block('the McRay Group Well is being written to and the session folder is unknown; refusing.')
let real
try { real = fs.realpathSync(cwd); if (!fs.statSync(real).isDirectory()) throw 0 } catch { block(`the McRay Group Well is being written to and the session folder (${cwd}) cannot be read; refusing.`) }
const home = process.env.HOME || require('node:os').homedir()
let clients
try { clients = fs.realpathSync(path.join(home, 'Documents', 'Work', '10_Clients')) } catch { clients = path.join(home, 'Documents', 'Work', '10_Clients') }
const under = (child, parent) => { const r = path.relative(parent, child); return r === '' || (!r.startsWith('..') && !path.isAbsolute(r)) }
if (under(real, clients) || under(cwd, path.join(home, 'Documents', 'Work', '10_Clients'))) {
  block('writes to the McRay Group Well are not allowed from a client folder; use a McRay Group session.')
}
const inside = spawnSync('git', ['-C', real, 'rev-parse', '--is-inside-work-tree'], { encoding: 'utf8' })
if (inside.status !== 0) process.exit(0) // not a git repo: not a client repo
const remotes = spawnSync('git', ['-C', real, 'remote', '-v'], { encoding: 'utf8' })
if (remotes.status !== 0) block('the McRay Group Well is being written to and this repo\'s remotes cannot be read; refusing.')
if (/github\.com[:/]+absorption-lab\//i.test(remotes.stdout)) {
  block('writes to the McRay Group Well are not allowed from a client repo; use a McRay Group session.')
}
process.exit(0)
NODE
printf '%s' "$payload" | node -e "$SCRIPT"
exit $?
