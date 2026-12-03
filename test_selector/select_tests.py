"""Select affected test cases for all changes in as few Bedrock requests as possible, RUNS times, and unite the results.

The preprocessed test JSON (tests.py) is the cached system prompt; the changes are sent in batches, so the (large) test
context is paid once and reused. The model has no tools: it answers each request with one `submit_selection` call,
validated against the expected issue ids."""
import json
import re
import shutil
from pathlib import Path

from . import tests as tests_mod

BATCH = 25                 # changes per request
CHUNK_CHARS = 600_000      # tests JSON per request; larger suites are split by file and the answers merged
RUNS = 3                   # independent passes; the final selection is the union of them
ATTEMPTS = 3               # requests per batch until every issue is answered

SYSTEM = """You are a Longhorn QA test coverage analyst.

Your task is to identify existing automated test cases that
directly exercise the functionality described by GitHub issues.

For each issue:

1. Understand the behavior, functionality, and component
   described by the issue title.

2. Examine the explicit steps of every provided test case.

3. Select tests that explicitly exercise the affected
   functionality, including relevant success and failure
   scenarios.

4. Consider different test names and terminology if the
   explicit steps demonstrate the same behavior.

5. Do not select a test merely because it uses a generic
   operation such as creating or attaching a volume.

6. Do not assume that tests are affected simply because
   they belong to the same broad category.

Selection criteria:
- Prioritize direct functional coverage.
- Be conservative about unrelated functionality.
- Do not require exact keyword or test-name matching.
- Evaluate every test in the provided catalog.

Return the selected test IDs for every issue, including
an empty list when no test is relevant.

Do not invent test IDs.

The catalog: every runnable Robot Framework and pytest test case of Longhorn as JSON, one line per test file:
{"file", "tests": [{"id", "name", "tags", "doc", "steps"}]}
- `file` is a .robot file (Robot Framework tests): `steps` are the explicit Given/When/Then keyword calls
  of the test case (keyword | arguments).
- `file` starting with `pytest:` is a pytest module: `tags` are its pytest marks, `steps` are the distinct
  calls of the test with their arguments, in order, and `doc` is its docstring.
Decide only from the issue title and this data. Do not assume anything about code you cannot see.

Answer for EVERY issue exactly once through ONE call of submit_selection, using the issue ids and the test ids
(t001 ...) exactly as given, test ids sorted ascending.

Tests:
"""

TOOL = {"toolSpec": {"name": "submit_selection", "description": "Submit the affected test ids for every issue.",
                     "inputSchema": {"json": {"type": "object", "properties": {
                         "selections": {"type": "array", "items": {"type": "object", "properties": {
                             "issue": {"type": "string", "description": "issue id as given"},
                             "tests": {"type": "array", "items": {"type": "string", "description": "test id, e.g. t042"}}},
                             "required": ["issue", "tests"]}}},
                         "required": ["selections"]}}}}


def _chunks(text):
    """Split the per-file JSON lines into chunks of at most CHUNK_CHARS."""
    chunks, cur = [], []
    for line in text.splitlines():
        if cur and sum(map(len, cur)) + len(line) > CHUNK_CHARS:
            chunks.append("\n".join(cur))
            cur = []
        cur.append(line)
    return chunks + ["\n".join(cur)]


def _json(value):
    """The model sometimes sends a nested value as a JSON string."""
    if isinstance(value, str):
        try:
            return json.loads(value)
        except ValueError:
            return None
    return value


def _parse(args, expected):
    """({issue: [test ids]} of the well-formed answers for the expected issues, [expected issues not answered])."""
    out = {}
    selections = _json(args.get("selections"))
    for s in selections if isinstance(selections, list) else []:
        s = _json(s)
        tests = _json(s.get("tests")) if isinstance(s, dict) else None
        if not isinstance(s, dict) or s.get("issue") not in expected or not isinstance(tests, list):
            continue
        out[s["issue"]] = [t for t in tests if isinstance(t, str)]
    return out, [i for i in expected if i not in out]


def _ask(llm, system_prompt, batch):
    """{issue: [test ids]} for the batch; asks again (only for the missing issues) until all are answered."""
    expected = [c["id"] for c in batch]
    titles = {c["id"]: c["title"] for c in batch}
    msg = [{"role": "user", "content": [{"text": "Issues:\n" + "\n".join(f"{i}: {titles[i]}" for i in expected)}]}]
    answers = {}
    for _ in range(ATTEMPTS):
        resp = llm.converse(system_prompt, msg, [TOOL], tool_choice="submit_selection")
        reply = resp["output"]["message"]
        calls = [b["toolUse"] for b in reply["content"] if "toolUse" in b]
        for call in calls:
            answers.update(_parse(call["input"], expected)[0])
        missing = [i for i in expected if i not in answers]
        if not missing:
            break
        msg.append(reply)
        text = ("The submit_selection input was malformed or incomplete. These issues have no valid answer yet: "
                + ", ".join(missing) + ". `selections` must be an array of {\"issue\": \"<issue id>\", \"tests\": "
                "[\"t001\", ...]}. Call submit_selection again, ONLY for these issues.")
        if calls:  # every toolUse must be answered by a toolResult
            msg.append({"role": "user", "content": [
                {"toolResult": {"toolUseId": c["toolUseId"], "content": [{"text": text}], "status": "error"}} for c in calls]})
        else:
            msg.append({"role": "user", "content": [{"text": text}]})
        expected = missing
    return answers


def run(llm, index, changes, out_dir, runs=RUNS):
    """Returns one result per change: {"change", "tests", "error"?}; each is also saved to <out_dir>/selection."""
    out_dir = Path(out_dir)
    cache = out_dir / "selection"
    shutil.rmtree(cache, ignore_errors=True)
    cache.mkdir(parents=True, exist_ok=True)
    ids = tests_mod.assign_ids(index)
    prompts = [SYSTEM + c for c in _chunks(tests_mod.write_json(index, ids, out_dir))]
    changes = sorted(changes, key=lambda c: c["id"])  # fixed order and batch boundaries
    answers = {}
    for run_no in range(1, runs + 1):  # the model is not fully deterministic: unite what each pass finds
        for n in range(0, len(changes), BATCH):
            batch = changes[n:n + BATCH]
            for prompt in prompts:
                for cid, tids in _ask(llm, prompt, batch).items():
                    answers.setdefault(cid, set()).update(tids)
            print(f"run {run_no}/{runs}: asked {min(n + BATCH, len(changes))}/{len(changes)} changes")
    results = []
    for change in changes:
        got = answers.get(change["id"])
        out = {"change": change, "tests": sorted({ids[t] for t in got or () if t in ids})}  # drop invented ids
        if got is None:
            out["error"] = "no answer for this change, rerun"
        (cache / (re.sub(r"[^\w.-]", "_", change["id"]) + ".json")).write_text(json.dumps(out, indent=1))
        results.append(out)
        print(f"{change['id']}: {len(out['tests'])} tests - {change['title'][:60]}")
    return results
