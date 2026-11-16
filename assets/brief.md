{{PROJECT}}, worktree `{{WORKTREE}}`, branch `{{BRANCH}}` (on {{BASE}}). Agent name `{{AGENT}}`. Scratch: `{{SCRATCH}}`. Build target: `{{TARGET}}`. This brief is also at `{{BRIEF}}`: re-read it and your `NOTES.md` after a context compaction. (Launched as the `{{IMPL_TYPE}}` agent type, which carries the project's rules; as any other type, read `~/.claude/skills/orchestrate/references/agent-rules.md` and `{{RULES}}` first.)

Do not spawn sub-agents: the cap is small and you are one of the agents; do all work yourself.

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
(what passes before you push: format, lint, the unit tests of what you changed; at most one short end-to-end run of the changed behaviour, named here, once, at the end. The merge gate is the coordinator's, once, at the merge: do not run it. A measurement task names its runs here as the task itself, at one size.)

## Issues
Issues <references> are claimed in your name by the coordinator. Never close an issue or change its claim labels (the coordinator closes them after the merge); add comments only.

## Report
The head; what changed and what owns what now; the tests and which fail on the old code; the local checks and their results; which gate runs the change most needs at the merge; anything deferred, with the issue references.
