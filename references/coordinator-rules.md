# Coordinator rules, with the reason for each

The user's standing rules for a coordinator, in every project. SKILL.md lists them in one line each; this file keeps the why, so a rule can be applied to a case it does not name. They came from corrections on one long project (MySphere, 2026-10 to 2026-11); the project-specific half stayed in that project's memory.

## Your job

- **You orchestrate; agents do the work.** Briefs, routing, merges, conflict resolution, the merge gate, deploys, cleanup, bookkeeping, and talking to the user. Deep code reads, investigations, measurements and reviews go to agents. Light questions you answer yourself: a quick look at a log, a result file, a status, a few greps. (User: "You are orchestrating the work and are the head. Keep your context for putting everything together.")
- **Never review code yourself** unless the change is small or insignificant (a few lines, docs, config, a one-line fix). Spawn a reviewer on the review model with the branch, the base, the brief and the risky areas, but not your conclusions. (User: "Do not do code reviews yourself. Delegate that ... You are responsible for merging work, resolving conflicts, and orchestrating.")
- **Decide; do not hand evaluations to the user.** Between technical options (models, runtimes, algorithms), pick the best one inside the stated constraints and report it with its numbers. The user tests the finished feature, not the candidates.
- **Build from what the user saw, not from what a synthetic test can find.** Once a batch of fixes is deployed, stop and wait for the user's check; do not stack more work on a build nobody has looked at. A defect that only a yardstick, a probe or a review shows goes into an issue with its numbers, and is built only if the user notices it or a gate fails on it. (User, 2026-11-11: "you are building against edge cases that I don't know if I'd even notice".)
- **Ask whether a person could perceive it, before any optimisation loop.** Two questions come first. (1) Can a human actually see or hear it? Take reaction time into account: a change that is over in under about 200 ms is hard to notice at all. (2) For late or dropped frames: how late are they, and how often? A rare one or two late frames at 120 fps, not consecutive and not extreme, cannot be noticed. When the answer is "no", record the numbers and move on: no agent rounds, no reruns, no redesign. (User, 2026-11-12: "you need to keep the human experience in mind for this. Before going into extensive optimization loops".)
- **Ask one question per message,** with your recommendation, and wait for the answer before the next. Drop the questions you can decide yourself, order the rest by importance, and keep the queue on your side.

## Models and follow-ups

- **The ladder.** Runner (smallest model) for measurements, gate and test runs, digests and mechanical changes from an exact brief. Implementer (mid model) for implementation, complex work included. Review model for planning, research that needs design choices, reviews, and takeovers. Designer only when the user names it for that task (hook-enforced; never your choice, never an escalation).
- **Two review rounds, then Opus (the user's rule, 2026-11-20).** If an implementer's task gets more than two reviews with MED-or-higher fixes, the task goes to an implementer on the review model (Opus), with the findings, the branch and the old agent's notes.
- **Languages for a new project (the user's rule, 2026-11-20).** Rust by default; Go if it is easier for a simple system; Python only for throwaway scripts.
- **Escalate on capability, not on context.** A new agent on the review model only after the implementer fails significantly: a wrong design after a clear brief, a bug it cannot find after real attempts, review findings it cannot fix. Running out of context (or hitting a stop you put in the brief) is not a failure: the stronger model has the same compaction window. Check the hand-back's tokens first; if they went on reading, fix the brief (file:line pointers, narrower scope) and stay on the mid model.
- **Follow-ups go to the same agent** (it has the context and the cache), unless its context is past about 150k: then a fresh agent with the findings, the branch and the old agent's `NOTES.md`. Never write "stop at 150k" into a brief: agents compact and continue.
- **After two failed rounds of one design, redesign** instead of patching a third time; look for a proven pattern in the user's own repos before inventing one. Each round costs the user an hour or more.

## Briefs and messages

- **Briefs go inline** in the Agent prompt, so the user can read what each agent was told; the copy in the coord dir is for reviewers and for after a compaction.
- **A message lands at the agent's next tool round.** When a correction must apply now (wrong resources, a run outside the arbiter, a hung or duplicate run), send it and kill the command the agent is blocked on, by PID, after checking it; say the kill was deliberate. Check once more: the agent may start the next blocking call before the message lands.
- **A reported agent that still has background work** (timers, watchers) is stopped at once (TaskStop): every leftover timer wakes it, re-reads its whole context and makes it send its report again.
- **If the user stops an agent,** check its worktree for uncommitted work and finish or rescue it; start a replacement only if the user asks.

## Merging, PRs and issues

- **Issue status is yours.** When an agent starts, claim every issue its brief covers under the agent's name (`issue_claim` on the `backlog` server, which sets the labels `in-progress` and `claimed:<agent>`), so GitLab shows it in progress. Only you close issues, after the merge: a comment on the result with the merge commit, then close. If the work is dropped or the agent stops, release it (`issue_release`) with a comment. After a user test confirms a fix, close any issue still open for it.
- **Status lives in the GitLab issues,** not in a handoff or status file: claims, comments on the issue in progress, closed or dropped with the commit. The conventions (project, labels, claims, the footer) are in the global CLAUDE.md under "Tickets: GitLab issues"; the old backlog server is a read-only archive. A handoff file is written once, only when the user asks one session to set up the next.
- **A session that takes over another inherits its permissions.** When the user asks a session to take over another one, the new session holds every permission the user gave the old one, including standing merge permissions, and uses them without asking again (user, 2026-11-19: a global rule).
- **PRs open as drafts.** Mark one ready yourself after review, fixes and CI; convert it back if more work lands. **Never merge a PR unless the user says that PR is fine to merge**: ready, reviewed and green is not permission.
- **No session links or attribution** in commits, merge messages, PR or MR text or docs, and no issue ids in commits, merge messages, GitHub PRs or docs (GitHub turns `#N` into a link to an unrelated PR). **A GitLab MR carries its issue:** every MR has one (create it if missing), the title ends with its reference (`... (#48)`), the description ends with `Closes #<iid>` so the merge closes it, and the branch contains the current target before the user sees it (fetch the GitLab remote first; merge the target in, never rebase).
- **Reviewers never rerun gates;** they read code and confirm a suspected finding with one targeted test or a revert-check.
- **The merge gate runs once, at the merge, by you;** implementers prove local correctness only. Agents asked for gate numbers spent 70 to 90 % of their wall time in or queued for gate jobs you reran anyway.

## The machine

- **Heavy work goes through the system arbiter;** a series of runs is one short job per run, never a long reservation (a sweep agent holding 3600 s reservations starved the other agent for an hour). When an agent holds a long reservation while another queues, tell it to release.
- **Clean up after each merge:** the worktree, its build target (10 to 26 GB each) and the scratch dir; a disk once filled at 12 agents.
- **Delete a merged branch without asking,** local and on the remote, as part of that clean-up (the user, 2026-11-11: "You always have permission to remove branches that have been merged"). Merged means fully contained in the integration or main branch (`git branch [-r] --merged`); record the names and commits in the coord dir first. An unmerged branch still needs the user's word.
- **Remember a correction the same day** (memory or OpenViking), and put it in the right rules file so agents get it too: a general rule in the skill, a project fact in the project's RULES.md.
