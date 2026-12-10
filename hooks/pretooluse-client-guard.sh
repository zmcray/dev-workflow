#!/usr/bin/env bash
# PreToolUse hook (matcher Bash|mcp__.*), installed once per Mac. Refuses a WRITE to the Personal Well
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
if (!p || typeof p !== 'object' || Array.isArray(p)) block('the Personal Well is named in a tool call this hook cannot read; refusing.')

const tool = String(p.tool_name ?? '')
const input = p.tool_input && typeof p.tool_input === 'object' ? p.tool_input : {}

// Is it a write? Anything that names the ref is a write unless it is clearly a read.
const WRITE_TOOLS = new Set(['apply_migration', 'deploy_edge_function', 'create_branch', 'delete_branch', 'merge_branch',
  'rebase_branch', 'reset_branch', 'pause_project', 'restore_project', 'create_project', 'create_notebook',
  'delete_notebook', 'run_notebook', 'delete_feedback', 'submit_feedback', 'confirm_cost'])
const READ_TOOL = /^(list_|get_)|^(search_docs|query_logs|generate_typescript_types)$/
const SAFE_FN = new Set(['count', 'sum', 'avg', 'min', 'max', 'lower', 'upper', 'coalesce', 'nullif', 'now', 'length', 'substr', 'substring',
  'trim', 'round', 'abs', 'cast', 'extract', 'date_trunc', 'to_char', 'concat', 'greatest', 'least', 'array_agg', 'string_agg', 'jsonb_agg',
  'json_agg', 'jsonb_build_object', 'json_build_object', 'row_number', 'rank', 'dense_rank', 'exists', 'in', 'any', 'all', 'over', 'filter',
  'from', 'join', 'on', 'and', 'or', 'not', 'as', 'where', 'select', 'by', 'using', 'when', 'then', 'else', 'case', 'limit', 'offset',
  'union', 'intersect', 'except', 'values', 'between', 'distinct', 'having', 'group', 'order', 'left', 'right', 'inner', 'outer', 'cross',
  'lateral', 'with', 'at', 'is', 'like', 'ilike', 'similar', 'interval', 'date', 'timestamp', 'timestamptz', 'varchar', 'text', 'int', 'integer', 'numeric'])
