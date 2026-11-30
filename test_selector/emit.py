"""Validate the selection and write the options of every category."""
import json
from pathlib import Path

from robot.api import TestSuiteBuilder

# Categories (one options entry each, so they can run as parallel builds):
# - SPECIAL: a Robot test is in every special category whose tag it has (they need a dedicated pipeline/setup).
# - MAIN: the remaining Robot tests, in the first matching category (so the three never overlap and never contain
#   a test tagged with a SPECIAL tag).
# - pytest: every pytest test.
# Robot tests with none of these tags are ignored by __main__.
SPECIAL = ("2-stage-upgrade", "upgrade", "uninstall", "cluster", "storage-network", "helm")
MAIN = ("release", "negative", "regression")
CATEGORIES = SPECIAL + MAIN + ("pytest",)
SELECTABLE_TAGS = SPECIAL + MAIN

# Robot runs the suites in file order, not in -t order: aaa_/zzz_ file names make these the first/last test of a build.
FIRST_TEST = "Record Longhorn components resource usage"
LAST_TEST = "Compare Longhorn components resource usage"


def _escape(name):
    for ch in "[*?":  # Robot glob characters
        name = name.replace(ch, f"[{ch}]")
    return name


def _url(change_id):
    repo, num = change_id.split("#")
    return f"https://github.com/{repo}/issues/{num}"


def _pattern(t, counts):
    """The bare test name; qualified with the suite (`*.<suite>.<name>`) only when the name is ambiguous."""
    return _escape(t["name"]) if counts[t["name"]] == 1 else f"*.{t['suite']}.{_escape(t['name'])}"


def count_with_robot(tests_dir, patterns):
    """Apply the same filter robot would, without running anything."""
    suite = TestSuiteBuilder().build(str(tests_dir))
    suite.configure(include_tests=patterns)
    return suite.test_count


def categories_of(t):
    if t["framework"] == "pytest":
        return ["pytest"]
    special = [c for c in SPECIAL if c in t["tags"]]
    return special or [next(c for c in MAIN if c in t["tags"])]


def engines_of(t):
    if t["framework"] == "pytest":
        return ("v1", "v2") if "v2_volume_test" in t["tags"] else ("v1",)
    if "coretest" in t["tags"]:  # run on both data engines
        return ("v1", "v2")
    return ("v2",) if {"v2", "v2-upgrade"} & set(t["tags"]) else ("v1",)


def _bookends(all_tests):
    by_name = {t["name"]: t for t in all_tests.values() if t["framework"] == "robot"}
    return by_name[FIRST_TEST], by_name[LAST_TEST]


def _group(tests, counts, tests_dir):
    robot = [t for t in tests if t["framework"] == "robot"]
    parts = [f'-t "{_pattern(t, counts)}"' for t in robot] + [f"{t['file']}::{t['name']}" for t in tests if t["framework"] == "pytest"]
    if robot:
        n = count_with_robot(tests_dir, [_pattern(t, counts) for t in robot])
        if n != len(robot):
            raise SystemExit(f"robot matched {n} tests but {len(robot)} were selected")
    return {"count": len(tests), "CUSTOM_TEST_OPTIONS": " ".join(parts)}


def emit(index, all_tests, tests_dir, out_dir, results):
    """index: the selectable tests; all_tests: every parsed test (to find the first/last test and ambiguous names)."""
    picked, errors = {}, []
    for r in results:
        if r.get("error"):
            errors.append(r)
        for t in r["tests"]:
            picked.setdefault(t, {"test": index[t], "changes": []})["changes"].append(r["change"])
    # coretest tests are always part of the run
    for key, t in index.items():
        if "coretest" in t["tags"]:
            picked.setdefault(key, {"test": t, "changes": []})["changes"].append(
                {"id": "", "title": "default: tagged coretest"})
    counts = {}
    for t in all_tests.values():
        if t["framework"] == "robot":
            counts[t["name"]] = counts.get(t["name"], 0) + 1
    engines = {"v1": {}, "v2": {}}
    for v in picked.values():
        t = v["test"]
        for eng in engines_of(t):
            for cat in categories_of(t):
                engines[eng].setdefault(cat, []).append(t)
    first, last = _bookends(all_tests)
    all_result = {}
    for eng, groups in engines.items():
        result = {}
        for cat in CATEGORIES:
            if cat not in groups:
                continue
            ts = sorted(groups[cat], key=lambda t: (t["framework"], t["file"], t["name"]))
            if cat in MAIN:
                ts = [first, *ts, last]
            result[cat] = _group(ts, counts, tests_dir)
        Path(out_dir, f"options_{eng}.json").write_text(json.dumps(result, indent=1))
        all_result[eng] = result
    report = ["# Selected tests", ""]
    for key, v in sorted(picked.items()):
        t = v["test"]
        report.append(f"- **{t['name']}** ({t['file']}) [{','.join(engines_of(t))}] [{','.join(categories_of(t))}]")
        for c in v["changes"]:
            report.append(f"    - {c['id']}: {c['title']} {_url(c['id'])}" if c["id"] else f"    - {c['title']}")
    report += ["", "# Failed selections (rerun)",
               *[f"- {e['change']['id']} {e['change']['title']} {_url(e['change']['id'])}: {e['error']}" for e in errors]]
    Path(out_dir, "report.md").write_text("\n".join(report) + "\n")
    return all_result
