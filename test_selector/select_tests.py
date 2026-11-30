"""Select the affected test cases of every change in one pass, so that two runs give (nearly) the same result.

The model is never asked to pick a few tests out of the whole catalog: that free-form choice is what varies between runs.
Every request is instead a small, exhaustive decision:

1. AREAS (frozen, areas.json): a fixed list of functional areas of Longhorn, generated once from the catalog (--rebuild-areas)
   and reviewed like any other file in the repository.
2. CARDS: every test is assigned to 1-4 areas, once; cached by the test content, so only new or changed tests are redone.
3. ISSUE AREAS: one request per issue, which scores EVERY area 0-2 (no other issue in the request).
4. CANDIDATES: plain code: the tests whose card shares an area that the issue scored 2.
5. VERIFY: every (issue, candidate) pair is scored 0-3 against a fixed rubric, one pair per request (VERIFY_MODEL, Sonnet by
   default); plain code selects the pairs with a score of at least THRESHOLD.

Every model answer is memoized in a cache keyed by a hash of everything it depends on (model, prompt, issue, test content),
so a rerun with unchanged inputs makes no request and repeats the selection exactly. The model has no tools other than the
one it must answer with; every answer is validated and the missing ids are asked again."""
import hashlib
import json
import os
import re
import shutil
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ATTEMPTS = 3               # requests until every expected id has a valid answer
THRESHOLD = 2.0            # a test is selected when its mean verify score (0-3) is at least this
VERIFY_SAMPLES = 1         # independent verify scorings of every candidate pair
VERIFY_MODEL = "eu.anthropic.claude-sonnet-5-5"  # Haiku is stable but rejects most relevant tests
CARD_BATCH = 20            # tests per card request
WORKERS = 10               # parallel requests
STEPS_MAX = 40             # steps of a test shown to the model
AREAS_FILE = Path(__file__).resolve().parent / "areas.json"

AREAS_SYSTEM = """You are a Longhorn QA architect. Below is every automated test of Longhorn (file :: name [tags] doc).
Define a taxonomy of 50-80 functional areas of Longhorn that these tests exercise, fine-grained enough that an area groups
tests of the same behavior (e.g. 'replica rebuilding', 'volume expansion', 'backup to S3', 'RWX share manager failover',
'v2 data engine disk management'), not broad categories such as 'volume'. Every test must fit at least one area. Give each
area a short id (a01 ...), a name and a one-sentence description of the behavior it covers.

"""

CARD_SYSTEM = """You are a Longhorn QA architect. Assign each test to the functional areas whose behavior its explicit steps
exercise: 1-4 areas, the main one first, not areas it only uses for setup such as creating or attaching a volume. Use only
the area ids below. Answer for EVERY test exactly once through ONE call of submit_cards, using the test ids (x1 ...) as given.

Areas:
"""

ISSUE_SYSTEM = """You are a Longhorn QA architect. For one GitHub issue (only its title is known), score EVERY functional area
below: 2 = the issue changes or breaks the behavior of this area; 1 = loosely related; 0 = unrelated. Decide only from the
title. Answer through ONE call of submit_area_scores with one entry for every area id.

Areas:
"""

VERIFY_SYSTEM = """You are a Longhorn QA reviewer. For one GitHub issue (only its title is known) you get one candidate automated
test with its name, tags, docstring and explicit steps. Decide whether it must be re-run to check that the issue is fixed or
not regressed. Imagine the fix of the issue were wrong: would this test notice? Score the candidate:
3 = the main purpose of the test is the behavior or functionality named in the issue title.
2 = the steps contain the specific operation or check that the title names (not merely the same component or feature area).
1 = the test only touches it incidentally: generic setup such as creating or attaching a volume, or the same broad category.
0 = unrelated.
Decide only from the issue title and the candidate data. Judge the candidate on its own, against the rubric.
Answer through ONE call of submit_scores for the candidate id given (c1)."""


def _tool(name, description, item_props, required, key):
    return {"toolSpec": {"name": name, "description": description, "inputSchema": {"json": {
        "type": "object", "properties": {key: {"type": "array", "items": {
            "type": "object", "properties": item_props, "required": required}}}, "required": [key]}}}}


AREAS_TOOL = _tool("submit_areas", "Submit the taxonomy.",
                   {"id": {"type": "string"}, "name": {"type": "string"}, "description": {"type": "string"}},
                   ["id", "name", "description"], "areas")
CARD_TOOL = _tool("submit_cards", "Submit the areas of every test.",
                  {"test": {"type": "string", "description": "test id, e.g. x3"},
                   "areas": {"type": "array", "items": {"type": "string", "description": "area id, e.g. a07"}}},
                  ["test", "areas"], "cards")
ISSUE_TOOL = _tool("submit_area_scores", "Submit the score of every area.",
                   {"area": {"type": "string", "description": "area id, e.g. a07"},
                    "score": {"type": "integer", "description": "0, 1 or 2"}}, ["area", "score"], "scores")
