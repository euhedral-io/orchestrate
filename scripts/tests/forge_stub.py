#!/usr/bin/env python3
"""Loopback stub of the Gitea 28.4.0 endpoints the forge scripts use. Test helper only.

usage: STUB_TOKEN=<token> forge_stub.py SCENARIO.json PORTFILE LOGFILE
PORTFILE may be a named pipe: the port is written to it once the socket listens, so the test can
block on reading it instead of sleeping. Every request is logged as
"METHOD PATH[?QUERY] body=<compact JSON or -> auth=ok|bad"; the Authorization header is never logged.

The scenario (JSON) holds:
  user              login answered by GET /user (default "agents"); user_raw: the whole reply object instead
  repo              {default_branch} answered by GET /repos/o/r (missing: 404)
  branches          {"<name>": {protected}} answered by GET /repos/o/r/branches/<name> (missing: 404)
  prs               {"<n>": {title, state, merged, draft, labels:[{name}], head_sha, head_seq:[sha,..],
                    head_ref, base_ref, html_url, mergeable, head_repo}}  head_seq: one entry is used per read of the PR, the
                    last one repeats
  issue_labels      {"<n>": [{name}]}   (GET /issues/<n>/labels; missing: 404)
  labels            [{id,name}]         (GET /repos/../labels, paged)
  statuses          [{id,context,status}] or statuses_seq: [[..],[..]] (one entry per first-page read); they
                    belong to every head sha of the PRs; statuses_by_sha {"<sha>": [..]} replaces that. A
                    request for any other ref is a 404, as for a commit that does not exist. The list is
                    served in the order given (the sort parameter is logged, not applied) with an X-Total-Count
                    header holding its length; status_total overrides it (a number, or null: no header).
  status_reads      [{pages:[[..],[..]], total: N | null}, ..]: one entry per full read of the statuses (a read
                    starts with the request for page 1), the last repeats; page k answers pages[k-1], later pages
                    []; total omitted: the number of distinct ids; null: no header; totals: [t1, t2, ..] the
                    header of page k is totals[k-1] (the last repeats; null: no header), replacing total. For a
                    duplicated row, a skipped row, a row written during the read or rows in another order.
  runs              [{id,head_sha,status,..}]  GET /actions/runs?head_sha= lists them (newest first as given). A run with status
                    other than completed is live. POST /actions/runs/<id>/cancel answers 200 and, unless the run has
                    stays_live: true, ends it after cancel_reads further list reads (default 0: at the cancel): status completed,
                    conclusion cancelled. Cancel of a completed run answers 400 (a run already over).
  runs              jobs {"<run>": [{id,name,conclusion}]}  logs {"<job>": "text"}
  after_merge       {"<k>": {prs: {"<n>": {field: value, ..}}, issue_labels: {..}, statuses: [..], branches: {..}}} applied right
                    after the k-th merge request has been answered (1-based): the world changes between retries
  merge_replies     [[code, message(, "raw")], ..] consumed in order, the last repeats (default [[200, ""]]);
                    code 0 closes the connection without an answer (message "applied": the merge happened first)
                    The stub checks head_commit_id against the PR's current head (409 "head out of date") and
                    answers 405 for a title with a work-in-progress prefix, as Gitea does.
  merge_no_effect   true: a 200 merge leaves the PR unmerged
  fail              [{match: regex over "METHOD /path", code, message(, skip, count, body)}]  forced replies; the
                    first skip matching requests are answered normally, then count of them (all, if no count) get
                    code with {"message": message}, or with body (any JSON) when it is given
  merge_applies     true: a merge answered with an error code (or no answer) has been applied all the same
  lands_after       K: a merge that was not applied by its answer shows as merged at the K-th read of the PR after
                    the merge request (1 = the first read)
  update_replies    [[code, message], ..] consumed in order, the last repeats (default [[200, ""]]): the answers of
                    POST /pulls/<n>/update (update branch); on a 2xx the PR's head becomes update_head[k-1] (the list
                    of new head shas, one per update; none: the head stays)
  after_update      {"<k>": world} applied right after the k-th update request (same keys as after_merge, and
                    statuses_by_sha {"<sha>": [..]})
  after_label       {"<k>": world} applied right after the k-th request that adds a label to an issue
  world also takes  runs: [..] appended to the runs list
  after_status_reads {"<k>": world} applied right after the k-th read of the head's statuses (a read = its page 1 request)
  runs_ignore_head_filter  true: GET /actions/runs answers every run whatever head_sha asks for
  POST /issues/<n>/labels {labels:[id,..]} adds the labels of the repository list `labels` with these ids to the PR and
                    its issue; DELETE /issues/<n>/labels/<id> removes one; PATCH /pulls/<n> {title} sets the title.
  branches          {"<name>": {protected, commit_seq: [sha, ..]}}: with commit_seq the branch answers
                    commit.id = the entry of the k-th read of that branch (the last repeats)
  up_to_date        true: the base is already in the PR branch: GET /compare/<a>...<b> answers total_commits 0 (else
                    compare_total, default 1) and an update request answers HTTP 500 "HeadBranch <ref> is up to date",
                    as Gitea 28.4 does (update_replies is not used then)
  pull_ref_seq      [sha, ..]: GET /git/refs/pull/<n>/head answers [{ref, object:{sha}}] with the entry of the k-th read (the
                    last repeats); without it the sha is the PR's head_sha (the ref has caught up)
  cap               page size cap (default 50)
  GET /pulls?state= lists the prs of that state (default open; all: every one), paged
"""
import json, os, re, socket, sys, urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

