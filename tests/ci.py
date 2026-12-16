"""The compatibility pass on GitHub's runners (.github/workflows/compatibility.yml).

    python3 -B tests/ci.py coverage          # the runtime tests Pinguin's own workflows ran on the pinned commit
    python3 -B tests/ci.py merge DIR...      # one report and evidence.json from the jobs' reports
    python3 -B tests/ci.py accept [--run ID] # before packaging: a successful run with the same inputs as here

The runtime group's guest suites and unit tests are not run again here: Pinguin's Matrix workflow runs every test of
those suites at the host's and at 16 KiB pages, and its CI workflow runs the unit tests at 4 and 16 KiB, on each push
of its main branch. Coverage reads their results for the pinned commit. Only the translation index timings, which no
Pinguin workflow runs, stay in this pass.
"""
import argparse
import io
import itertools
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import urllib.request
import zipfile

from compatibility import Report, engine_modified, engine_revision, graphical_verdict
from evidence import components, source_ids, verify_mesa
from launch.run import ARCH, ENGINE, MODES, PAGES, REPO
from runtime import CASES, PHONE_CASES
from swift import SUITES

API = "https://api.github.com"
WORKFLOW = ".github/workflows/compatibility.yml"
EVIDENCE = "compatibility-evidence"
# Debian's qemu-user 1:10.0.13+ds-0+deb13u1, as on the reference PC (.github/ci/prepare.sh).
QEMU_SHA256 = "73cc2584f119f9e74c85c0a8549dbb6fd104ae3897a06a7500797f9e5b4d0943"
ROWS = [*SUITES, "translation-4k", "translation-16k", "launch", "sdl2", "pinguin-units", "pinguin-matrix"]
# The components the IPA ships, which must be the bytes the pass ran.
SHIPPED = ("FEX", "root")


