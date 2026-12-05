{{PROJECT}}: **code review of `{{BRANCH}}`** (`{{BASE}}..{{HEAD}}`). Agent name `{{AGENT}}`. Scratch: `{{SCRATCH}}` (your worktree, if you build, goes inside it). This brief is also at `{{BRIEF}}`: re-read it (the project's rules are at its end) after a context compaction. Your own worktree if you build (never the implementer's); defer findings as Gitea issues with the footer line ``- created-by: `{{AGENT}}` ``. Read the diff with `git fetch gitea && git diff gitea/{{BASE}}..gitea/{{BRANCH}}`. Review the code, not the claims.

**Scope:** user-visible correctness (crashes, hangs, leaks, wrong output, lost work, a dropped guarantee) and the project's binding rules. Not micro-optimization.

## The claims (the implementer's, verbatim)
-

## The rules that bind this change
-

## Look for
1. (where this change could hurt a user: lifecycle, ownership, ordering, leaks, a guarantee removed)
2.
3. **Tests:** do they fail on the old code (revert-check at least one)? Deterministic?

## Rules
Read code, plus at most a few targeted tests; never rerun the implementer's gates. Heavy commands through the project's prefix. Scratch in your own dir.

## Report back
Findings ranked HIGH/MED/LOW, each with file:line, the scenario and a fix; say which you confirmed and how. Your answers to the numbered items. Fit to merge or not (and what must be fixed first). Issues added (references). Whether your worktree and target are deleted.

{{PROJECT_RULES}}
