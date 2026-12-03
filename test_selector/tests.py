"""Preprocess the Robot test cases (*.robot only, no *.resource/*.py) into structured JSON.

The model reads this JSON instead of grepping raw files. Built with Robot's own parser, so it is
exactly the set of tests robot can run."""
import ast
import json
import re
from pathlib import Path

from robot.api import TestSuiteBuilder

BDD = re.compile(r"^(Given|When|Then|And|But)\s+", re.I)


def _walk(suite):
    yield from suite.tests
    for child in suite.suites:
        yield from _walk(child)


def _steps(items, depth=0):
    """Flatten a test body into readable lines: `Keyword arg1 arg2`, control structures indented."""
    out = []
    for it in items:
        pad = "  " * depth
        if it.type == "KEYWORD":
            assign = f"{' '.join(it.assign)} " if it.assign else ""  # assign already ends with '='"
            args = " | ".join(it.args)
            out.append(f"{pad}{assign}{BDD.sub('', it.name)}" + (f" | {args}" if args else ""))
        elif it.type.endswith("ROOT"):
            out += _steps(it.body, depth)  # IF/ELSE ROOT, TRY ROOT: only its branches matter
        else:
            cond = getattr(it, "condition", None) or " ".join(getattr(it, "values", ()) or ())
            out.append(f"{pad}{it.type} {cond}".rstrip())
            out += _steps(getattr(it, "body", ()), depth + 1)
    return out


def build(tests_dir):
    """Returns {"<file relative to e2e/>::<test name>": {name, suite, file, tags, doc, steps}} for every test that can run."""
    tests_dir = Path(tests_dir).resolve()
    index = {}
    for test in _walk(TestSuiteBuilder().build(str(tests_dir))):
        tags = {str(t) for t in test.tags}
        if "robot:skip" in tags:
            continue  # can never run
        rel = str(Path(str(test.source)).relative_to(tests_dir.parent))
        index[f"{rel}::{test.name}"] = {
            "name": test.name, "suite": test.parent.name, "file": rel, "tags": sorted(tags),
            "framework": "robot", "doc": " ".join(test.doc.split())[:120], "steps": list(dict.fromkeys(_steps(test.body)))}  # repeated steps add no information
    return dict(sorted(index.items()))


# calls that say nothing about what a pytest test exercises
_NOISE = {"len", "range", "str", "int", "float", "list", "dict", "set", "tuple", "print", "isinstance", "sorted", "enumerate",
          "zip", "sleep", "append", "get", "items", "keys", "values", "format", "join", "split", "strip", "update", "extend",
          "pop", "remove", "min", "max", "sum", "any", "all", "bool", "open", "time", "randrange", "hasattr", "getattr", "map", "filter"}
ARG_MAX = 80  # non-trivial pytest argument expressions (dicts, nested calls ...) are cut here
CALLS_MAX = 60


def _marks(fn):
    out = []
    for d in fn.decorator_list:
        node = d.func if isinstance(d, ast.Call) else d
        if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Attribute) and node.value.attr == "mark":
            out.append(node.attr)  # pytest.mark.<name>
    return out


def _arg(node, src, fixtures):
    """One argument as source text, or None when it says nothing (a fixture such as `client`)."""
    if isinstance(node, ast.Name) and node.id in fixtures:
        return None
    text = " ".join((ast.get_source_segment(src, node) or "").split())
    simple = isinstance(node, (ast.Constant, ast.Name, ast.Attribute, ast.UnaryOp))
    return text if simple or len(text) <= ARG_MAX else text[:ARG_MAX] + "..."


def _calls(fn, src):
    """Explicit function calls in order as `name(arg, key=arg)`, without the fixture arguments of the test."""
    fixtures = {a.arg for a in fn.args.args}
    calls = []
    for n in ast.walk(fn):
        if isinstance(n, ast.Call):
            f = n.func
            name = f.id if isinstance(f, ast.Name) else f.attr if isinstance(f, ast.Attribute) else None
            if not name or name in _NOISE or name.startswith("assert"):
                continue
            args = [_arg(a, src, fixtures) for a in n.args] + [
                f"{k.arg}={v}" if k.arg else v for k in n.keywords for v in [_arg(k.value, src, fixtures)]]
            calls.append((n.lineno, n.col_offset, f"{name}({', '.join(a for a in args if a)})"))
    return list(dict.fromkeys(c for _, _, c in sorted(calls)))[:CALLS_MAX]


def build_pytest(tests_dir):
    """Same index for manager/integration/tests/test_*.py, parsed with ast (the modules need a cluster to import).
    `steps` are the distinct calls of the test with their arguments, in order; the marks are the tags. Statically skipped tests are dropped."""
    tests_dir = Path(tests_dir).resolve()
    index = {}
    for path in sorted(tests_dir.glob("test_*.py")):
        src = path.read_text()
        for fn in ast.parse(src).body:
            if not isinstance(fn, ast.FunctionDef) or not fn.name.startswith("test_"):
                continue
            marks = _marks(fn)
            if "skip" in marks:
                continue
            index[f"pytest/{path.name}::{fn.name}"] = {
                "name": fn.name, "suite": path.stem, "file": path.name, "tags": sorted(set(marks)), "framework": "pytest",
                "doc": " ".join((ast.get_docstring(fn) or "").split())[:250], "steps": _calls(fn, src)}
    return index


def assign_ids(index):
    """Stable short ids (t001 ...) in sorted order; the model answers with ids, never with names."""
    return {f"t{n:03d}": key for n, key in enumerate(index, 1)}


def write_json(index, ids, out_dir):
    """One structured file per .robot file under <out_dir>/tests_json/, and return the compact text for the prompt."""
    out = Path(out_dir) / "tests_json"
    out.mkdir(parents=True, exist_ok=True)
    for f in out.glob("*.json"):
        f.unlink()
    by_file = {}
    for tid, key in ids.items():
        t = index[key]
        by_file.setdefault(t["file"] if t["framework"] == "robot" else f"pytest:{t['file']}", []).append(
            {"id": tid, "name": t["name"], "tags": t["tags"], "doc": t["doc"], "steps": t["steps"]})
    for file, ts in by_file.items():
        (out / (file.replace("/", "__") + ".json")).write_text(json.dumps({"file": file, "tests": ts}, indent=1))
    return "\n".join(json.dumps({"file": f, "tests": ts}, separators=(",", ":"), ensure_ascii=False) for f, ts in by_file.items())
