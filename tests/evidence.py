"""Reuse complete guest checks on the same host when the tested inputs match."""
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import stat
import subprocess
import sys
import tarfile

from launch.run import CACHE, FEX, NATIVE_CACHE, OUT, QEMU, ROOT, RUNTIME, SYSROOT
from runtime import CASES, digest


def fingerprint(path):
    checksum = hashlib.sha256()

    def visit(name, entry):
        mode = entry.lstat().st_mode
        if stat.S_ISDIR(mode):
            for child in sorted(entry.iterdir()):
                visit(name + "/" + child.name, child)
            value = ""
        elif stat.S_ISLNK(mode):
            value = os.readlink(entry)
        else:
            value = digest(entry)
        checksum.update(json.dumps([name, mode, value]).encode())

    visit("", path)
    return checksum.hexdigest()


def verify_mesa(engine):
    archive = Path(os.environ.get("PINGUIN_MESA_ARCHIVE", NATIVE_CACHE / "mesa-pinguin-release.tar"))
    required = sorted((engine / "tools/mesa/patches").glob("*.patch"))
    try:
        with tarfile.open(archive) as tar:
            metadata = tar.extractfile("Mesa-source.txt").read().decode()
    except (tarfile.TarError, KeyError, AttributeError) as error:
        raise ValueError(f"Missing Mesa release metadata in {archive}") from error
    patches = re.findall(r"^Zink patch: tools/mesa/patches/(.+)$", metadata, re.M)
    if not required or patches != [p.name for p in required]:
        raise ValueError(f"Mesa patch list differs from the engine recipe. Check PINGUIN_MESA_ARCHIVE ({archive})")


def guest_inputs(revision):
    here = Path(__file__).parent
    inputs = {"engine": revision, "host": platform.platform(), "python": sys.version}
    flags = {k: v for k, v in os.environ.items()
             if k.startswith(("QEMU_", "FEX_", "LD_", "VK_", "MESA_", "SDL_", "LIBGL_", "GALLIUM_"))
             or k in ("PATH", "CPATH", "C_INCLUDE_PATH", "LIBRARY_PATH", "CFLAGS", "CPPFLAGS", "LDFLAGS")}
    inputs["environment"] = hashlib.sha256(json.dumps(flags, sort_keys=True).encode()).hexdigest()
    for tool in ("clang", "gcc", "cc", "ld", "make", "readelf"):
        inputs[tool] = subprocess.check_output([tool, "--version"], text=True).splitlines()[0]
    paths = {
        "QEMU": Path(shutil.which(str(QEMU)) or QEMU).resolve(),
        "Mesa": Path(os.environ.get("PINGUIN_MESA_ARCHIVE", NATIVE_CACHE / "mesa-pinguin-release.tar")).resolve(),
        "FEX": FEX.resolve(), "translator": (FEX / "FEX").resolve(), "server": (FEX / "FEXServer").resolve(),
        "sysroot": SYSROOT.resolve(), "runtime": RUNTIME.resolve(),
        "headers": Path(os.environ.get("PINGUIN_KHR", CACHE / "khr/usr/include")).resolve(),
        "SDL3": (CACHE / "libSDL3.so.0").resolve(), "vkcube": (CACHE / "vulkan-tools/usr/bin/vkcube").resolve(),
        "Xtigervnc": Path(shutil.which("Xtigervnc") or OUT / "dev/usr/bin/Xtigervnc").resolve(),
        "X11 headers": Path("/usr/include/X11"), "SDL headers": Path("/usr/include/SDL2"),
        "crt64": Path("/usr/lib/x86_64-linux-gnu/Scrt1.o"),
        "crt32": (OUT / "dev/usr/lib32/Scrt1.o" if (OUT / "dev/usr/lib32/Scrt1.o").exists()
                  else Path("/usr/lib32/Scrt1.o")),
    }
    if "PINGUIN_LD" in os.environ:
        paths["linker"] = Path(os.environ["PINGUIN_LD"]).resolve()
    for name in ("bin", "lib", "etc", "usr", "opt/pinguin/Xtigervnc", "opt/pinguin/glxgears"):
        paths["root/" + name] = ROOT / name
    for name in ("compatibility.py", "runtime.py", "evidence.py", "launch/run.py",
                 "launch/viewer.c", "launch/window.c", "launch/sdl.c"):
        paths[name] = here / name
    for name, path in paths.items():
        inputs[name] = fingerprint(path)
    return inputs


def artifacts(out):
    files = [out / "runtime-build.log"]
    for size in (4, 16):
        for name in ["units", "translation", *(suite.split(".")[0] for suite in CASES)]:
            files.append(out / f"{name}-{size}k.log")
    for name in ("launch", "sdl2"):
        files.extend((out / name, out / f"{name}.log"))
    return files


def save(report, inputs):
    out = report.out
    hashes = {path.name: fingerprint(path) for path in [out / "results.json", *artifacts(out)]}
    receipt = dict(run=out.name, inputs=inputs, hashes=hashes)
    temp = out / "receipt.json"
    temp.write_text(json.dumps(receipt, indent=2) + "\n")
    temp.replace(out.parent / "last-guest-pass.json")


def restore(report, inputs):
    base = report.out.parent
    try:
        receipt = json.loads((base / "last-guest-pass.json").read_text())
        if not re.fullmatch(r"\d{8}T\d{6}\.\d{6}Z", receipt["run"]) or receipt["inputs"] != inputs:
            return
        out = base / receipt["run"]
        files = artifacts(out)
        hashes = {path.name: fingerprint(path) for path in [out / "results.json", *files]}
        if hashes != receipt["hashes"]:
            return
        data = json.loads((out / "results.json").read_text())
        expected = {p.stem for p in files if p.suffix == ".log" and p.name != "runtime-build.log"}
        rows = [row for row in data["rows"] if row["name"] in expected]
        if (data["status"] != "PASS" or data["pinguin"] != report.revision or data["reused_guests"]
                or {r["name"] for r in rows} != expected or len(rows) != len(expected)
                or any(r["result"] != "PASS" for r in rows)):
            return
    except (OSError, KeyError, TypeError, ValueError):
        return
    for path in files:
        if path.is_dir():
            shutil.copytree(path, report.out / path.name)
        else:
            shutil.copyfile(path, report.out / path.name)
    report.rows.extend(rows)
    report.reused = out.name
    print(f"Reused verified guest checks from {out}", flush=True)
