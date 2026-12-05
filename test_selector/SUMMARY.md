# Test Selector: Hackweek Summary

An LLM-assisted tool that maps a set of resolved Longhorn issues (a milestone) to the existing e2e test cases
that are potentially affected, and emits `CUSTOM_TEST_OPTIONS` for them. Code: `test_selector/`.

## 1. The problem

We have no reliable way to tell **which test cases need to run for a known set of resolved issues and new features**.
For a patch release we therefore run the entire set of Robot test cases, and the total execution time keeps growing as
the number of Robot test cases grows (today: 481 runnable Robot test cases in `e2e/tests`).

## 2. Why a reliable selector is worth having

- **Simpler, shorter release plans.** A patch release runs only the potentially impacted tests (plus an always-on core
  set) instead of everything.
- **Better issue verification.** Whoever verifies an issue gets a suggested list of potentially impacted test cases to
  run, not just the test written for that issue.

## 3. Why manual tagging alone is not enough

Tagging test cases by hand is cheap to start, but:

- **The tags have to be very fine-grained** to describe a test case well. With coarse tags, one very specific code change
  selects a pile of unrelated tests simply because they share a broad tag (`volume`, `backup`, `rwx` ...).
- **Who owns the tag vocabulary?** Someone has to define, review and keep it consistent over hundreds of tests written by
  many people, and it silently rots when tests change.

## 4. Even with perfect tags we still need issue -> tags

Suppose every test case were perfectly tagged. A selector still has to answer a second question: **which tags does this
issue belong to?**

- GitHub issues are not well labelled. The available labels are few and coarse, and an issue is often missing the right
  ones, so the labels cannot be mapped to fine-grained test tags directly.
- Nothing else in an issue states the affected functionality in tag terms. Someone (or something) has to read the issue
  and *reason* about which component, resource, workflow or failure scenario it touches, and therefore which tags (and
  tests) it implies.
- Doing that by hand for every issue of a release is the same manual effort we are trying to remove, and it depends on
  the person knowing the whole test suite.

So we need an automated mechanism that reads an issue and reasons about which functionality, and therefore which tags
or test cases, it affects. That is the job the LLM does in this project.

## 5. What we built

### Code flow

```mermaid
flowchart TD
    A["CLI: --milestone vX.Y.Z / --issues"] --> B["collect.py: gh api -> closed issues (id + title)"]
    B --> D
    subgraph C["Build the catalog (once per run)"]
        direction TB
        C1["tests.py: Robot parser on e2e/tests/*.robot (names, tags, doc, flattened Given/When/Then steps; *.resource and *.py are NOT read)"]
        C3["Stable short ids t001... (sorted); catalog = one JSON line per test file"]
        C1 --> C3
    end
    C --> D["select_tests.py: cached system prompt = QA-coverage-analyst prompt + catalog"]
    D --> E["Sort issues; batches of 25 issues"]
    E --> F["Bedrock Converse (temperature 0): the model returns issue -> test ids as structured output"]
    F --> G{"Answer valid and complete for all expected issues?"}
    G -- "no: ask again for the missing issues only (max 3 attempts)" --> F
    G -- yes --> H["Drop invented ids, sort"]
    H --> I["emit.py: add coretest tests; split by data engine (v1 / v2) and category"]
    I --> J["Robot filter dry-run: counts must match"]
    J --> K["options_v1.json / options_v2.json + report.md + selection/*.json"]
```

### Steps

1. **Collect.** `gh` fetches the closed issues of a milestone (or given issue numbers): id and title.
2. **Preprocess the tests once.** Python turns every runnable Robot test into structured JSON using Robot's own parser.
   Only the explicit test steps of the `.robot` file are used, so the model never has to grep raw files. Each test gets
   a stable id (`t001` ...).
3. **Select.** The catalog sits in a cached system prompt; issues go in sorted batches of 25. The model is not given any
   functions to call (such as `grep` or `read_file`); it only reads the catalog in the prompt and returns, for every
   issue, the ids of the selected tests. The prompt tells it to select tests that *directly* exercise the affected
   behavior and not to select tests only because they create/attach a volume or share a broad category.
4. **Validate.** The answer is checked against the expected issue ids; missing issues are re-asked; invented test ids are
   dropped; results are sorted.
5. **Emit.** `emit.py` always adds `coretest` tests and splits by data engine (v1 / v2) and into categories:
   `2-stage-upgrade`, `upgrade`, `uninstall`, `cluster`, `storage-network`, `helm`, `release`, `negative`,
   `regression`. Robot's own filter is dry-run to check that the option strings select exactly the chosen tests.

## 6. Why deterministic methods (keyword matching) do not work

### Reason 1: we need to understand functionality, not merely find matching words

Consider this example:

- Component PR title: `Fix replica rebuilding failure when a replica becomes unavailable`
- Issue title: `Replica rebuilding does not recover after node failure`
- Robot test steps:
  ```
  Delete Node
  Wait For Replica Rebuilding
  Verify Replica State
  ```

A traditional matcher has to understand that:

- "Node failure" relates to `Delete Node`.
- "Replica unavailable" relates to a failed replica.
- "Recover" relates to rebuilding completion.