VERIFY_TOOL = _tool("submit_scores", "Submit the score of the candidate.",
                    {"test": {"type": "string", "description": "candidate id, e.g. c1"},
                     "score": {"type": "integer", "description": "0, 1, 2 or 3"}}, ["test", "score"], "scores")


def _json(value):
    """The model sometimes sends a nested value as a JSON string."""
    if isinstance(value, str):
        try:
            return json.loads(value)
        except ValueError:
            return None
    return value


def _items(args, key):
    items = _json(args.get(key))
    return [i for i in map(_json, items) if isinstance(i, dict)] if isinstance(items, list) else []


def _scores(args, expected, top):
    """{id: score} of the valid entries {"area" or "test": id, "score"} for the expected ids."""
    out = {}
    for s in _items(args, "scores"):
        v = s.get("score")
        k = s.get("area", s.get("test"))
        if k in expected and isinstance(v, (int, float)) and not isinstance(v, bool) and 0 <= v <= top:
            out[k] = int(round(v))
    return out


def _forced(llm, system_prompt, first_text, tool, expected, parse, model=None):
    """Ask until every expected id has a valid answer: parse(call input, expected) -> {id: value}.
    Only the still missing ids are asked again."""
    msg = [{"role": "user", "content": [{"text": first_text}]}]
    answers, expected = {}, list(expected)
    name = tool["toolSpec"]["name"]
    for _ in range(ATTEMPTS):
        resp = llm.converse(system_prompt, msg, [tool], tool_choice=name, model=model)
        reply = resp["output"]["message"]
        calls = [b["toolUse"] for b in reply["content"] if "toolUse" in b]
        for call in calls:
            answers.update(parse(call["input"], expected))
        missing = [i for i in expected if i not in answers]
        if not missing:
            break
        msg.append(reply)
        text = (f"The {name} input was malformed or incomplete. These ids have no valid answer yet: " + ", ".join(missing)
                + f". Call {name} again, ONLY for these ids, in the same format.")
        if calls:  # every toolUse must be answered by a toolResult
            msg.append({"role": "user", "content": [
                {"toolResult": {"toolUseId": c["toolUseId"], "content": [{"text": text}], "status": "error"}} for c in calls]})
        else:
            msg.append({"role": "user", "content": [{"text": text}]})
        expected = missing
    return answers


def _h(*parts):
    return hashlib.sha256(json.dumps(parts, sort_keys=True, ensure_ascii=False).encode()).hexdigest()[:24]


class Cache:
    """Memoized model answers in <dir>/<name>.json, keyed by a hash of everything the answer depends on."""
    NAMES = ("cards", "issue_areas", "verdicts")

    def __init__(self, path):
        self.path = Path(path)
        self.path.mkdir(parents=True, exist_ok=True)
        self.lock = threading.Lock()
        self.data = {n: json.loads(f.read_text()) if (f := self.path / f"{n}.json").is_file() else {} for n in self.NAMES}

    def get(self, name, key):
        with self.lock:
            return self.data[name].get(key)

    def put_many(self, name, items):
        with self.lock:
            self.data[name].update(items)
            (self.path / f"{name}.json").write_text(json.dumps(self.data[name], indent=0, sort_keys=True))


def _test_json(tid, t):
    steps = t["steps"][:STEPS_MAX] + (["..."] if len(t["steps"]) > STEPS_MAX else [])
    return json.dumps({"id": tid, "name": t["name"], "tags": t["tags"], "doc": t["doc"], "steps": steps},
                      separators=(",", ":"), ensure_ascii=False)


def _content(t):
    return [t["name"], t["file"], t["tags"], t["doc"], t["steps"]]


def load_areas():
    if not AREAS_FILE.is_file():
        raise SystemExit(f"{AREAS_FILE} is missing: run with --rebuild-areas once")
    return json.loads(AREAS_FILE.read_text())


def rebuild_areas(llm, index):
    """Generate the frozen taxonomy from the catalog and write it to areas.json (review the diff before committing it)."""
    lines = [f"{t['file']} :: {t['name']} [{' '.join(t['tags'])}] {t['doc'][:80]}" for t in index.values()]
    got = _forced(llm, AREAS_SYSTEM + "\n".join(lines), "Submit the taxonomy.", AREAS_TOOL, ["areas"],
                  lambda args, exp: {"areas": a} if (a := [x for x in _items(args, "areas")
                                                           if {"id", "name", "description"} <= set(x)]) else {})
    areas = sorted(got["areas"], key=lambda a: a["id"])
    AREAS_FILE.write_text(json.dumps(areas, indent=1, ensure_ascii=False) + "\n")
    print(f"wrote {len(areas)} areas to {AREAS_FILE}")
    return areas


