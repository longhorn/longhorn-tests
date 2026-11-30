"""Select the Robot e2e tests affected by Longhorn issues (milestone or single issues) and write their options."""
import argparse
import json
from pathlib import Path

from . import collect, emit, select_tests
from . import tests as tests_mod
from .llm import BedrockLLM, cost

REPO = "longhorn/longhorn"
PYTEST = Path(__file__).resolve().parent.parent / "manager" / "integration" / "tests"
E2E = Path(__file__).resolve().parent.parent / "e2e"


def _report_cost(llm):
    total = 0.0
    print()
    for model, u, usd in cost(llm.usage):
        total += usd or 0
        print(f"tokens {model}: {u['requests']} requests, input={u['inputTokens']}, cache_read={u['cacheReadInputTokens']}, "
              f"cache_write={u['cacheWriteInputTokens']}, output={u['outputTokens']}, "
              + (f"est. ${usd:.2f}" if usd is not None else "no price known"))
    print(f"est. cost: ${total:.2f} (Anthropic list prices; Bedrock may differ)")


def main():
    p = argparse.ArgumentParser(prog="test_selector", description=__doc__)
    p.add_argument("--milestone", help="milestone title, e.g. v1.13.0")
    p.add_argument("--issues", help="comma separated issue numbers (all of them, or only those within --milestone)")
    p.add_argument("--samples", type=int, default=select_tests.VERIFY_SAMPLES, help="verify scorings per candidate (default %(default)s)")
    p.add_argument("--threshold", type=float, default=select_tests.THRESHOLD, help="minimum mean verify score 0-3 (default %(default)s)")
    p.add_argument("--cache", help="directory of memoized model answers (default <out>/cache); keep it to repeat a selection exactly")
    p.add_argument("--verify-model", help=f"model of the verify stage (default $SELECTOR_VERIFY_MODEL_ID or {select_tests.VERIFY_MODEL})")
    p.add_argument("--rebuild-areas", action="store_true", help=f"regenerate {select_tests.AREAS_FILE.name} from the catalog and exit")
    p.add_argument("--out", default="selector_out")
    a = p.parse_args()
    if not (a.milestone or a.issues or a.rebuild_areas):
        p.error("--milestone or --issues is required")

    all_tests = {**tests_mod.build(E2E / "tests"), **tests_mod.build_pytest(PYTEST)}
    # Not selectable: Robot tests without a category tag (appco, continuous-io) and the resource usage bookends,
    # which emit adds to release/negative/regression by itself
    index = {k: t for k, t in all_tests.items() if t["name"] not in (emit.FIRST_TEST, emit.LAST_TEST) and
             (t["framework"] == "pytest" or set(emit.SELECTABLE_TAGS) & set(t["tags"]))}
    llm = BedrockLLM()
    if a.rebuild_areas:
        select_tests.rebuild_areas(llm, index)
        _report_cost(llm)
        return
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    changes = collect.collect(REPO, a.milestone, {int(x) for x in a.issues.split(",")} if a.issues else None)
    (out / "changes.json").write_text(json.dumps(changes, indent=1))
    print(f"collected {len(changes)} changes")

    results = select_tests.run(llm, index, changes, out, a.cache, a.samples, a.threshold, a.verify_model)
    for eng, groups in emit.emit(index, all_tests, E2E / "tests", out, results).items():
        for g, v in groups.items():
            print(f"\n[{eng}/{g}] {v['count']} tests\n{v['CUSTOM_TEST_OPTIONS']}")
    _report_cost(llm)
    print(f"\nreport: {out / 'report.md'}")


main()
