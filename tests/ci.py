"""The compatibility pass on GitHub's runners (.github/workflows/compatibility.yml).

    python3 -B tests/ci.py coverage          # the runtime tests Pinguin's own workflows ran on the pinned commit
    python3 -B tests/ci.py publish DIR       # the tested FEX and guest root, as an artifact for packaging
    python3 -B tests/ci.py merge DIR...      # one report and evidence.json from the jobs' reports
    python3 -B tests/ci.py components --output FILE         # before packaging: the pin's FEX and root from CI
    python3 -B tests/ci.py accept [--run ID] [--output FILE]  # a successful run with the same inputs as here

Packaging takes FEX and the guest root from the workflow's artifact for the pinned engine: their builds are not
reproducible, so a copy built here would not be the one tested. Verified copies stay in ~/.cache/pinguin/ci-components.

The runtime group's guest suites and unit tests are not run again here: Pinguin's Matrix workflow runs every test of
those suites at the host's and at 16 KiB pages, and its CI workflow runs the unit tests at 4 and 16 KiB, on each push
of its main branch. Coverage reads their results for the pinned commit. Only the translation index timings, which no
Pinguin workflow runs, stay in this pass.
"""
import argparse
from datetime import datetime, timedelta, timezone
import io
import itertools
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

from compatibility import Report, engine_modified, engine_revision, graphical_verdict
from evidence import components, fingerprint, source_ids, verify_mesa
from launch.run import ARCH, ENGINE, FEX, MODES, NATIVE_CACHE, PAGES, REPO, ROOT
from runtime import CASES, PHONE_CASES
from swift import SUITES

API = "https://api.github.com"
WORKFLOW = ".github/workflows/compatibility.yml"
EVIDENCE = "compatibility-evidence"
# Debian's qemu-user 1:10.0.13+ds-0+deb13u1, as on the reference PC (.github/ci/prepare.sh).
QEMU_SHA256 = "73cc2584f119f9e74c85c0a8549dbb6fd104ae3897a06a7500797f9e5b4d0943"
ROWS = [*SUITES, "translation-4k", "translation-16k", "launch", "sdl2", "pinguin-units", "pinguin-matrix",
        "components"]
CACHE = NATIVE_CACHE / "ci-components"
# The components the IPA ships, which must be the bytes the pass ran.
SHIPPED = ("FEX", "root")


