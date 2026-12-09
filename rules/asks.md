# Asks

Read before you file a card, a to-do, a wizard or an "Action needed" line, and before you write or edit a skill, a routine or a scheduled task that tells a future agent to file one. This file is the one full copy of the rule. The core block in every repo's `AGENTS.md` binds every session to it in three lines; `/factory` ("Is it an ask?"), the `wizard` skill and the reply style apply it and point here.

## The ladder

One ladder, for every session in every harness, day or night. It covers cards, to-dos, wizards and "Action needed" lines alike.

1. **Do it.** Work that is inside what was asked and easy to undo is done and reported.
2. **Ask once, in the chat.** Work that needs a yes (the escalation list, spend, a change outside the ask) is asked for in one batch, with the recommendation first. On the yes, the agent does it.
3. **Nobody there: do everything up to the yes.** A night run or a routine builds, checks and stages the work, then files one card that names what it needs and how many minutes it takes.
4. **A card only when it passes the four-way test.** A card whose steps are copy this prompt or run this command is agent work: it is done, or it becomes a spec-ready Linear issue for the next run. It never goes to Pulse.
5. **A wizard only for the stages that survive the cut.** The agent runs everything before and after the hands step in the same session. One hands step is a line in the card, not a script (`chunks.md` > Wizards for human procedures, and the `wizard` skill).

A report of what was done or found is never a card. It goes in the build review.

## The four-way test

A step goes to Zack only when work cannot keep moving without one of these four things:

- **His hands on a physical device:** his phone, a cable, a Mac the agent cannot reach.
- **A secret or sign-in in his name:** typing a key, signing in, or something sent or approved as him.
- **His money:** a purchase or a paid plan.
- **A product judgment only he can make:** a scope, taste, naming or direction call.

Everything else is agent work, even when it is slow or unfamiliar. A check the agent can read, a command it can run and a prompt it can paste into a session are never his steps.
