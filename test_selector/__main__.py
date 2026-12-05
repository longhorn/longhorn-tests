"""Select the Robot e2e tests affected by Longhorn issues (milestone or single issues) and write their options."""
import argparse
import json
from pathlib import Path

from . import collect, emit, select_tests
from . import tests as tests_mod
from .llm import BedrockLLM

REPO = "longhorn/longhorn"
PYTEST = Path(__file__).resolve().parent.parent / "manager" / "integration" / "tests"
E2E = Path(__file__).resolve().parent.parent / "e2e"


def main():
    p = argparse.ArgumentParser(prog="test_selector", description=__doc__)
    p.add_argument("--milestone", help="milestone title, e.g. v1.13.0")
    p.add_argument("--issues", help="comma separated issue numbers (all of them, or only those within --milestone)")
    p.add_argument("--runs", type=int, default=select_tests.RUNS, help="selection runs to unite (default %(default)s)")
    p.add_argument("--out", default="selector_out")
    a = p.parse_args()
    if not (a.milestone or a.issues):
        p.error("--milestone or --issues is required")

    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    changes = collect.collect(REPO, a.milestone, {int(x) for x in a.issues.split(",")} if a.issues else None)
    (out / "changes.json").write_text(json.dumps(changes, indent=1))
    print(f"collected {len(changes)} changes")

    all_tests = {**tests_mod.build(E2E / "tests"), **tests_mod.build_pytest(PYTEST)}
    # Not selectable: Robot tests without a category tag (appco, continuous-io) and the resource usage bookends,
    # which emit adds to release/negative/regression by itself
    index = {k: t for k, t in all_tests.items() if t["name"] not in (emit.FIRST_TEST, emit.LAST_TEST) and
             (t["framework"] == "pytest" or set(emit.SELECTABLE_TAGS) & set(t["tags"]))}
    llm = BedrockLLM()
    results = select_tests.run(llm, index, changes, out, a.runs)
    for eng, groups in emit.emit(index, all_tests, E2E / "tests", out, results).items():
        for g, v in groups.items():
            print(f"\n[{eng}/{g}] {v['count']} tests\n{v['CUSTOM_TEST_OPTIONS']}")
    u = llm.usage
    print(f"\ntokens: {u['requests']} requests, input={u['inputTokens']}, cache_read={u['cacheReadInputTokens']}, "
          f"cache_write={u['cacheWriteInputTokens']}, output={u['outputTokens']}")
    print(f"\nreport: {out / 'report.md'}")


main()
