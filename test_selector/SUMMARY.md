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
    T["tests.py: Robot parser on e2e/tests/*.robot + ast on pytest (name, tags, doc, steps; *.resource and *.py are NOT read)"]
    AR[("areas.json: about 70 functional areas, generated once, committed, reviewed")]
    T --> CA["Cards: every test -> 1-4 areas (once; cached by test content)"]
    AR --> CA
    B --> IA["Issue areas: one request per issue scores EVERY area 0-2"]
    AR --> IA
    CA --> CD["Candidates (code): tests whose card shares an area the issue scored 2"]
    IA --> CD
    CD --> V["Verify: one request per (issue, candidate), score 0-3 against a fixed rubric"]
    V --> H["Select (code): score >= 2"]
    CACHE[("Cache: every model answer keyed by hash(model, prompt, issue, test content)")] -.-> CA
    CACHE -.-> IA
    CACHE -.-> V
    H --> I["emit.py: add coretest tests; split by data engine (v1 / v2) and category"]
    I --> J["Robot filter dry-run: counts must match"]
    J --> K["options_v1.json / options_v2.json + report.md + selection/*.json"]
```

### Steps

1. **Collect.** `gh` fetches the closed issues of a milestone (or given issue numbers): id and title.
2. **Preprocess the tests.** Python turns every runnable Robot and pytest test into a structured record using Robot's own
   parser (and `ast` for pytest). Only the explicit test steps are used, so the model never has to grep raw files.
3. **Areas (frozen).** `areas.json` is a fixed list of about 70 functional areas of Longhorn (e.g. "Replica rebuilding
   (online) and HA recovery", "V2 block disk management", "RWX fast failover"). The model generated it once from the catalog;
   it is committed and reviewed like any other file, and regenerated only when the suite changes a lot.
4. **Cards (frozen).** Every test is assigned to 1-4 areas, once, and cached by the test content, so only new or changed
   tests are asked again.
5. **Issue areas.** One small request per issue scores every area 0-2. The request contains no other issue.
6. **Candidates.** Plain code takes the tests whose card shares an area that the issue scored 2 (about 50 per issue).
7. **Verify.** Each (issue, candidate) pair is scored 0-3 against a fixed rubric in its own request, so the score does not
   depend on the other candidates. Code keeps the pairs with score >= 2.
8. **Emit.** `emit.py` always adds `coretest` tests and splits by data engine (v1 / v2) and into categories:
   `2-stage-upgrade`, `upgrade`, `uninstall`, `cluster`, `storage-network`, `helm`, `release`, `negative`,
   `regression`. Robot's own filter is dry-run to check that the option strings select exactly the chosen tests.

Every answer is a validated tool call (missing ids are asked again, invented ids dropped), and every model answer is memoized
in a cache keyed by a hash of its inputs: with unchanged inputs a rerun repeats the same selection exactly and costs nothing.

**Why this design:** the model is never asked to pick a few tests out of the whole catalog. That free-form choice is what
varied from run to run in the first design (section 7). Each request is instead a small decision that covers all of its
options (every area, or one pair), and plain code combines the answers.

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

### First design: one free-form selection from the catalog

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

### How the instability was removed (v1.12.2, 89 issues, two independent runs with empty caches)

Why the first design was unstable: about a third of all (issue, test) pairs are borderline and flip between runs, and
picking a few tests out of about 700, for 25 issues per request, is the least repeatable thing a model can be asked. Each
step below was measured:

| Design | Runs per selection | Issues with identical selection | Mean per-issue Jaccard | Verifier decision flips |
|---|---|---|---|---|
| First design, union of 3 runs | 3 | 31-33 / 89 | 0.70-0.72 | - |
| Propose + verify, 40 candidates per verify request | 3 | 40 / 89 | 0.75 | - |
| Propose + verify, one pair per verify request | 3 | 58 / 89 | 0.86 | 2% |
| **Areas + verify (current), verify with Haiku** | **1** | **75 / 89** | **0.95** (0.92 without the issues empty in both runs) | **0.4%** |
| Any design, same cache | - | 89 / 89 | 1.00 | - |

- **The area step is what made it stable.** 77 of 89 issues get exactly the same areas in both runs; the candidate sets of
  the two runs overlap at 0.94 Jaccard per issue (the free-form proposal: 0.72).
- **Recall of the candidates:** they contain 92% of the pairs that the Sonnet verifier accepted in the propose + verify
  design. The rest are pairs across area boundaries (e.g. a rebuild issue whose matching test is filed under auto-salvage).
- **Haiku is not good enough as the verifier.** It is just as stable and costs $0.48 per milestone, but it selects only 35%
  of the pairs that Sonnet accepts with the same rubric (35 of 89 issues get no test), and the rejected tests are relevant
  (e.g. every v2 upgrade test for "Sync v2 volume and engine image fields after upgrade"). Lowering its threshold to 1 lets
  in 2,824 pairs per run, all the incidental ones. **The verifier defaults to Sonnet.**
- **Not yet measured:** the end-to-end stability and selection size with the Sonnet verifier. Sonnet's own decision flip
  rate was 2% on one pair per request, so a per-issue Jaccard of about 0.92-0.94 is expected.
- **Reproducing a release:** keep the cache with the release record; a rerun from it is byte-identical and costs nothing.

## 8. Token usage and cost

Estimated at Anthropic list prices: Sonnet 5.5 $2 / $10 / $0.10 / $2.50 and Haiku 5.5 $0.10 / $0.50 / $0.01 / $0.125 per
million input / output / cache-read / cache-write tokens (cache write assumed at 1.25x input). Bedrock may price differently;
the tool prints the token counts and the estimate per model at the end of every run.

| Step | Requests | Model | Cost |
|---|---|---|---|
| Cards (842 tests), once; afterwards only new or changed tests | 43 | Sonnet | about $1.0 (measured) |
| Issue areas (89 issues) | 89 | Sonnet | $0.87 (measured) |
| Verify (about 4,700 pairs) with Haiku | about 4,700 | Haiku | $0.48 (measured) |
| Verify (about 4,700 pairs) with Sonnet, the default | about 4,700 | Sonnet | **about $10 (estimated** from $0.002 per pair measured in the propose + verify design) |
| Rerun from the cache | 0 | - | $0 |

- A first run of an 89-issue milestone therefore costs about **$11** with the default Sonnet verifier (about $1.35 with Haiku),
  plus the one-time cards. A later run pays only for new issues and changed tests.
- For comparison, the first design cost $0.7-0.9 per run (one pass, warm cache) and about $5 with the propose + verify stages.
- **Cheaper option, not built yet:** Haiku drops the pairs it scores 0 and Sonnet verifies the rest. Haiku keeps about 2,800
  of the 4,700 pairs and drops only 5 of the 310 pairs Sonnet would accept, so the run would cost about $6-7.

## 9. Further work

- **Stability: largely solved** (section 7). Next: measure the default (Sonnet) verifier end to end on several milestones,
  and build the Haiku pre-filter if the cost matters.
- **Better recall:** give both the issue-area step and the verifier the issue body, not only the title; match a test to an
  issue through neighbouring areas as well (the remaining misses cross area boundaries).
- **Maintaining `areas.json`:** a new feature with no matching area gets weak candidates. Decide who reviews the area list
  when tests are added, and when it is regenerated (every card depends on it).
- **What should happen to issues for which no test is selected?** A quarter to 40% of the issues get no test (22-27 of 102
  for v1.13.1, 17 of 41 for v1.9.2). Some are non-testable (docs, CI, Helm annotations); others are real fixes that no existing test covers. These
  could be flagged for new test cases instead of being silently dropped.
- **How should the output be used in the release process?** As a hard gate (only the selected tests run) or as a
  suggestion that QA reviews and extends? This decides how much instability and how many missed tests we can accept.
