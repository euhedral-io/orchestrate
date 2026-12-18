{{PROJECT}}, worktree `{{WORKTREE}}`, branch `{{BRANCH}}` (on {{BASE}}). Agent name `{{AGENT}}`. Scratch: `{{SCRATCH}}`. Build target: `{{TARGET}}`. This brief is also at `{{BRIEF}}`: re-read it (the project's rules are at its end) and your `NOTES.md` after a context compaction.

If your harness did not load the general agent rules into your system prompt (e.g. you were not launched as a pre-configured `orch-*` role), read `{{AGENT_RULES}}` first: it holds the rules every agent follows.

## Goal
(one or two sentences: what the user would notice)

## The facts
(file:line, measured numbers, the issues' descriptions; what was ruled out)

## Do
1.

## Don't
(the nearby temptations: no changes to X, no speed tuning, no new locks)

## Tests
(each new test fails on the old code where that makes sense; say which)

## Local checks
(what passes before you push: format and lint of what you touched, the tests you added or changed, by name, never a whole suite (CI runs it); at most one short end-to-end run of the changed behavior, named here, once, at the end. The merge gate is the coordinator's, once, at the merge: do not run it. A measurement task names its runs here as the task itself, at one size.)

## Issues
Issues <references> are claimed in your name by the coordinator.

## Report
The head; what changed and what owns what now; the tests and which fail on the old code; the local checks and their results; which gate runs the change most needs at the merge; anything deferred, with file:line, scenario and fix.

{{PROJECT_RULES}}