scn_path, portfile, logfile = sys.argv[1:4]
token = os.environ["STUB_TOKEN"]  # from the environment so it never shows in a process list
S = json.load(open(scn_path))
S.setdefault("cap", 50)
S.setdefault("user", "agents")
S.setdefault("merge_replies", [[200, ""]])
state = {"ref_i": 0, "landing": None, "update_i": 0, "label_i": 0, "branch_reads": {}, "fail_n": {}, "merge_i": 0, "status_i": 0, "sr_i": 0, "pr_reads": {}, "next_pr": 100, "list_reads": 0, "st_reads": 0}
V = "/api/v1"


WIP = ("WIP:", "[WIP]", "DRAFT:", "[DRAFT]")


def has_wip(title):
    return any(title.upper().startswith(x) for x in WIP)


def head_shas():
    out = set()
    for pr in S["prs"].values():
        out.add(pr.get("head_sha", "a" * 40))
        out.update(pr.get("head_seq") or [])
    return out


def cur_head(n):
    pr = S["prs"][n]
    seq = pr.get("head_seq") or [pr.get("head_sha", "a" * 40)]
    return seq[min(state["pr_reads"].get(n, 0), len(seq) - 1)]


def page(items, q):
    lim = min(int(q.get("limit", ["30"])[0]), S["cap"])
    p = int(q.get("page", ["1"])[0])
    return items[(p - 1) * lim: p * lim]


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, obj=None, text=None, headers=None):
        if text is not None:
            body = text.encode(); ctype = "text/plain"
        else:
            body = b"" if obj is None else json.dumps(obj).encode(); ctype = "application/json"
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, str(v))
        self.end_headers()
        self.wfile.write(body)

    def apply_merge(self, n):
        pr = S["prs"][n]
        pr["merged"] = True; pr["state"] = "closed"; pr["merge_commit_sha"] = "c" * 40

    def pr_json(self, n):
        if state["landing"] is not None:
            state["landing"] -= 1
            if state["landing"] <= 0:
                state["landing"] = None
                self.apply_merge(n)
        pr = dict(S["prs"][n])
        seq = pr.get("head_seq") or [pr.get("head_sha", "a" * 40)]
        i = state["pr_reads"].get(n, 0)
        state["pr_reads"][n] = i + 1
        sha = seq[min(i, len(seq) - 1)]
        return {"number": int(n), "title": pr.get("title", "t"), "state": pr.get("state", "open"),
                "merged": pr.get("merged", False), "draft": pr["draft"] if "draft" in pr else has_wip(pr.get("title", "t")),
                "mergeable": pr.get("mergeable", True),
                "labels": pr.get("labels", []), "html_url": pr.get("html_url", "http://x/pulls/" + n),
                "merge_commit_sha": pr.get("merge_commit_sha"),
                "head": {"sha": sha, "ref": pr.get("head_ref", "feat"),
                         "repo": ({"full_name": pr.get("head_repo", "o/r")} if pr.get("head_repo", "o/r") else None)},
                "base": {"ref": pr.get("base_ref", "main"), "repo": {"full_name": "o/r"}}}

    def go(self, method):
        self.go1(method)

    def apply_world(self, v):
        for n, upd in v.get("prs", {}).items():
            S["prs"][n].update(upd)
        S.setdefault("issue_labels", {}).update(v.get("issue_labels", {}))
        if "statuses" in v:
            S["statuses"] = v["statuses"]
        S.setdefault("statuses_by_sha", {}).update(v.get("statuses_by_sha", {})) if "statuses_by_sha" in v else None
        S.setdefault("runs", []).extend(v.get("runs", []))
        for b, upd in v.get("branches", {}).items():
            S.setdefault("branches", {}).setdefault(b, {}).update(upd)

    def after_merge(self):
        # before the answer goes out, so the client's next request always sees the changed world
        for k, v in S.get("after_merge", {}).items():
            if int(k) == state["merge_i"]:
                self.apply_world(v)

    def go1(self, method):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        ok = self.headers.get("Authorization") == "token " + token
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        data = json.loads(raw) if raw else None
        body = json.dumps(data, separators=(",", ":")) if data is not None else "-"
        with open(logfile, "a") as f:
            f.write("%s %s body=%s auth=%s\n" % (method, u.path + ("?" + u.query if u.query else ""), body, "ok" if ok else "bad"))
        if not ok:
            return self.send(401, {"message": "bad token"})
        path = u.path[len(V):] if u.path.startswith(V) else u.path
        for k, fl in enumerate(S.get("fail", [])):
            if re.search(fl["match"], method + " " + path):
                seen = state["fail_n"].get(k, 0)
                state["fail_n"][k] = seen + 1
                if seen < fl.get("skip", 0) or ("count" in fl and seen >= fl.get("skip", 0) + fl["count"]):
                    continue
                return self.send(fl["code"], fl["body"] if "body" in fl else {"message": fl.get("message", "forced failure")})
        if method == "GET" and path == "/user":
            return self.send(200, S["user_raw"] if "user_raw" in S else {"login": S["user"]})
        m = re.match(r"^/repos/([^/]+)/([^/]+)$", path)
        if m and method == "GET":
            if "repo" not in S:
                return self.send(404, {"message": "repository does not exist"})
            return self.send(200, S["repo"])
        m = re.match(r"^/repos/([^/]+)/([^/]+)(/.*)$", path)
        if not m:
            return self.send(404, {"message": "not found"})
        rest = m.group(3)
        if method == "GET" and rest == "/labels":
            return self.send(200, page(S.get("labels", []), q))
        if method == "GET" and rest == "/pulls":
            st = q.get("state", ["open"])[0]
            rows = [self.pr_json(n) for n in S["prs"] if st == "all" or S["prs"][n].get("state", "open") == st]
            return self.send(200, page(rows, q))
        if method == "POST" and rest == "/pulls":
            state["next_pr"] += 1
            return self.send(201, {"number": state["next_pr"], "html_url": "http://stub/pulls/%d" % state["next_pr"]})
        r = re.match(r"^/pulls/(\d+)$", rest)
        if method == "GET" and r:
            if r.group(1) not in S["prs"]:
                return self.send(404, {"message": "pull request does not exist"})
            return self.send(200, self.pr_json(r.group(1)))
        r = re.match(r"^/branches/(.+)$", rest)
        if method == "GET" and r:
            br = S.get("branches", {}).get(urllib.parse.unquote(r.group(1)))
            if br is None:
                return self.send(404, {"message": "branch does not exist"})
            name = urllib.parse.unquote(r.group(1))
            out = dict(br, name=name)
            if "commit_seq" in br:
                i = state["branch_reads"].get(name, 0); state["branch_reads"][name] = i + 1
                out["commit"] = {"id": br["commit_seq"][min(i, len(br["commit_seq"]) - 1)]}
            return self.send(200, out)
        r = re.match(r"^/compare/([0-9a-f]+)\.\.\.([0-9a-f]+)$", rest)
        if method == "GET" and r:
            n_ = 0 if S.get("up_to_date") else S.get("compare_total", 1)
            return self.send(200, {"total_commits": n_, "commits": []})
        r = re.match(r"^/git/refs/pull/(\d+)/head$", rest)
        if method == "GET" and r:
            if r.group(1) not in S["prs"]:
                return self.send(404, {"message": "no such ref"})
            seq = S.get("pull_ref_seq") or [S["prs"][r.group(1)].get("head_sha", "a" * 40)]
            sha_ = seq[min(state["ref_i"], len(seq) - 1)]; state["ref_i"] += 1
            return self.send(200, [{"ref": "refs/pull/%s/head" % r.group(1), "object": {"sha": sha_, "type": "commit"}}])
        r = re.match(r"^/pulls/(\d+)/update$", rest)
        if method == "POST" and r:
            if r.group(1) not in S["prs"]:
                return self.send(404, {"message": "pull request does not exist"})
            state["update_i"] += 1
            if S.get("up_to_date"):
                return self.send(500, {"message": "HeadBranch %s is up to date" % S["prs"][r.group(1)].get("head_ref", "feat")})
            reps = S.get("update_replies", [[200, ""]])
            code, msg = reps[min(state["update_i"], len(reps)) - 1][:2]
            if code < 300 and S.get("update_head"):
                heads = S["update_head"]
                S["prs"][r.group(1)]["head_sha"] = heads[min(state["update_i"], len(heads)) - 1]
                S["prs"][r.group(1)].pop("head_seq", None)
            for k, v in S.get("after_update", {}).items():
                if int(k) == state["update_i"]:
                    self.apply_world(v)
            return self.send(code, {"message": msg} if msg else None)
        r = re.match(r"^/pulls/(\d+)$", rest)
        if method == "PATCH" and r:
            if r.group(1) not in S["prs"]:
                return self.send(404, {"message": "pull request does not exist"})
            if data and "title" in data:
                S["prs"][r.group(1)]["title"] = data["title"]
            return self.send(201, self.pr_json(r.group(1)))
        r = re.match(r"^/issues/(\d+)/labels$", rest)
        if method == "POST" and r:
            n_ = r.group(1)
            if n_ not in S.get("issue_labels", {}):
                return self.send(404, {"message": "no labels"})
            want = (data or {}).get("labels", [])
            known = {x["id"]: x for x in S.get("labels", [])}
            if any(i not in known for i in want):
                return self.send(422, {"message": "label does not exist"})
            for i in want:
                if all(x["id"] != i for x in S["issue_labels"][n_]):
                    S["issue_labels"][n_].append({"id": i, "name": known[i]["name"]})
            S["prs"][n_]["labels"] = [dict(x) for x in S["issue_labels"][n_]]
            state["label_i"] += 1
            for k, v in S.get("after_label", {}).items():
                if int(k) == state["label_i"]:
                    self.apply_world(v)
            return self.send(200, S["issue_labels"][n_])
        r = re.match(r"^/issues/(\d+)/labels/(\d+)$", rest)
        if method == "DELETE" and r:
            n_ = r.group(1)
            if n_ not in S.get("issue_labels", {}):
                return self.send(404, {"message": "no labels"})
            S["issue_labels"][n_] = [x for x in S["issue_labels"][n_] if str(x["id"]) != r.group(2)]
            S["prs"][n_]["labels"] = [dict(x) for x in S["issue_labels"][n_]]
            return self.send(204)
        r = re.match(r"^/pulls/(\d+)/merge$", rest)
        if method == "POST" and r:
            if r.group(1) in S["prs"]:
                pr = S["prs"][r.group(1)]
                if data and data.get("head_commit_id") and data["head_commit_id"] != cur_head(r.group(1)):
                    return self.send(409, {"message": "head out of date"})
                if has_wip(pr.get("title", "t")):
                    return self.send(405, {"message": "Pull request is a work in progress"})
            reps = S["merge_replies"]
            rep = reps[min(state["merge_i"], len(reps) - 1)]
            code, msg = rep[0], rep[1]
            if code == 0:  # no answer at all: drop the connection (after applying the merge when asked)
                state["merge_i"] += 1
                if msg == "applied":
                    self.apply_merge(r.group(1))
                elif S.get("lands_after"):
                    state["landing"] = S["lands_after"]
                self.after_merge()
                self.close_connection = True
                self.connection.shutdown(socket.SHUT_RDWR)
                return
            if len(rep) > 2:  # a third entry: send the message as plain text, not JSON
                state["merge_i"] += 1
                self.after_merge()
                return self.send(code, text=msg)
            state["merge_i"] += 1
            if (code < 300 or S.get("merge_applies")) and not S.get("merge_no_effect"):
                self.apply_merge(r.group(1))
            elif code >= 300 and S.get("lands_after"):
                state["landing"] = S["lands_after"]
            self.after_merge()
            return self.send(code, {"message": msg} if msg else None)
        r = re.match(r"^/issues/(\d+)/labels$", rest)
        if method == "GET" and r:
            if r.group(1) not in S.get("issue_labels", {}):
                return self.send(404, {"message": "no labels"})
            return self.send(200, S["issue_labels"][r.group(1)])
        r = re.match(r"^/commits/([^/]+)/statuses$", rest)
        if method == "GET" and r:
            ref = urllib.parse.unquote(r.group(1))
            pg = q.get("page", ["1"])[0]
            if pg == "1":
                state["st_reads"] += 1
                for k, v in S.get("after_status_reads", {}).items():
                    if int(k) == state["st_reads"] - 1:
                        self.apply_world(v)
            if "status_reads" in S:
                if pg == "1":
                    state["sr_i"] += 1
                rd = S["status_reads"]
                ent = rd[min(state["sr_i"], len(rd)) - 1]
                pages = ent["pages"]
                items = pages[int(pg) - 1] if int(pg) <= len(pages) else []
                if "totals" in ent:
                    total = ent["totals"][min(int(pg), len(ent["totals"])) - 1]
                elif "total" in ent:
                    total = ent["total"]
                else:
                    total = len({x.get("id") for p_ in pages for x in p_})
                return self.send(200, items, headers=({} if total is None else {"X-Total-Count": total}))
            if "statuses_by_sha" in S:
                if ref not in S["statuses_by_sha"]:
                    return self.send(404, {"message": "commit does not exist"})
                full = S["statuses_by_sha"][ref]
            else:
                if ref not in head_shas():
                    return self.send(404, {"message": "commit does not exist"})
                if "statuses_seq" in S:
                    seq = S["statuses_seq"]
                    if pg == "1":
                        state["status_i"] += 1
                    full = seq[min(state["status_i"], len(seq)) - 1]
                else:
                    full = S.get("statuses", [])
            total = S.get("status_total", len(full))
            return self.send(200, page(full, q), headers=({} if total is None else {"X-Total-Count": total}))
        if method == "GET" and rest == "/actions/runs":
            state["list_reads"] += 1
            for x in S.get("runs", []):
                at = x.get("_cancel_at")
                if at is not None and not x.get("stays_live") and state["list_reads"] - at > x.get("cancel_reads", 0):
                    x["status"] = "completed"; x["conclusion"] = "cancelled"
            runs = S.get("runs", [])
            if "head_sha" in q and not S.get("runs_ignore_head_filter"):
                runs = [x for x in runs if x.get("head_sha") == q["head_sha"][0]]
            return self.send(200, {"total_count": len(runs), "workflow_runs": page(runs, q)})
        r = re.match(r"^/actions/runs/(\d+)$", rest)
        if method == "GET" and r:
            for x in S.get("runs", []):
                if str(x["id"]) == r.group(1):
                    return self.send(200, x)
            return self.send(404, {"message": "run not found"})
        r = re.match(r"^/actions/runs/(\d+)/cancel$", rest)
        if method == "POST" and r:
            for x in S.get("runs", []):
                if str(x["id"]) == r.group(1):
                    if x.get("status") == "completed":
                        return self.send(400, {"message": "run is already finished"})
                    x["_cancel_at"] = state["list_reads"]
                    if x.get("cancel_reads", 0) == 0 and not x.get("stays_live"):
                        x["status"] = "completed"; x["conclusion"] = "cancelled"
                    return self.send(200, x)
            return self.send(404, {"message": "run not found"})
        r = re.match(r"^/actions/runs/(\d+)/jobs$", rest)
        if method == "GET" and r:
            jobs = S.get("jobs", {}).get(r.group(1), [])
            return self.send(200, {"total_count": len(jobs), "jobs": page(jobs, q)})
        r = re.match(r"^/actions/jobs/(\d+)/logs$", rest)
        if method == "GET" and r:
            if r.group(1) not in S.get("logs", {}):
                return self.send(404, {"message": "log not found"})
            return self.send(200, text=S["logs"][r.group(1)])
        self.send(404, {"message": "not found"})

    def do_GET(self): self.go("GET")
    def do_POST(self): self.go("POST")
    def do_DELETE(self): self.go("DELETE")
    def do_PUT(self): self.go("PUT")
    def do_PATCH(self): self.go("PATCH")


srv = HTTPServer(("127.0.0.1", 0), H)
open(portfile, "w").write(str(srv.server_address[1]) + "\n")
srv.serve_forever()
