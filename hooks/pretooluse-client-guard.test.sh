#!/usr/bin/env bash
# Tests hooks/pretooluse-client-guard.sh: writes to the McRay Group Well are refused from client places
# (a folder under ~/Documents/Work/10_Clients/, a git repo with a remote in the Absorption-Lab org), and
# everything else passes. HOME is a temp dir, so the folder names below are invented.
set -euo pipefail
export HOOK="$(cd "$(dirname "$0")" && pwd)/pretooluse-client-guard.sh"
export HOOK_TEST_FILE="$(cd "$(dirname "$0")" && pwd)/pretooluse-client-guard.test.sh"
node <<'NODE'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { spawnSync } = require('node:child_process')
const hook = process.env.HOOK
assert.ok(fs.existsSync(hook), 'pretooluse-client-guard.sh must exist')
assert.ok(fs.statSync(hook).mode & 0o111, 'the hook must be executable')
const REF = 'juzehwpsaxaovgyzbjnk'
const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'client-guard-')))
const home = path.join(root, 'home')
const bin = path.join(root, 'bin')
const gitLog = path.join(root, 'git-calls.log')
const dir = (...p) => { const d = path.join(...p); fs.mkdirSync(d, { recursive: true }); return d }
const clientDir = dir(home, 'Documents', 'Work', '10_Clients', 'acme-widgets', 'sub')
const otherDir = dir(home, 'Documents', 'Work', '20_Internal')
const plainDir = dir(root, 'plain')
dir(bin)
// A git wrapper that records every call, so we can prove a pass-through never runs git.
const realGit = spawnSync('sh', ['-c', 'command -v git'], { encoding: 'utf8' }).stdout.trim()
fs.writeFileSync(path.join(bin, 'git'), `#!/bin/sh\necho "$@" >> "${gitLog}"\nexec "${realGit}" "$@"\n`, { mode: 0o755 })
const git = (cwd, ...args) => { const r = spawnSync(realGit, args, { cwd, encoding: 'utf8' }); assert.equal(r.status, 0, r.stderr); return r }
const repo = (name, remote) => {
  const d = dir(root, name, 'deep')
  const top = path.join(root, name)
  git(top, 'init', '-q')
  if (remote) git(top, 'remote', 'add', 'origin', remote)
  return d
}
const orgRepo = repo('repo-https', 'https://github.com/Absorption-Lab/some-build.git')
const orgRepoSsh = repo('repo-ssh', 'git@github.com:absorption-lab/another.git')
const orgSecond = (() => { const d = repo('repo-second', 'https://github.com/zmcray/own.git'); git(path.join(root, 'repo-second'), 'remote', 'add', 'client', 'ssh://git@github.com/ABSORPTION-LAB/x.git'); return d })()
const ownRepo = repo('repo-own', 'https://github.com/zmcray/dev-workflow.git')
const lookalike = repo('repo-lookalike', 'https://github.com/Absorption-Lab-Tools/x.git')
const noRemote = repo('repo-none', null)

const run = (payload, { raw } = {}) => {
  fs.rmSync(gitLog, { force: true })
  const r = spawnSync(hook, [], {
    input: raw ?? JSON.stringify(payload), encoding: 'utf8', timeout: 20000, cwd: root,
    env: { ...process.env, HOME: home, PATH: `${bin}:${process.env.PATH}` },
  })
  return { status: r.status, stderr: r.stderr, git: fs.existsSync(gitLog) }
}
const mcp = (tool, input, cwd) => ({ tool_name: `mcp__abc123__${tool}`, tool_input: input, cwd })
const sql = (query, cwd, project_id = REF) => mcp('execute_sql', { project_id, query }, cwd)
const bash = (command, cwd) => ({ tool_name: 'Bash', tool_input: { command }, cwd })
const blocked = (name, payload, opts) => { const r = run(payload, opts); assert.equal(r.status, 2, `${name}: expected a block, got ${r.status}`); assert.equal(r.stderr.trim().split('\n').length, 1, `${name}: the reason is one line`); assert.ok(r.stderr.trim().length > 10, `${name}: has a reason`) }
const allowed = (name, payload, opts) => { const r = run(payload, opts); assert.equal(r.status, 0, `${name}: expected a pass, got ${r.status}: ${r.stderr}`); return r }