def github(url, token=None, raw=False, save=None):
    request = urllib.request.Request(url if url.startswith("https://") else API + url, headers={
        "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "metaldeck-compatibility"})
    if token:
        # Not sent on to the storage an artifact download redirects to.
        request.add_unredirected_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=300) as response:
        if save:
            with open(save, "wb") as out:
                shutil.copyfileobj(response, out, 1 << 20)
            return save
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


def manifest(revision):
    trees = dict(fex=fingerprint(FEX), root=fingerprint(ROOT))
    found = components(qemu=False, runtime=False)
    return dict(name=f"components-{revision[:12]}-{trees['fex'][:16]}-{trees['root'][:16]}", engine=revision,
                trees=trees, **found)


def published(repo, name, key, fetch, days=0):
    """The newest artifact of that name that stays at least `days` more days."""
    limit = datetime.now(timezone.utc) + timedelta(days=days)
    for artifact in fetch(f"/repos/{repo}/actions/artifacts?name={name}&per_page=20", key)["artifacts"]:
        expires = datetime.fromisoformat(artifact["expires_at"].replace("Z", "+00:00"))
        if not artifact["expired"] and expires > limit:
            return artifact
    return None


def publish(report, out, key, fetch=github):
    """Records the FEX and guest root this runner prepared and packs them unless the same bytes stay published."""
    data = manifest(report.revision)
    (report.out / "manifest.json").write_text(json.dumps(data, indent=2) + "\n")
    (report.out / "inputs.json").write_text(json.dumps(dict(
        engine=report.revision, sources=source_ids(REPO), components={part: data[part] for part in SHIPPED}),
        indent=2) + "\n")
    repository = os.environ.get("GITHUB_REPOSITORY")
    if repository and published(repository, data["name"], key, fetch, days=30):
        report.record("components", "PASS", f"{data['name']}, already published")
        return data["name"], False
    out.mkdir(parents=True, exist_ok=True)
    (out / "manifest.json").write_text(json.dumps(data, indent=2) + "\n")
    for name, path in (("fex", FEX), ("root", ROOT)):
        subprocess.run(f"tar -C {shlex.quote(str(path))} -cf - . | zstd -q -T0 -3 -o {shlex.quote(str(out))}/{name}.tar.zst",
                       shell=True, check=True)
    size = sum(path.stat().st_size for path in out.glob("*.tar.zst")) >> 20
    report.record("components", "PASS", f"{data['name']}, {size} MiB")
    return data["name"], True


def obtain(repo, name, key, fetch=github, cache=CACHE):
    """FEX and the guest root of a published artifact, from the local cache once their bytes are verified."""
    record = cache / f"{name}.json"
    if record.is_file():
        data = json.loads(record.read_text())
        paths = {part: cache / f"{part}-{data['trees'][part][:16]}" for part in ("fex", "root")}
        if all(path.is_dir() and fingerprint(path) == data["trees"][part] for part, path in paths.items()):
            return data, paths
    artifact = published(repo, name, key, fetch)
    if not artifact:
        raise ValueError(f"No artifact {name}: run the Compatibility workflow on this pin")
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache) as work:
        work = Path(work)
        print(f"Downloading {name} ({artifact['size_in_bytes'] >> 20} MiB)", flush=True)
        with zipfile.ZipFile(fetch(artifact["archive_download_url"], key, save=work / "artifact.zip")) as archive:
            archive.extractall(work)
        data = json.loads((work / "manifest.json").read_text())
        paths = {}
        for part in ("fex", "root"):
            target = cache / f"{part}-{data['trees'][part][:16]}"
            unpacked = work / part
            unpacked.mkdir()
            subprocess.run(["tar", "-I", "zstd", "-xpf", work / f"{part}.tar.zst", "-C", unpacked], check=True)
            if fingerprint(unpacked) != data["trees"][part]:
                raise ValueError(f"The {part} in {name} differs from its manifest")
            if target.exists():
                shutil.rmtree(target)
            unpacked.rename(target)
            paths[part] = target
        record.write_text(json.dumps(data, indent=2) + "\n")
    return data, paths