An LLM can understand these relationships directly, without maintaining a synonym dictionary.

### Reason 2: common keywords make a matcher select almost every test

Longhorn issues and test cases share a small vocabulary. Words such as `volume`, `replica`, `attach`, `detach`, `node` and
`snapshot` appear in almost every issue title and in almost every test case. For a keyword matcher, nearly every test
therefore "matches" nearly every issue, and the selection collapses back to running (almost) everything, which is exactly
what we are trying to avoid.

Tuning does not fix it. Ignoring the common words throws away the actual subject of the issue; weighting them down leaves
the selection to whichever rare word a test happens to repeat, so it can pick unrelated tests and miss the relevant ones.
To select well, the selector has to decide whether a test really exercises the behavior the issue changed, not merely
whether it uses the same words. This is why the prompt explicitly tells the model not to select a test just because it
creates or attaches a volume, or because its name or steps sound related.

## 7. Performance

Each milestone was run twice with identical input. **The two runs give different answers, and the variance is large.**
Only about half of the issues get the same test list in both runs, and some issues differ by a factor of several.

| Milestone | Issues | Issues with identical selection in both runs | Mean per-issue overlap between the runs | Selected tests (issue-test pairs) run 1 / 2 | Distinct tests selected run 1 / 2 (in both runs) | Issues with no tests selected run 1 / 2 |
|---|---|---|---|---|---|---|
| v1.9.2 | 41 | 23 | 0.776 | 76 / 99 | 70 / 87 (65) | 17 / 15 |
| v1.10.5 | 4 | 3 | 0.932 | 16 / 15 | 16 / 15 (14) | 2 / 2 |
| v1.11.2 | 17 | 9 | 0.764 | 58 / 72 | 54 / 68 (50) | 2 / 3 |
| v1.12.2 | 89 | 57 | 0.835 | 203 / 219 | 125 / 138 (113) | 25 / 24 |
| v1.13.1 | 102 | 49 | 0.709 | 356 / 274 | 218 / 178 (162) | 22 / 27 |

**What it does well**

- It selects a small, targeted set: 2-4 tests per issue, and 70-87 (v1.9.2), 125-138 (v1.12.2) or 178-218 (v1.13.1)
  distinct tests for a whole milestone, against running everything.

**What it needs to improve**

- **It is too unstable to be a production tool.** Two identical runs agree exactly on only 48-64% of issues (75% for the
  4-issue milestone) and the mean overlap falls as the milestone grows (0.93 at 4 issues, 0.71 at 102). Individual issues
  swing wildly (v1.13.1 #14171: 20 tests vs 3; v1.11.2 #12867: 5 vs 14), and v1.13.1 run 1 selected 30% more tests than
  run 2.
- **Many issues get nothing** (about a quarter of v1.12.2 and v1.13.1 issues; 17 of 41 for v1.9.2). Some are right; some
  are not (e.g. v2 data-engine crashes and webhook bugs, where test steps rarely name the component).

## 8. Token usage and cost

Catalog: about 368k tokens (850 KB of JSON), sent as a cached system prompt with every request. Output is small
(about 13-17k tokens for 89-102 issues). The catalog is re-read from the cache on every batch of 25 issues, so **cost
scales with the number of batches**, and a cold cache costs one extra 368k-token write.

Measured per run:

| Milestone | Issues | Requests | Cache write | Cache read | Output | Est. cost (cache warm) |
|---|---|---|---|---|---|---|
| v1.10.5 | 4 | 2 | 0 | 368k | 1.2k | $0.13 |
| v1.11.2 | 17 | 2 | 0 | 368k | 2.1k | $0.15 |
| v1.9.2 | 41 | 4 | 0 | 736k | 6.0k | $0.33 |
| v1.12.2 | 89 | 8 | 0 | 1.47M | 13.3k | $0.68 |
| v1.13.1 | 102 | 10 | 0 | 1.84M | 17.3k | $0.86 |

- A cold start adds a 368k-token cache write (about **$1.4**; e.g. the cold v1.12.2 run cost $1.95 and a cold v1.9.2
  run $1.59). The cache lasts about 5 minutes, so back-to-back runs only pay it once.
- **Pricing assumption:** the costs use $3 / $0.30 / $3.75 / $15 per million input / cache-read / cache-write / output tokens.
  These are assumed Sonnet-class prices, not the confirmed Bedrock price of the model; rescale if the real price differs.

## 9. Further work

- **How to achieve a stable selection?** The same issue should get the same test list on every run. What constrains the
  model's choice enough to remove this variance, without losing the tests that matter?
- **What should happen to issues for which no test is selected?** A quarter to 40% of the issues get no test (22-27 of 102
  for v1.13.1, 17 of 41 for v1.9.2). Some are non-testable (docs, CI, Helm annotations); others are real fixes that no existing test covers. These
  could be flagged for new test cases instead of being silently dropped.
- **How should the output be used in the release process?** As a hard gate (only the selected tests run) or as a
  suggestion that QA reviews and extends? This decides how much instability and how many missed tests we can accept.
