{{PROJECT}}: **design `{{TASK}}`**. Agent name `{{AGENT}}`. Worktree `{{WORKTREE}}`, branch `{{BRANCH}}` (on {{BASE}}). Scratch: `{{SCRATCH}}`. This brief is also at `{{BRIEF}}`: re-read it (the project's rules are at its end) and your `NOTES.md` after a context compaction.

(The worktree and branch above exist only if `new-task.sh {{TASK}}` was run first; a design brief needs it.)

## The problem
(what the user wants to be true; why the current code does not do it)

## The facts
(file:line, measured numbers, the existing docs to read first, what was ruled out)

## Constraints
(the user's binding rules, budgets, what must not change)

## The doc
(where in the repo the design goes and in what style; numbered build steps each small enough for one implementer, with what each step's review must check)

## Report
(the design in plain terms, the decisions that matter, the questions left for the user, the branch and the path of the doc; at most 500 words)

{{PROJECT_RULES}}