const SQL_BAD = /\b(insert|update|delete|drop|alter|create|truncate|grant|revoke|merge|copy|vacuum|analyze|call|do|lock|into|refresh|reindex|cluster|comment|set|reset|begin|commit|rollback|execute|prepare|listen|notify|for\s+(update|share|no\s+key\s+update|key\s+share))\b/i
// One left-to-right pass blanks comments, strings, quoted identifiers and dollar quotes. Unbalanced means unreadable.
function blank(q) {
  let out = '', i = 0
  while (i < q.length) {
    const c = q[i], two = q.substr(i, 2)
    if (two === '--') { const j = q.indexOf('\n', i); if (j < 0) { i = q.length } else i = j; out += ' '; continue }
    if (two === '/*') {
      let depth = 1, j = i + 2
      while (j < q.length && depth) { if (q.substr(j, 2) === '/*') { depth++; j += 2 } else if (q.substr(j, 2) === '*/') { depth--; j += 2 } else j++ }
      if (depth) return null
      i = j; out += ' '; continue
    }
    if (c === "'" || c === '"') {
      const esc = c === "'" && i > 0 && /[eE]/.test(q[i - 1]) && !/\w/.test(q[i - 2] ?? ' ')
      let j = i + 1, ok = false
      while (j < q.length) {
        if (esc && q[j] === '\\') { j += 2; continue }
        if (q[j] === c) { if (q[j + 1] === c) { j += 2; continue } ok = true; break }
        j++
      }
      if (!ok) return null
      i = j + 1; out += c === "'" ? "''" : '""'; continue
    }
    if (c === '$') {
      const m = /^\$([A-Za-z_][A-Za-z_0-9]*)?\$/.exec(q.slice(i))
      if (m) { const j = q.indexOf(m[0], i + m[0].length); if (j < 0) return null; i = j + m[0].length; out += "''"; continue }
    }
    out += c; i++
  }
  return out
}
function sqlIsRead(query) {
  if (typeof query !== 'string') return false
  const bare = blank(query)
  if (bare === null) return false
  const stmts = bare.split(';').map(s => s.trim()).filter(Boolean)
  if (!stmts.length) return false
  return stmts.every(s => {
    if (!/^\(*\s*select\s+\S/i.test(s) || SQL_BAD.test(s)) return false
    for (const m of s.matchAll(/([A-Za-z_][\w.$]*)\s*\(/g)) if (m[1].includes('.') || !SAFE_FN.has(m[1].toLowerCase())) return false
    return true
  })
}
const BASH_READ = new Set(['grep', 'rg', 'cat', 'echo', 'printf', 'ls', 'head', 'tail', 'wc', 'jq', 'git', 'sed', 'awk', 'find', 'cd', 'test', 'true', 'diff', 'sort', 'uniq', 'cut', 'tr', 'xargs-none'])
function bashIsRead(cmd) {
  if (/\$\(|`|<\(|>/.test(cmd)) return false
  return cmd.split(/[;&|\n]+/).map(s => s.trim()).filter(Boolean).every(seg => {
    const words = seg.split(/\s+/).filter(w => !/^\w+=/.test(w))
    return words.length > 0 && BASH_READ.has(words[0])
  })
}
let write
if (tool === 'Bash') write = !bashIsRead(typeof input.command === 'string' ? input.command : '')
else if (tool.startsWith('mcp__')) {
  const name = tool.split('__').pop()
  const addressed = [input.project_id, input.project_ref, input.ref, input.projectId].includes('juzehwpsaxaovgyzbjnk')
  if (name === 'execute_sql') write = !sqlIsRead(input.query)
  else if (WRITE_TOOLS.has(name)) write = true
  else write = addressed && !READ_TOOL.test(name)
} else write = false
if (!write) process.exit(0)

// Where is the session?
const cwd = p.cwd
if (typeof cwd !== 'string' || !cwd) block('the Personal Well is being written to and the session folder is unknown; refusing.')
let real
try { real = fs.realpathSync(cwd); if (!fs.statSync(real).isDirectory()) throw 0 } catch { block(`the Personal Well is being written to and the session folder (${cwd}) cannot be read; refusing.`) }
const home = process.env.HOME || require('node:os').homedir()
let clients
try { clients = fs.realpathSync(path.join(home, 'Documents', 'Work', '10_Clients')) } catch { clients = path.join(home, 'Documents', 'Work', '10_Clients') }
const under = (child, parent) => { const r = path.relative(parent, child); return r === '' || (!r.startsWith('..') && !path.isAbsolute(r)) }
const lc = x => x.toLowerCase()
if (under(lc(real), lc(clients)) || under(lc(cwd), lc(path.join(home, 'Documents', 'Work', '10_Clients')))) {
  block('writes to the Personal Well are not allowed from a client folder; use a session outside client folders and repos.')
}
const inside = spawnSync('git', ['-C', real, 'rev-parse', '--is-inside-work-tree'], { encoding: 'utf8' })
if (inside.status !== 0) {
  if (/not a git repository/i.test(inside.stderr)) process.exit(0) // not a repo: not a client repo
  block('the Personal Well is being written to and git cannot say whether this folder is a client repo; refusing.')
}
const remotes = spawnSync('git', ['-C', real, 'remote', '-v'], { encoding: 'utf8' })
if (remotes.status !== 0) block('the Personal Well is being written to and this repo\'s remotes cannot be read; refusing.')
if (/(?:@[^\s:\/]+[:\/]|:\/\/[^\s\/]+\/)absorption-lab\//i.test(remotes.stdout)) {
  block('writes to the Personal Well are not allowed from a client repo; use a session outside client folders and repos.')
}
process.exit(0)
NODE
command -v node >/dev/null 2>&1 || { echo "Blocked: node is missing, so the Personal Well guard cannot run; refusing." >&2; exit 2; }
printf '%s' "$payload" | node -e "$SCRIPT"
exit $?