def _cards(llm, cache, index, areas):
    """{test key: [area ids]} for every test (only tests without a cached card are asked)."""
    system = CARD_SYSTEM + "\n".join(f"{a['id']}: {a['name']} - {a['description']}" for a in areas)
    ids = {a["id"] for a in areas}
    key = {k: _h("card", llm.model_id, _h(system), _content(t)) for k, t in index.items()}
    cards = {k: c for k in index if (c := cache.get("cards", key[k])) is not None}
    todo = [k for k in index if k not in cards]

    def parse(args, expected):
        out = {}
        for c in _items(args, "cards"):
            listed = _json(c.get("areas"))
            got = [a for a in listed if a in ids] if isinstance(listed, list) else []
            if c.get("test") in expected and got:
                out[c["test"]] = list(dict.fromkeys(got))[:4]
        return out

    def one(batch):
        loc = {f"x{i}": k for i, k in enumerate(batch, 1)}
        got = _forced(llm, system, "Tests:\n" + "\n".join(_test_json(x, index[k]) for x, k in loc.items()),
                      CARD_TOOL, list(loc), parse)
        cache.put_many("cards", {key[loc[x]]: a for x, a in got.items()})
        return {loc[x]: a for x, a in got.items()}

    with ThreadPoolExecutor(WORKERS) as pool:
        for got in pool.map(one, [todo[n:n + CARD_BATCH] for n in range(0, len(todo), CARD_BATCH)]):
            cards.update(got)
    print(f"cards: {len(cards)}/{len(index)} tests ({len(todo)} asked)")
    return cards


def _issue_areas(llm, cache, change, areas):
    """{area id: 0-2} of one issue (cached)."""
    system = ISSUE_SYSTEM + "\n".join(f"{a['id']}: {a['name']} - {a['description']}" for a in areas)
    k = _h("issue", llm.model_id, _h(system), change["id"], change["title"])
    hit = cache.get("issue_areas", k)
    if hit is None:
        hit = _forced(llm, system, "Issue: " + change["title"], ISSUE_TOOL, [a["id"] for a in areas],
                      lambda args, exp: _scores(args, exp, 2))
        if len(hit) == len(areas):
            cache.put_many("issue_areas", {k: hit})
    return hit


def _verify(llm, cache, change, keys, index, sample, model):
    """{test key: score 0-3} of one sample for the candidates of one change, one request per pair (cached per pair)."""
    scores, new = {}, {}
    for key in keys:
        k = _h("verify", model, _h(VERIFY_SYSTEM), change["id"], change["title"], _content(index[key]), sample)
        hit = cache.get("verdicts", k)
        if hit is None:
            text = f"Issue: {change['title']}\n\nCandidate:\n" + _test_json("c1", index[key])
            got = _forced(llm, VERIFY_SYSTEM, text, VERIFY_TOOL, ["c1"], lambda args, exp: _scores(args, exp, 3), model)
            if "c1" not in got:
                continue
            hit = new[k] = got["c1"]
        scores[key] = hit
    if new:
        cache.put_many("verdicts", new)
    return scores


def run(llm, index, changes, out_dir, cache_dir=None, samples=VERIFY_SAMPLES, threshold=THRESHOLD, verify_model=None):
    """Returns one result per change: {"change", "tests", "areas", "scores", "error"?}; each is also saved to <out_dir>/selection."""
    out_dir = Path(out_dir)
    sel = out_dir / "selection"
    shutil.rmtree(sel, ignore_errors=True)
    sel.mkdir(parents=True, exist_ok=True)
    cache = Cache(cache_dir or out_dir / "cache")
    verify_model = verify_model or os.environ.get("SELECTOR_VERIFY_MODEL_ID") or VERIFY_MODEL
    areas = load_areas()
    cards = _cards(llm, cache, index, areas)
    changes = sorted(changes, key=lambda c: c["id"])

    def judge(change):
        scored = _issue_areas(llm, cache, change, areas)
        hot = sorted(a for a, v in scored.items() if v >= 2)
        keys = sorted(k for k, a in cards.items() if set(a) & set(hot))
        per = [_verify(llm, cache, change, keys, index, s, verify_model) for s in range(1, samples + 1)]
        mean = {k: sum(p[k] for p in per if k in p) / n for k in keys if (n := sum(k in p for p in per))}
        errors = []
        if len(scored) < len(areas):
            errors.append(f"{len(areas) - len(scored)} areas not scored")
        if len(mean) < len(keys):
            errors.append(f"{len(keys) - len(mean)} candidates not scored")
        return hot, mean, errors

    with ThreadPoolExecutor(WORKERS) as pool:
        judged = list(pool.map(judge, changes))
    results = []
    for change, (hot, mean, errors) in zip(changes, judged):
        out = {"change": change, "tests": sorted(k for k, v in mean.items() if v >= threshold), "areas": hot,
               "scores": {k: round(v, 2) for k, v in sorted(mean.items())}}
        if errors:
            out["error"] = ", ".join(errors) + ", rerun"
        (sel / (re.sub(r"[^\w.-]", "_", change["id"]) + ".json")).write_text(json.dumps(out, indent=1))
        results.append(out)
        print(f"{change['id']}: {len(out['tests'])}/{len(mean)} tests, areas {','.join(hot) or '-'} - {change['title'][:50]}")
    missing = len(index) - len(cards)
    if missing:
        print(f"WARNING: {missing} tests have no card and can never be selected; rerun to retry them")
    return results