def github(url, token=None, raw=False):
    request = urllib.request.Request(url if url.startswith("https://") else API + url, headers={
        "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "metaldeck-compatibility"})
    if token:
        # Not sent on to the storage an artifact download redirects to.
        request.add_unredirected_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read()
    return data if raw else json.loads(data)


def token():
    for name in ("GH_TOKEN", "GITHUB_TOKEN"):
        if os.environ.get(name):
            return os.environ[name]
    for gh in ("gh", "gh.exe"):
        try:
            found = subprocess.run([gh, "auth", "token"], capture_output=True, text=True)
        except OSError:
            continue
        if found.returncode == 0 and found.stdout.strip():
            return found.stdout.strip()
    raise ValueError("Artifact downloads need a GitHub token: set GH_TOKEN or sign in with gh")


def slug(url):
    match = re.search(r"github\.com[:/]([\w.-]+/[\w.-]+?)(?:\.git)?/?$", url.strip())
    if not match:
        raise ValueError(f"Not a GitHub repository: {url}")
    return match[1]


def engine_repository():
    return slug(subprocess.check_output(["git", "-C", REPO, "config", "-f", ".gitmodules",
                                         "submodule.external/pinguin.url"], text=True))


def test_results(log):
    """Each test's result in unittest -v output, where a test's own output can come between its name and result."""
    results, current = {}, None
    for line in log.splitlines():
        header = re.match(r"(test\w*) \(([\w.]+)\)", line)
        if header:
            current = header[2]
            results[current] = None
            line = line[header.end():]
        if current and results[current] is None:
            found = re.search(r"(?:^|\.\.\. )(ok|FAIL|ERROR|skipped|expected failure|unexpected success)\b", line)
            if found:
                results[current] = found[1]
    for failure in re.finditer(r"^(?:FAIL|ERROR): \w+ \(([\w.]+)\)", log, re.M):
        results[failure[1]] = "FAIL"
    return results


def required_tests():
    for suite, cases in CASES.items():
        for mode, case in itertools.product(("pc", "phone"), cases):
            yield mode, f"test_native_{suite}.test_{case}"
    for suite, cases in PHONE_CASES.items():
        for case in cases:
            yield "phone", f"test_native_{suite}.test_{case}"


def completed(repo, workflow, revision, key, fetch):
    runs = fetch(f"/repos/{repo}/actions/workflows/{workflow}/runs?head_sha={revision}&per_page=20", key)
    return [run for run in runs["workflow_runs"] if run["status"] == "completed"]


def matrix_logs(repo, run, key, fetch):
    logs = {}
    found = fetch(f"/repos/{repo}/actions/runs/{run['id']}/artifacts?per_page=100", key)["artifacts"]
    for artifact in found:
        if artifact["name"].startswith("matrix-") and not artifact["expired"]:
            with zipfile.ZipFile(io.BytesIO(fetch(artifact["archive_download_url"], key, raw=True))) as archive:
                for name in archive.namelist():
                    if name.endswith(".log"):
                        logs[Path(name).name] = archive.read(name).decode(errors="replace")
    return logs


def coverage(report, revision, key, fetch=github):
    """Records whether Pinguin's workflows ran the runtime group's unit tests and suites on this commit."""
    repo = engine_repository()
    record = dict(repository=repo, units=None, matrix=None, tests={})
    units = completed(repo, "ci.yml", revision, key, fetch)
    if units and units[0]["conclusion"] == "success":
        record["units"] = units[0]["html_url"]
        report.record("pinguin-units", "PASS", f"make check at 4 and 16 KiB pages in {units[0]['html_url']}")
    else:
        state = units[0]["conclusion"] if units else "no completed run"
        report.record("pinguin-units", "INCOMPLETE", f"Pinguin's CI workflow on {revision[:12]}: {state}")
    for run in completed(repo, "matrix.yml", revision, key, fetch):
        logs = matrix_logs(repo, run, key, fetch)
        if not logs:
            continue
        results = {}
        for name, text in logs.items():
            results.setdefault(name.split("-", 1)[0], {}).update(test_results(text))
        tests = list(required_tests())
        record["matrix"] = run["html_url"]
        record["tests"] = {f"{mode} {test}": results.get(mode, {}).get(test) or "absent" for mode, test in tests}
        missing = [name for name, result in record["tests"].items() if result != "ok"]
        if missing:
            report.record("pinguin-matrix", "FAIL" if any(record["tests"][name] == "FAIL" for name in missing)
                          else "INCOMPLETE", f"not ok in {run['html_url']}: {', '.join(missing[:5])}")
        else:
            report.record("pinguin-matrix", "PASS", f"{len(tests)} selected results ok in {run['html_url']}")
        break
    else:
        report.record("pinguin-matrix", "INCOMPLETE",
                      f"No Matrix run of Pinguin {revision[:12]} with its logs (kept 5 days)")
    (report.out / "coverage.json").write_text(json.dumps(record, indent=2) + "\n")


def merge_cases(out, shards, group, modes, revision):
    """One results.json for a graphical group from the jobs that ran parts of it, then its verdict on all cases."""
    versions, cases, seen = None, [], {}
    for name, shard in shards:
        path = shard / group / "results.json"
        if not path.is_file():
            continue
        data = json.loads(path.read_text())
        if versions not in (None, data["versions"]):
            return "INCOMPLETE", f"{name} ran other components"
        versions = data["versions"]
        for case in data["cases"]:
            key = (case["target"], case["bits"], case["mode"])
            case = dict(case, log=f"shards/{name}/{group}/{case['log']}")
            if key in seen:
                # Every job runs the native references of its word size.
                if case["result"] != "PASS":
                    cases[seen[key]] = case
                continue
            seen[key] = len(cases)
            cases.append(case)
    out = out / group
    out.mkdir(exist_ok=True)
    (out / "results.json").write_text(json.dumps(dict(versions=versions or [], cases=cases), indent=2) + "\n")
    result = graphical_verdict(out / "results.json", modes, revision)
    passed = sum(case["result"] == "PASS" for case in cases)
    expected = (1 + len(PAGES)) * len(ARCH) * len(modes)
    return result, f"{passed} of {expected} passed"


def merge(report, directories):
    """Combines the jobs' reports into one, with evidence.json when every check passed on the same inputs."""
    shards = []
    for directory in directories:
        target = report.out / "shards" / directory.name
        shutil.copytree(directory, target)
        shards.append((directory.name, target))
    inputs, problems = {}, []
    for name, shard in shards:
        data = json.loads((shard / "results.json").read_text())
        if data["pinguin"] != report.revision:
            problems.append(f"{name} tested Pinguin {data['pinguin']}")
        if data["status"] != "PASS":
            problems.append(f"{name}: {data['status']}")
        for row in data["rows"]:
            if row["name"] in ("launch", "sdl2"):
                continue
            if any(row["name"] == other["name"] for other in report.rows):
                problems.append(f"{row['name']} ran twice")
            report.rows.append(row)
        if (shard / "inputs.json").is_file():
            recorded = json.loads((shard / "inputs.json").read_text())
            for field in ("engine", "sources"):
                if inputs.setdefault(field, recorded[field]) != recorded[field]:
                    problems.append(f"{name} ran other {field}")
            for part, value in recorded["components"].items():
                if inputs.setdefault("components", {}).setdefault(part, value) != value:
                    problems.append(f"{name} ran another {part}")
        elif data["groups"] != ["coverage"]:
            problems.append(f"{name} has no inputs.json")
    for group, modes in (("launch", MODES), ("sdl2", ["sdl2"])):
        result, detail = merge_cases(report.out, shards, group, modes, report.revision)
        report.record(group, result, detail)
    names = [row["name"] for row in report.rows]
    problems += [f"{name} did not run" for name in ROWS if name not in names]
    if inputs.get("engine") != report.revision:
        problems.append("The recorded engine is not the pinned one")
    found = inputs.get("components", {})
    for part in ("QEMU", *SHIPPED, "runtime"):
        if part not in found:
            problems.append(f"No record of {part}")
    if found.get("QEMU", {}).get("sha256") != QEMU_SHA256:
        problems.append("QEMU is not the reference 10.0.13 build")
    for problem in problems:
        report.record("merge", "INCOMPLETE", problem)
    status = "PASS" if all(row["result"] == "PASS" for row in report.rows) else "NOT PASSED"
    report.write(status)
    coverage_file = next((shard / "coverage.json" for _, shard in shards if (shard / "coverage.json").is_file()), None)
    run = {key: os.environ.get(f"GITHUB_{key.upper()}") for key in ("repository", "run_id", "run_attempt", "sha", "ref")}
    evidence = dict(schema=1, status=status, engine=report.revision, sources=inputs.get("sources"),
                    components=found, rows=report.rows, run=run,
                    coverage=json.loads(coverage_file.read_text()) if coverage_file else None)
    (report.out / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
    return status == "PASS"


def local_inputs():
    if engine_modified(ENGINE):
        raise ValueError("Pinguin includes changes outside the pinned commit")
    verify_mesa(ENGINE)
    return dict(engine=engine_revision(ENGINE), sources=source_ids(REPO),
                components=components(qemu=False, runtime=False))


def differences(expected, found, label):
    if expected == found:
        return []
    if not isinstance(expected, dict) or not isinstance(found, dict):
        return [label]
    keys = sorted(set(expected) | set(found))
    return [f"{label} {key}" for key in keys if expected.get(key) != found.get(key)]


def mismatches(evidence, local):
    problems = []
    if evidence.get("schema") != 1 or evidence.get("status") != "PASS":
        problems.append("the pass did not succeed")
    if evidence.get("engine") != local["engine"]:
        problems.append(f"Pinguin {str(evidence.get('engine'))[:12]} instead of {local['engine'][:12]}")
    problems += differences(evidence.get("sources"), local["sources"], "source")
    found = evidence.get("components") or {}
    if (found.get("QEMU") or {}).get("sha256") != QEMU_SHA256:
        problems.append("QEMU is not the reference 10.0.13 build")
    for part in SHIPPED:
        problems += differences(found.get(part), local["components"][part], part)
    rows = {row["name"]: row["result"] for row in evidence.get("rows", [])}
    problems += [f"{name} {rows.get(name, 'missing')}" for name in ROWS if rows.get(name) != "PASS"]
    return problems


def evidence_of(repo, run, key, fetch):
    found = fetch(f"/repos/{repo}/actions/runs/{run['id']}/artifacts?name={EVIDENCE}", key)["artifacts"]
    usable = [artifact for artifact in found if not artifact["expired"]]
    if not usable:
        return None, None
    with zipfile.ZipFile(io.BytesIO(fetch(usable[0]["archive_download_url"], key, raw=True))) as archive:
        evidence = json.loads(archive.read("evidence.json"))
        summary = archive.read("results.md").decode() if "results.md" in archive.namelist() else ""
    return evidence, summary


def accept(report, local, repo, key, run_id=None, fetch=github):
    """Finds a successful run of the workflow whose evidence matches the local inputs and keeps a copy of it."""
    if run_id:
        runs = [fetch(f"/repos/{repo}/actions/runs/{run_id}", key)]
    else:
        runs = fetch(f"/repos/{repo}/actions/workflows/{Path(WORKFLOW).name}/runs?status=success&per_page=50",
                     key)["workflow_runs"]
    for run in runs:
        problems = []
        if str(run.get("path")).split("@")[0] != WORKFLOW or run.get("conclusion") != "success":
            problems.append(f"not a successful run of {WORKFLOW}")
        evidence, summary = evidence_of(repo, run, key, fetch) if not problems else (None, None)
        if evidence is None and not problems:
            problems.append("no evidence (expired or missing)")
        if evidence is not None:
            if str((evidence.get("run") or {}).get("run_id")) != str(run["id"]):
                problems.append("evidence from another run")
            problems += mismatches(evidence, local)
        if problems:
            print(f"{run['html_url']}: {'; '.join(problems[:6])}", flush=True)
            continue
        (report.out / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
        (report.out / "ci-results.md").write_text(summary)
        report.record("ci", "PASS", f"[{run['html_url']}]({run['html_url']}) at {run['head_sha'][:12]}")
        return True
    report.record("ci", "INCOMPLETE", "No successful CI run with these inputs. Push them and wait for "
                                      "the Compatibility workflow, or use --fresh-compatibility.")
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("coverage")
    merging = commands.add_parser("merge")
    merging.add_argument("reports", nargs="+", type=Path)
    accepting = commands.add_parser("accept")
    accepting.add_argument("--run", help="a run id of the Compatibility workflow (default: the latest match)")
    accepting.add_argument("--repository", help="owner/name (default: the origin remote)")
    args = parser.parse_args()
    revision = engine_revision(ENGINE)
    if args.command == "coverage":
        report = Report(["coverage"], revision)
        try:
            coverage(report, revision, token())
        except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
            report.record("pinguin-matrix", "INCOMPLETE", str(error))
        passed = all(row["result"] == "PASS" for row in report.rows)
    elif args.command == "merge":
        report = Report(["app", "translation", "launch", "sdl2", "coverage"], revision)
        passed = merge(report, args.reports)
    else:
        report = Report(["ci"], revision)
        try:
            local = local_inputs()
            repository = args.repository or slug(subprocess.check_output(
                ["git", "-C", REPO, "remote", "get-url", "origin"], text=True))
            passed = accept(report, local, repository, token(), args.run)
        except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
            report.record("ci", "INCOMPLETE", str(error))
            passed = False
    if args.command != "merge":
        report.write("PASS" if passed else "NOT PASSED")
    return int(not passed)


if __name__ == "__main__":
    sys.exit(main())