def latest(repo, revision, key, fetch=github):
    """The newest published FEX and root built for this engine commit."""
    prefix = f"components-{revision[:12]}-"
    for page in range(1, 6):
        found = fetch(f"/repos/{repo}/actions/artifacts?per_page=100&page={page}", key)["artifacts"]
        for artifact in found:
            if artifact["name"].startswith(prefix) and not artifact["expired"]:
                return artifact["name"]
        if len(found) < 100:
            break
    raise ValueError(f"No FEX and guest root published for Pinguin {revision[:12]}: push the pin and wait for the "
                     "Compatibility workflow, or package with --local-components")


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
    if not any((shard / "manifest.json").is_file() for _, shard in shards):
        problems.append("No published FEX and guest root")
    if found.get("QEMU", {}).get("sha256") != QEMU_SHA256:
        problems.append("QEMU is not the reference 10.0.13 build")
    for problem in problems:
        report.record("merge", "INCOMPLETE", problem)
    status = "PASS" if all(row["result"] == "PASS" for row in report.rows) else "NOT PASSED"
    report.write(status)
    def kept(name):
        path = next((shard / name for _, shard in shards if (shard / name).is_file()), None)
        return json.loads(path.read_text()) if path else None

    run = {key: os.environ.get(f"GITHUB_{key.upper()}") for key in ("repository", "run_id", "run_attempt", "sha", "ref")}
    evidence = dict(schema=1, status=status, engine=report.revision, sources=inputs.get("sources"),
                    components=found, rows=report.rows, run=run, coverage=kept("coverage.json"),
                    published=kept("manifest.json"))
    (report.out / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
    return status == "PASS"


def local_inputs(measure=True):
    if engine_modified(ENGINE):
        raise ValueError("Pinguin includes changes outside the pinned commit")
    verify_mesa(ENGINE)
    found = dict(engine=engine_revision(ENGINE), sources=source_ids(REPO))
    if measure:
        found["components"] = components(qemu=False, runtime=False)
    return found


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
    for part in SHIPPED if "components" in local else ():
        problems += differences(found.get(part), local["components"][part], part)
    publication = evidence.get("published") or {}
    for part in SHIPPED:
        if publication.get(part) != found.get(part):
            problems.append(f"the published {part} is not the tested one")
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


def accept(report, local, repo, key, run_id=None, fetch=github, take=None):
    """Finds a successful run of the workflow whose evidence matches the local inputs and keeps a copy of it. With
    `take`, gets the FEX and guest root that run tested instead of comparing local ones, and returns their paths."""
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
        paths = {}
        if take and not problems:
            try:
                data, paths = take(evidence["published"]["name"])
                problems += [f"downloaded {part} differs" for part in SHIPPED if data[part] != evidence["published"][part]]
            except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
                problems.append(str(error))
        if problems:
            print(f"{run['html_url']}: {'; '.join(problems[:6])}", flush=True)
            continue
        (report.out / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
        (report.out / "ci-results.md").write_text(summary)
        attempt = int((evidence.get("run") or {}).get("run_attempt") or 1)
        again = f", attempt {attempt}: earlier attempts failed" if attempt > 1 else ""
        report.record("ci", "PASS", f"[{run['html_url']}]({run['html_url']}) at {run['head_sha'][:12]}{again}")
        return paths or True
    report.record("ci", "INCOMPLETE", "No successful CI run with these inputs. Push them and wait for "
                                      "the Compatibility workflow, or use --fresh-compatibility.")
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("coverage")
    publishing = commands.add_parser("publish")
    publishing.add_argument("archive", type=Path, help="new directory for the artifact's files")
    merging = commands.add_parser("merge")
    merging.add_argument("reports", nargs="+", type=Path)
    fetching = commands.add_parser("components")
    accepting = commands.add_parser("accept")
    accepting.add_argument("--run", help="a run id of the Compatibility workflow (default: the latest match)")
    for command in (fetching, accepting):
        command.add_argument("--output", type=Path, help="write the paths of the CI's FEX and guest root here; "
                                                         "accept compares PINGUIN_FEX and PINGUIN_ROOT without it")
        command.add_argument("--repository", help="owner/name (default: the origin remote)")
    fetching.set_defaults(run=None)
    args = parser.parse_args()
    if args.command == "components" and not args.output:
        parser.error("components needs --output")
    revision = engine_revision(ENGINE)
    if args.command == "coverage":
        report = Report(["coverage"], revision)
        try:
            coverage(report, revision, token())
        except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
            report.record("pinguin-matrix", "INCOMPLETE", str(error))
        passed = all(row["result"] == "PASS" for row in report.rows)
    elif args.command == "publish":
        report = Report(["components"], revision)
        name, upload = publish(report, args.archive, os.environ.get("GITHUB_TOKEN"))
        with open(os.environ.get("GITHUB_OUTPUT", os.devnull), "a") as out:
            print(f"name={name}", f"upload={str(upload).lower()}", sep="\n", file=out)
        passed = True
    elif args.command == "merge":
        report = Report(["app", "translation", "launch", "sdl2", "coverage"], revision)
        passed = merge(report, args.reports)
    else:
        report = Report(["ci" if args.command == "accept" else "components"], revision)
        passed = None
        try:
            repository = args.repository or slug(subprocess.check_output(
                ["git", "-C", REPO, "remote", "get-url", "origin"], text=True))
            key = token()
            take = (lambda name: obtain(repository, name, key)) if args.output else None
            if args.command == "accept":
                passed = accept(report, local_inputs(measure=not take), repository, key, args.run, take=take)
            else:
                if engine_modified(ENGINE):
                    raise ValueError("Pinguin includes changes outside the pinned commit")
                data, passed = take(latest(repository, revision, key))
                report.record("components", "PASS", data["name"])
        except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
            report.record(args.command, "INCOMPLETE", str(error))
        if args.output and isinstance(passed, dict):
            args.output.write_text(json.dumps({part: str(path) for part, path in passed.items()}) + "\n")
        passed = bool(passed)
    if args.command != "merge":
        report.write("PASS" if passed else "NOT PASSED")
    return int(not passed)


if __name__ == "__main__":
    sys.exit(main())
