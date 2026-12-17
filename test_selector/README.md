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
```

Prints the token usage of the run at the end. Output in `selector_out/`: `changes.json` (issue id + title), `tests_json/*.json` (the preprocessed test cases),
`selection/<change>.json` (per-change list of potentially affected tests, recreated on every run),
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

How it works (to keep the token cost and the variance low):
- `tests.py` parses `e2e/tests/**/*.robot` once with Robot's parser into JSON (name, tags, doc, flattened steps). Only the
  explicit test steps are considered, never `*.resource` / `*.py`. pytest tests are parsed with `ast` (marks, docstring, the
  functions they call).
- `select_tests.py` puts the QA-coverage-analyst prompt and that JSON in a cached system prompt and sends the issues in batches
  of 25 (sorted, fixed order), so the test context is shared by all issues. The model has no tools, runs at temperature 0,
  answers through one `submit_selection` call per request with test ids, and the answer is validated against the expected issue
  ids (missing issues are asked again). Results are sorted.
- The selection is run 3 times (`--runs`) and the final selection of each issue is the union of the runs, which recovers what a
  single run misses (the model is not fully deterministic). Costs 3x the tokens.
- pytest `steps` are the distinct explicit calls with their relevant arguments (fixture arguments dropped), e.g.
  `set_setting('default-replica-count', 3)`.

Model/auth: exported env vars win over settings.json; `SELECTOR_MODEL_ID` overrides the model.
