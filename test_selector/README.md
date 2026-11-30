# test_selector

Selects the Robot e2e test cases (`e2e/tests`) that are affected by the issues/PRs of a
Longhorn milestone, and prints `CUSTOM_TEST_OPTIONS` for them. The selection is made by an
LLM (Bedrock); everything else is plain code.

```
python3 -m venv test_selector/.venv && test_selector/.venv/bin/pip install -r test_selector/requirements.txt
# Bedrock auth/model are read from Claude Code's settings.json ($CLAUDE_CONFIG_DIR or ~/.claude):
# env.AWS_PROFILE, env.AWS_REGION, env.ANTHROPIC_MODEL and awsAuthRefresh (run once if credentials expire).
# `gh auth login` for GitHub.
PY=test_selector/.venv/bin/python

$PY -m test_selector --milestone v1.13.0              # every closed issue of a milestone
$PY -m test_selector --issues 14680,14651 --out my_out   # single issues or a set of issues
$PY -m test_selector --milestone v1.13.0 --issues 14680  # only those issues of the milestone
$PY -m test_selector --rebuild-areas                     # regenerate areas.json (only when the suite changed a lot)
```

Prints the token usage and the estimated cost per model at the end (Anthropic list prices; Bedrock may differ). Output in
`selector_out/`: `changes.json` (issue id + title), `cache/` (memoized model answers, see below),
`selection/<change>.json` (per change: the matched areas, the score of every candidate and the selected tests; recreated on every run),
`report.md` (which change, with its URL, selected each test; failed selections) and
`options_v1.json` / `options_v2.json` (Robot tests tagged `v2`/`v2-upgrade` go to v2, the rest to v1; pytest tests go to v1,
and to v2 when marked `v2_volume_test`). Inside each, the options are split by category so the builds can run in parallel:
- `2-stage-upgrade`, `upgrade`, `uninstall`, `cluster`, `storage-network`, `helm`: Robot tests with that tag (a test with
  several of these tags is in each of them).
- `release`, `negative`, `regression`: the other Robot tests, in the first matching category. They never contain a test with
  one of the tags above. Each always starts with `Record Longhorn components resource usage` and ends with
  `Compare Longhorn components resource usage` (Robot runs suites in file order: `tests/aaa_*` and `tests/zzz_*`, so these two
  files must stay in `e2e/tests/`, although they keep the `release`/`negative`/`regression` tags; they are added by name and never selected by the model).
- `pytest`: `manager/integration/tests/test_*.py` tests as `<file>::<test>` node ids (run from `manager/integration/tests`).
Robot options are `-t "<test name>"` (no `*.` prefix; the suite is added only for an ambiguous name). Robot tests with none of
the tags (appco, continuous-io) are ignored. All `coretest` tests (Robot and pytest) are always added.

How it works: the model never picks a few tests out of the whole catalog, because that free-form choice is what changes from
run to run. Every request is a small decision that covers all of its options, and plain code combines the answers:
- `tests.py` parses `e2e/tests/**/*.robot` with Robot's parser into records (name, tags, doc, flattened steps). Only the
  explicit test steps are considered, never `*.resource` / `*.py`. pytest tests are parsed with `ast` (marks, docstring, the
  functions they call).
- `areas.json` (committed) is a fixed list of about 70 functional areas of Longhorn, e.g. `Replica rebuilding (online) and HA
  recovery`, `V2 block disk management`, `RWX fast failover`. It was generated from the catalog with `--rebuild-areas` and is
  reviewed like any other file; regenerate it only when the suite has changed a lot, since every card depends on it.
- `select_tests.py` then runs:
  1. **Cards.** Every test is assigned to 1-4 areas (20 tests per request). Done once; a card is cached by the test content,
     so a run only asks for new or changed tests.
  2. **Issue areas.** One request per issue, which scores **every** area 0-2. No other issue is in the request.
  3. **Candidates.** Plain code: the tests whose card shares an area that the issue scored 2 (about 50 per issue).
  4. **Verify.** Every (issue, candidate) pair is scored 0-3 against a fixed rubric, **one pair per request**, so a score never
     depends on the other candidates. Plain code selects the pairs whose mean score over `--samples` (default 1) is at least
     `--threshold` (default 2.0).
- Models: cards and issue areas use the main model (`SELECTOR_MODEL_ID`, else `ANTHROPIC_MODEL`, default Sonnet); verify uses
  `--verify-model` / `SELECTOR_VERIFY_MODEL_ID`, default Sonnet. Haiku is much cheaper and just as stable, but it rejects about
  two thirds of the tests Sonnet accepts, so it is not the default.
- Every answer is a forced tool call (where the model accepts that; otherwise it is asked again) and is validated: missing or
  invalid ids are asked again, invented ids are dropped.
- **Every model answer is memoized** in `--cache` (default `<out>/cache`), keyed by a hash of the model, the prompt (including
  the areas), the issue id and title, and the test content. With unchanged inputs a rerun makes no request and gives
  byte-identical `options_*.json`. A changed test invalidates only its own card and verdicts. **Keep the cache directory**
  (commit it or store it as a CI artifact) when the selection of a release must be reproducible, and delete it to re-evaluate
  from scratch.
- pytest `steps` are the distinct explicit calls with their relevant arguments (fixture arguments dropped), e.g.
  `set_setting('default-replica-count', 3)`.

Model/auth: exported env vars win over settings.json; `SELECTOR_MODEL_ID` overrides the model.
