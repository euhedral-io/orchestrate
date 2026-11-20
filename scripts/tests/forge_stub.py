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
                    request for any other ref is a 404, as for a commit that does not exist.
  runs              [{id,head_sha,..}]  jobs {"<run>": [{id,name,conclusion}]}  logs {"<job>": "text"}
  after_merge       {"<k>": {prs: {"<n>": {field: value, ..}}, issue_labels: {..}, statuses: [..]}} applied right
                    after the k-th merge request has been answered (1-based): the world changes between retries
  merge_replies     [[code, message(, "raw")], ..] consumed in order, the last repeats (default [[200, ""]]);
                    code 0 closes the connection without an answer (message "applied": the merge happened first)
                    The stub checks head_commit_id against the PR's current head (409 "head out of date") and
                    answers 405 for a title with a work-in-progress prefix, as Gitea does.
  merge_no_effect   true: a 200 merge leaves the PR unmerged
  fail              [{match: regex over "METHOD /path", code, message}]  forced error replies
  cap               page size cap (default 50)
"""
import json, os, re, socket, sys, urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

scn_path, portfile, logfile = sys.argv[1:4]
token = os.environ["STUB_TOKEN"]  # from the environment so it never shows in a process list
S = json.load(open(scn_path))
S.setdefault("cap", 50)
S.setdefault("user", "agents")
S.setdefault("merge_replies", [[200, ""]])
state = {"merge_i": 0, "status_i": 0, "pr_reads": {}, "next_pr": 100}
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

    def send(self, code, obj=None, text=None):
        if text is not None:
            body = text.encode(); ctype = "text/plain"
        else:
            body = b"" if obj is None else json.dumps(obj).encode(); ctype = "application/json"
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def pr_json(self, n):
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

    def after_merge(self):
        # before the answer goes out, so the client's next request always sees the changed world
        for k, v in S.get("after_merge", {}).items():
            if int(k) == state["merge_i"]:
                for n, upd in v.get("prs", {}).items():
                    S["prs"][n].update(upd)
                S.setdefault("issue_labels", {}).update(v.get("issue_labels", {}))
                if "statuses" in v:
                    S["statuses"] = v["statuses"]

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
        for fl in S.get("fail", []):
            if re.search(fl["match"], method + " " + path):
                return self.send(fl["code"], {"message": fl.get("message", "forced failure")})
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
            return self.send(200, dict(br, name=urllib.parse.unquote(r.group(1))))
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
                    pr = S["prs"][r.group(1)]
                    pr["merged"] = True; pr["state"] = "closed"; pr["merge_commit_sha"] = "c" * 40
                self.after_merge()
                self.close_connection = True
                self.connection.shutdown(socket.SHUT_RDWR)
                return
            if len(rep) > 2:  # a third entry: send the message as plain text, not JSON
                state["merge_i"] += 1
                self.after_merge()
                return self.send(code, text=msg)
            state["merge_i"] += 1
            if code < 300 and not S.get("merge_no_effect"):
                pr = S["prs"][r.group(1)]
                pr["merged"] = True; pr["state"] = "closed"; pr["merge_commit_sha"] = "c" * 40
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
            if "statuses_by_sha" in S:
                if ref not in S["statuses_by_sha"]:
                    return self.send(404, {"message": "commit does not exist"})
                return self.send(200, page(S["statuses_by_sha"][ref], q))
            if ref not in head_shas():
                return self.send(404, {"message": "commit does not exist"})
            if "statuses_seq" in S:
                seq = S["statuses_seq"]
                if q.get("page", ["1"])[0] == "1":
                    state["status_i"] += 1
                items = seq[min(state["status_i"], len(seq)) - 1]
            else:
                items = S.get("statuses", [])
            return self.send(200, page(items, q))
        if method == "GET" and rest == "/actions/runs":
            runs = S.get("runs", [])
            if "head_sha" in q:
                runs = [x for x in runs if x.get("head_sha") == q["head_sha"][0]]
            return self.send(200, {"total_count": len(runs), "workflow_runs": page(runs, q)})
        r = re.match(r"^/actions/runs/(\d+)$", rest)
        if method == "GET" and r:
            for x in S.get("runs", []):
                if str(x["id"]) == r.group(1):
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


srv = HTTPServer(("127.0.0.1", 0), H)
open(portfile, "w").write(str(srv.server_address[1]) + "\n")
srv.serve_forever()
