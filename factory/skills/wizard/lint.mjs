#!/usr/bin/env node
// Wizard lint: fails a stage that hands the person agent work.
//
//   node lint.mjs <wizard.sh>...
//
// A stage is every line from one `stage "<title>"` call to the next (or to the end of the file).
// Comment lines are ignored. Three kinds of stage fail, each named with its number and title:
//
//   paste-a-query       the person pastes SQL or a query somewhere and reads back the result
//   confirm-a-fact      the person is asked to confirm a fact an agent can read
//                       (a PR merged, an issue Done, a check green, a setting on)
//   run-another-wizard  the stage only tells the person to run another wizard
//
// It is a heuristic on the stage text. It may miss a case, and it is written so that it does not
// fail a stage that needs hands: a secret typed silently, a vendor screen, a sign-in, a consent
// screen. Exit 0 when every file passes, 1 when any stage fails, 2 on a usage or read error.
import { readFileSync } from 'node:fs'
import { basename } from 'node:path'

const STAGE_CALL = /^\s*stage\s+(["'])(.*?)\1/

// paste-a-query: a query to paste or run, or a query editor to work in, or (in a stage that is
// about a query) a result to read back. "Never run the SQL test on production" is a warning, not
// a step, and passes. So do a URL's "query parameter" or "query string", and a result read back
// from anything else (a phone app's answer, a page's message).
const NOT = '(?<!\\b(?:never|not|don.t|no)\\s+)'
const QUERY = 'quer(y|ies)(?!\\s+(param(eter)?s?|strings?)\\b)'
const PASTE_QUERY = [
  new RegExp(`${NOT}\\b(paste|run|copy|type)\\b(?!\\s+(no|none)\\b)[^.!?]{0,40}\\b(sql|${QUERY})\\b`, 'i'),
  new RegExp(`${NOT}\\b(paste|run|returns?|results?|read|add)\\b[^.!?]{0,60}\\b(sql|query) editor\\b|\\b(sql|query) editor\\b[^.!?]{0,60}\\b(paste|run|returns?|results?|read)\\b`, 'i'),
]
const QUERY_WORD = new RegExp(`\\b(sql|${QUERY})\\b`, 'i')
const READ_BACK = /\b(paste|tell me|type|read back|copy back|report)\b[^.!?]{0,30}\b(results?|output|response|what it (returns|says|shows|prints))\b/i

// confirm-a-fact: a thing an agent can read, in a state it can read, asked as a question or
// behind a check verb. A hands step ("Click Merge", "Once the PR is merged, open ...") has neither.
// Not counted: a hint shown only when a check fails (warn, note, stop, die), a checkbox on a
// vendor screen ("Check the Deploy box"), and a setting on the person's own phone or device.
const FACT_SUBJECT = '(PR|PRs|pull request|MCR-\\d+|issue|ticket|migration|deploy|deployment|CI|checks?|build|commit|row|record)'
const FACT_STATE = '(merged|deployed|shipped|done|green|passing|applied|live|closed|exists?|recorded)'
const CONFIRM_FACT = [
  new RegExp(`\\b${FACT_SUBJECT}\\b[^.!?]{0,60}\\b${FACT_STATE}\\b[^.!]{0,40}\\?`, 'i'),
  new RegExp(`\\b(confirm|make sure|check|verify|ensure)\\b[^.!?]{0,40}\\b${FACT_SUBJECT}\\b[^.!?]{0,60}\\b${FACT_STATE}\\b`, 'i'),
  // a setting asked about as a question; "Turn the toggle on" is a hands step and passes
  /\b(is|are)\b[^?]{0,60}\b(settings?|toggles?|options?|flags?)\b[^?]{0,30}\b(on|off|enabled|disabled|set)\s*\?/i,
]
const HINT_LINE = /^\s*(warn|note|stop|die)\b/
const CHECKBOX = /\b(un)?(check|tick)\s+(the\s+)?[^.,;!?]{0,40}?\b(check)?box(es)?\b/gi
const ON_DEVICE = /\b(phone|iphone|ipad|device|watch|simulator)\b/i
function factIn(line) {
  if (HINT_LINE.test(line)) return false
  const text = line.replace(CHECKBOX, ' ')
  return CONFIRM_FACT.some((p, i) => p.test(text) && !(i === 2 && ON_DEVICE.test(text)))
}

// run-another-wizard: a step that runs a wizard script other than this one. A path named as
// provenance ("this replaces scripts/wizards/old.sh") is not a run and passes.
const WIZARD_REF = /\b(?:run|bash|sh|start)\b[^.\n]{0,20}?scripts\/wizards\/([A-Za-z0-9._-]+\.sh)/gi
// What the person does with their own hands in a stage: open a page, type or capture a value.
const HANDS_CALL = /^\s*(open_url|ask|ask_secret|write_env|set_secret|set_var)\b/

// Text pasted somewhere (a heredoc: a launcher prompt, a query) is not an instruction to the
// person, so its lines are kept apart. A heredoc that holds a query still makes the stage about
// a query, so "tell me what it returns" after it fails.
const HEREDOC_START = /<<-?\s*(["']?)([A-Za-z_][A-Za-z0-9_]*)\1/
const SQL_LINE = /^\s*(select|insert|update|delete|with|create|alter|drop)\b/i

function stagesOf(text) {
  const stages = []
  let current = null
  let heredocEnd = null
  for (const raw of text.split('\n')) {
    if (heredocEnd !== null) {
      if (raw.trim() === heredocEnd) heredocEnd = null
      else if (current) current.pasted.push(raw)
      continue
    }
    const open = raw.match(HEREDOC_START)
    if (open && !/^\s*#/.test(raw)) heredocEnd = open[2]
    const m = raw.match(STAGE_CALL)
    if (m) {
      current = { n: stages.length + 1, title: m[2], lines: [raw], pasted: [] }
      stages.push(current)
      continue
    }
    if (!current || /^\s*#/.test(raw)) continue
    current.lines.push(raw)
  }
  return stages
}

function lintStage(stage, self) {
  const found = []
  const firstMatch = (patterns) => {
    for (const line of stage.lines) if (patterns.some((p) => p.test(line))) return line.trim()
    return null
  }
  const aboutQuery =
    stage.lines.some((line) => QUERY_WORD.test(line)) || stage.pasted.some((line) => SQL_LINE.test(line))
  const query = firstMatch(PASTE_QUERY) ?? (aboutQuery ? firstMatch([READ_BACK]) : null)
  if (query) found.push(['paste-a-query', query])
  const fact = stage.lines.find(factIn)
  if (fact) found.push(['confirm-a-fact', fact.trim()])
  const other = stage.lines.find((line) => [...line.matchAll(WIZARD_REF)].some((m) => m[1] !== self))
  if (other && !stage.lines.some((line) => HANDS_CALL.test(line))) found.push(['run-another-wizard', other.trim()])
  return found
}

const files = process.argv.slice(2)
if (files.length === 0) {
  process.stderr.write('usage: node lint.mjs <wizard.sh>...\n')
  process.exit(2)
}
let failed = false
let broken = false
for (const file of files) {
  let text
  try {
    text = readFileSync(file, 'utf8')
  } catch (error) {
    process.stderr.write(`${file}: cannot read (${error.code ?? error.message})\n`)
    broken = true
    continue
  }
  const stages = stagesOf(text)
  const problems = stages.flatMap((stage) =>
    lintStage(stage, basename(file)).map(([rule, line]) => `${file}: stage ${stage.n} "${stage.title}": ${rule}: ${line}`),
  )
  if (problems.length) {
    failed = true
    process.stdout.write(problems.join('\n') + '\n')
  } else {
    process.stdout.write(`${file}: ok${stages.length ? '' : ' (no stage() calls found, nothing to lint)'}\n`)
  }
}
process.exit(broken ? 2 : failed ? 1 : 0)
