"""Collect the issues (number and title) to select tests for, with the `gh` CLI (already authenticated)."""
import json
import subprocess


def _gh(*args):
    res = subprocess.run(["gh", *args], capture_output=True, text=True)
    if res.returncode != 0:
        raise SystemExit(f"gh {' '.join(args)}: {res.stderr.strip()}")
    return res.stdout


def _lines(*args):
    return [json.loads(line) for line in _gh(*args).splitlines() if line.strip()]


def _change(repo, item):
    return {"id": f"{repo}#{item['number']}", "title": item["title"]}


def collect(repo, milestone=None, issues=None):
    """Changes of a milestone (closed issues/PRs), or of the given issue numbers (optionally within the milestone)."""
    if milestone:
        number = next((m["number"] for m in _lines("api", "--paginate", f"repos/{repo}/milestones?state=all&per_page=100", "--jq", ".[]")
                       if m["title"] == milestone), None)
        if not number:
            raise SystemExit(f"milestone {milestone!r} not found in {repo}")
        items = _lines("api", "--paginate", f"repos/{repo}/issues?milestone={number}&state=closed&per_page=100", "--jq", ".[]")
        return [_change(repo, i) for i in items if not issues or i["number"] in issues]
    return [_change(repo, json.loads(_gh("api", f"repos/{repo}/issues/{n}"))) for n in issues]