// 1. Fast pass-through: no ref in the input, so exit 0 and git never runs, wherever the session is.
for (const cwd of [clientDir, orgRepo, plainDir]) {
  for (const [name, p] of Object.entries({
    bash: bash('ls -la && git status', cwd),
    read: { tool_name: 'Read', tool_input: { file_path: '/etc/hosts' }, cwd },
    edit: { tool_name: 'Edit', tool_input: { file_path: '/tmp/x', old_string: 'a', new_string: 'b' }, cwd },
    otherSql: sql('update t set a = 1', cwd, 'zzzzzzzzzzzzzzzzzzzz'),
    cli: bash('supabase db push --project-ref zzzzzzzzzzzzzzzzzzzz', cwd),
  })) {
    const r = allowed(`pass-through ${name} in ${cwd}`, p)
    assert.equal(r.git, false, `pass-through ${name} must not run git`)
  }
}
allowed('garbage without the ref passes', null, { raw: 'not json at all' })
allowed('empty stdin passes', null, { raw: '' })

// 2. Client folder: writes naming the ref are refused.
blocked('sql update', sql('update notes set body = 1', clientDir))
blocked('sql insert in a subfolder', sql("insert into notes values ('a')", path.join(clientDir, '..')))
blocked('the folder itself', sql('delete from notes', path.join(home, 'Documents', 'Work', '10_Clients')))
blocked('migration', mcp('apply_migration', { project_id: REF, name: 'x', query: 'create table t(a int)' }, clientDir))
blocked('edge function', mcp('deploy_edge_function', { project_id: REF, name: 'f', files: [] }, clientDir))
blocked('branch tool', mcp('create_branch', { project_id: REF, name: 'b' }, clientDir))
blocked('supabase cli', bash(`supabase db push --project-ref ${REF}`, clientDir))
blocked('supabase cli chained', bash(`cd x && supabase link --project-ref ${REF}`, clientDir))
blocked('curl to the management API', bash(`curl -X POST https://api.supabase.com/v1/projects/${REF}/database/query -d x`, clientDir))
blocked('apply.sh then ref', bash(`bash personal-well/apply.sh; echo ${REF}`, clientDir))
blocked('quote-split psql', bash(`ps""ql -h db.${REF}.supabase.co`, clientDir))
blocked('node script', bash(`node push.js ${REF}`, clientDir))
blocked('piped into psql', bash(`echo x | psql ${REF}`, clientDir))
blocked('ssh-port remote', sql('update t set a=1', repo('repo-sshport', 'ssh://git@ssh.github.com:443/Absorption-Lab/x')))
blocked('host alias remote', sql('update t set a=1', repo('repo-alias', 'git@github-abs:Absorption-Lab/x.git')))
blocked('wrong-case folder', sql('update t set a=1', clientDir.replace('10_Clients', '10_clients').replace('Documents', 'documents')))
blocked('comment hidden by string', sql("select '--'; drop table t; select '--'", clientDir))
blocked('dollar quote trick', sql("select $$a'$$; drop table t; select $$'$$", clientDir))
blocked('unbalanced quote', sql("select 'abc", clientDir))
blocked('cron function', sql("select cron.schedule('x','* * * * *','delete from t')", clientDir))
blocked('http function', sql("select net.http_post('http://x')", clientDir))
blocked('pg_notify function', sql("select pg_notify('a','b')", clientDir))
blocked('unknown write tool addressed by ref', mcp('update_storage_config', { project_id: REF }, clientDir))
blocked('apply.sh', bash(`bash personal-well/apply.sh ${REF}`, clientDir))
blocked('apply.sh by path', bash(`~/Developer/mcray-os/personal-well/apply.sh --ref ${REF}`, clientDir))
// 3. Client repo, by remote, in any folder.
blocked('org repo https', sql('update notes set a = 1', orgRepo))
blocked('org repo ssh, lowercase org', sql('update notes set a = 1', orgRepoSsh))
blocked('org repo second remote', sql('update notes set a = 1', orgSecond))
blocked('org repo supabase cli', bash(`supabase migration up --project-ref ${REF}`, orgRepo))
// 4. Anywhere else, writes pass (and the lookalike org is not the org).
for (const [name, cwd] of Object.entries({ plainDir, otherDir, ownRepo, lookalike, noRemote })) {
  allowed(`write from ${name}`, sql('update notes set a = 1', cwd))
  allowed(`cli from ${name}`, bash(`supabase db push --project-ref ${REF}`, cwd))
  allowed(`apply.sh from ${name}`, bash(`bash personal-well/apply.sh ${REF}`, cwd))
}
// 5. Reads pass everywhere.
for (const cwd of [clientDir, orgRepo]) {
  for (const q of ['select * from notes', '  SELECT count(*) from notes;', '-- a comment\nselect 1', '/* c */ select 1', 'select 1; select 2', "select 'delete from x' as s"]) allowed(`select ${JSON.stringify(q)}`, sql(q, cwd))
  for (const t of ['list_tables', 'list_migrations', 'list_extensions', 'get_advisors', 'get_project', 'query_logs', 'generate_typescript_types', 'list_edge_functions', 'get_edge_function', 'search_docs']) allowed(t, mcp(t, { project_id: REF }, cwd))
}
// 6. When a read cannot be told from a write, it is a write.
for (const q of ['with d as (delete from t returning *) select * from d', 'select 1; drop table t', 'select * into copy from t', 'select 1 /* x */; /* y */ update t set a=1',
  '-- select\nupdate t set a = 1', 'select nextval(\'s\')', 'select * from t for update', 'explain analyze update t set a = 1', 'do $$ begin delete from t; end $$', 'truncate t', 'grant all on t to x', 'select', '', 'vacuum', 'copy t from program \'x\'']) {
  blocked(`ambiguous ${JSON.stringify(q)}`, sql(q, clientDir))
}
blocked('sql tool with no query', mcp('execute_sql', { project_id: REF }, clientDir))
blocked('non-string query', mcp('execute_sql', { project_id: REF, query: { a: 1 } }, clientDir))
// 7. Things that merely mention the ref are not writes to the Well.
allowed('grep for the ref', bash(`grep -rn ${REF} docs/`, clientDir))
allowed('read-only pipeline', bash(`cat notes.md | grep ${REF} | wc -l`, clientDir))
allowed('git commit mentioning the ref', bash(`git commit -m "note ${REF}"`, clientDir))
allowed('another connector naming the ref', { tool_name: 'mcp__linear__save_comment', tool_input: { body: `the well is ${REF}` }, cwd: clientDir })
allowed('count select', sql('select count(*) from notes where a in (1,2)', clientDir))
allowed('Write of a file naming the ref', { tool_name: 'Write', tool_input: { file_path: '/x', content: REF }, cwd: clientDir })
// 8. Fail closed: a call naming the ref where the hook cannot tell where the session is.
blocked('no cwd', { tool_name: 'Bash', tool_input: { command: `supabase db push --project-ref ${REF}` } })
blocked('cwd missing on disk', sql('update t set a = 1', path.join(root, 'gone')))
blocked('cwd not a string', sql('update t set a = 1', 42))
blocked('malformed JSON naming the ref', null, { raw: `{"tool_name": "Bash", "tool_input": {"command": "supabase ${REF}"` })
blocked('JSON array naming the ref', null, { raw: JSON.stringify([REF]) })
// A read with no known cwd still passes: nothing to leak.
allowed('read with no cwd', { tool_name: 'mcp__abc__list_tables', tool_input: { project_id: REF } })

// 9. The hook names no client. Any folder name under the real 10_Clients folder must be absent from the hook and this test.
const real = path.join(os.userInfo().homedir, 'Documents', 'Work', '10_Clients')
const names = fs.existsSync(real) ? fs.readdirSync(real).filter(n => !n.startsWith('.') && n.length > 2) : []
for (const file of [hook, process.env.HOOK_TEST_FILE]) {
  const text = fs.readFileSync(file, 'utf8').toLowerCase()
  for (const n of names) assert.ok(!text.includes(n.toLowerCase()), `${path.basename(file)} must not name a client (${names.length} client folders checked)`)
}
console.log(`ok: pretooluse-client-guard (${names.length} real client folder names checked against the hook)`)
fs.rmSync(root, { recursive: true, force: true })
NODE
