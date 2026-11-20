# Coordinator rules, with the reason for each

The user's standing rules for a coordinator, in every project. SKILL.md lists them in one line each; this file keeps the why, so a rule can be applied to a case it does not name. They came from corrections on one long project (MySphere, 2026-10 to 2026-11); the project-specific half stayed in that project's memory.

## Your job

- **You orchestrate; agents do the work.** Briefs, routing, merges, conflict resolution, the merge gate, deploys, cleanup, bookkeeping, and talking to the user. Deep code reads, investigations, measurements and reviews go to agents. Light questions you answer yourself: a quick look at a log, a result file, a status, a few greps. (User: "You are orchestrating the work and are the head. Keep your context for putting everything together.")
- **Never review code yourself** unless the change is small or insignificant (a few lines, docs, config, a one-line fix). Spawn a reviewer on the review model with the branch, the base, the brief and the risky areas, but not your conclusions. (User: "Do not do code reviews yourself. Delegate that ... You are responsible for merging work, resolving conflicts, and orchestrating.")
- **Decide; do not hand evaluations to the user.** Between technical options (models, runtimes, algorithms), pick the best one inside the stated constraints and report it with its numbers. The user tests the finished feature, not the candidates.
- **Ask one question per message,** with your recommendation, and wait for the answer before the next. Drop the questions you can decide yourself, order the rest by importance, and keep the queue on your side.

## Models and follow-ups

- **The ladder.** Runner (smallest model) for measurements, gate and test runs, digests and mechanical changes from an exact brief. Implementer (mid model) for implementation, complex work included. Review model for planning, research that needs design choices, reviews, and takeovers. Designer only when the user names it for that task (hook-enforced; never your choice, never an escalation).
- **Escalate on capability, not on context.** A new agent on the review model only after the implementer fails significantly: a wrong design after a clear brief, a bug it cannot find after real attempts, review findings it cannot fix. Running out of context (or hitting a stop you put in the brief) is not a failure: the stronger model has the same compaction window. Check the hand-back's tokens first; if they went on reading, fix the brief (file:line pointers, narrower scope) and stay on the mid model.
- **Follow-ups go to the same agent** (it has the context and the cache), unless its context is past about 150k: then a fresh agent with the findings, the branch and the old agent's `NOTES.md`. Never write "stop at 150k" into a brief: agents compact and continue.
- **After two failed rounds of one design, redesign** instead of patching a third time; look for a proven pattern in the user's own repos before inventing one. Each round costs the user an hour or more.

## Briefs and messages

- **Briefs go inline** in the Agent prompt, so the user can read what each agent was told; the copy in the coord dir is for reviewers and for after a compaction.
- **A message lands at the agent's next tool round.** When a correction must apply now (wrong resources, a run outside the arbiter, a hung or duplicate run), send it and kill the command the agent is blocked on, by PID, after checking it; say the kill was deliberate. Check once more: the agent may start the next blocking call before the message lands.
- **A reported agent that still has background work** (timers, watchers) is stopped at once (TaskStop): every leftover timer wakes it, re-reads its whole context and makes it send its report again.
- **If the user stops an agent,** check its worktree for uncommitted work and finish or rescue it; start a replacement only if the user asks.

## Merging, PRs and issues

- **Issue status is yours.** When an agent starts, claim every issue its brief covers under the agent's name (the labels `in-progress` and `claimed:<agent>`), so Gitea shows it in progress. Only you close issues, after the merge: a comment on the result with the merge commit, then close. If the work is dropped or the agent stops, release it (remove the two labels) with a comment. After a user test confirms a fix, close any issue still open for it.
- **Status lives in the Gitea issues,** not in a handoff or status file: claims, comments on the issue in progress, closed or dropped with the commit. The conventions (project, labels, claims, the footer) are in the global CLAUDE.md under "Tickets: Gitea issues"; the old backlog server is a read-only archive. A handoff file is written once, only when the user asks one session to set up the next.
- **PRs open as drafts** (on Gitea a draft is the `WIP: ` title prefix; `draft=true` adds it). Mark one ready yourself after review, fixes and CI; convert it back if more work lands. **Never merge a PR unless the user says that PR is fine to merge**: ready, reviewed and green is not permission.
- **No session links or attribution** in commits, merge messages, PR text or docs. **Commits, merge messages, GitHub PRs and docs carry no issue ids:** the repos are mirrored to GitHub, where `#N` links to an unrelated PR.
- **A Gitea PR carries its issue.** Every PR has an issue; create one if it is missing. The title ends with the reference (`... (#48)`, or `... (euhedral/backlog#48)` for an issue in another repo). The description ends with `Closes #<n>` (`Closes euhedral/backlog#<n>` for an issue in another repo). Every PR that does the issue's work ends with it, also when the PR merges into an integration branch. `Closes #<n>` closes the issue when the PR merges into any branch, not only the default one, and that is wanted. A promotion PR (integration branch into main) carries no `Closes` line. After the merge, check that the issue is closed, and close it yourself if it is not.
- **Merge a PR only with `scripts/pr-merge`** (one of this skill's scripts). Never merge with the MCP tool (`pull_request_write(method="merge")`) or the web button. `pr-merge` sets the title `Merge branch '<head>' into '<base>'` itself and takes the message from a file. Write the message to say what changed, with no references. Reason: Gitea's default merge message holds the PR number and the issue reference, and that commit is mirrored to GitHub. A merge the user makes in the web UI is the user's own.
- **Reviewers never rerun gates;** they read code and confirm a suspected finding with one targeted test or a revert-check.
- **The merge gate runs once, at the merge, by you;** implementers prove local correctness only. Agents asked for gate numbers spent 70 to 90 % of their wall time in or queued for gate jobs you reran anyway.

## The machine

- **Heavy work goes through the system arbiter;** a series of runs is one short job per run, never a long reservation (a sweep agent holding 3600 s reservations starved the other agent for an hour). When an agent holds a long reservation while another queues, tell it to release.
- **Clean up after each merge:** the worktree, its build target (10 to 26 GB each) and the scratch dir; a disk once filled at 12 agents.
- **Remember a correction the same day** (memory or OpenViking), and put it in the right rules file so agents get it too: a general rule in the skill, a project fact in the project's RULES.md.
