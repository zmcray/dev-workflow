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
// about a query) a result to read back. "Never run the SQL test on production" and "Run no other
// statement" are warnings, not steps, and pass. A result read back from anything else (a phone
// app's answer, a page's message) is not a query and passes.
const NOT = '(?<!\\b(?:never|not|don.t|no)\\s+)'
const PASTE_QUERY = [
  new RegExp(`${NOT}\\b(paste|run|copy|type)\\b(?!\\s+(no|none)\\b)[^.!?]{0,40}\\b(sql|quer(y|ies)|statements?)\\b`, 'i'),
  new RegExp(`${NOT}\\b(paste|run|returns?|results?|read|add)\\b[^.!?]{0,60}\\b(sql|query) editor\\b|\\b(sql|query) editor\\b[^.!?]{0,60}\\b(paste|run|returns?|results?|read)\\b`, 'i'),
]
const QUERY_WORD = /\b(sql|quer(y|ies))\b/i
const READ_BACK = /\b(paste|tell me|type|read back|copy back|report)\b[^.!?]{0,30}\b(results?|output|response|what it (returns|says|shows|prints))\b/i

// confirm-a-fact: a thing an agent can read, in a state it can read, asked as a question or
// behind a check verb. A hands step ("Click Merge", "Once the PR is merged, open ...") has neither.
const FACT_SUBJECT = '(PR|PRs|pull request|MCR-\\d+|issue|ticket|migration|deploy|deployment|CI|checks?|build|commit|row|record)'
const FACT_STATE = '(merged|deployed|shipped|done|green|passing|applied|live|closed|exists?|recorded)'
const CONFIRM_FACT = [
  new RegExp(`\\b${FACT_SUBJECT}\\b[^.!?]{0,60}\\b${FACT_STATE}\\b[^.!]{0,40}\\?`, 'i'),
  new RegExp(`\\b(confirm|make sure|check|verify|ensure)\\b[^.!?]{0,40}\\b${FACT_SUBJECT}\\b[^.!?]{0,60}\\b${FACT_STATE}\\b`, 'i'),
  // a setting asked about as a question; "Turn the toggle on" is a hands step and passes
  /\b(is|are)\b[^?]{0,60}\b(settings?|toggles?|options?|flags?)\b[^?]{0,30}\b(on|off|enabled|disabled|set)\s*\?/i,
]

// run-another-wizard: a reference to a wizard script other than this one.
const WIZARD_REF = /scripts\/wizards\/([A-Za-z0-9._-]+\.sh)/g
// What the person does with their own hands in a stage: open a page, type or capture a value.
const HANDS_CALL = /^\s*(open_url|ask|ask_secret|write_env|set_secret|set_var)\b/

function stagesOf(text) {
  const stages = []
  let current = null
  for (const raw of text.split('\n')) {
    const m = raw.match(STAGE_CALL)
    if (m) {
      current = { n: stages.length + 1, title: m[2], lines: [raw] }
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
  const aboutQuery = stage.lines.some((line) => QUERY_WORD.test(line))
  const query = firstMatch(PASTE_QUERY) ?? (aboutQuery ? firstMatch([READ_BACK]) : null)
  if (query) found.push(['paste-a-query', query])
  const fact = firstMatch(CONFIRM_FACT)
  if (fact) found.push(['confirm-a-fact', fact])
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
  const problems = stagesOf(text).flatMap((stage) =>
    lintStage(stage, basename(file)).map(([rule, line]) => `${file}: stage ${stage.n} "${stage.title}": ${rule}: ${line}`),
  )
  if (problems.length) {
    failed = true
    process.stdout.write(problems.join('\n') + '\n')
  } else {
    process.stdout.write(`${file}: ok\n`)
  }
}
process.exit(broken ? 2 : failed ? 1 : 0)
