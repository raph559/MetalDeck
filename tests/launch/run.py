"""Exercise a graphical launch on Linux and through MetalDeck's pinned engine."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, ExitStack
from datetime import datetime, timezone
import hashlib
import itertools
import json
import os
from pathlib import Path
from queue import SimpleQueue
import re
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import traceback

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
ENGINE = REPO / "external/pinguin"
OUT = REPO / "build/launch-matrix"
CACHE = Path.home() / ".cache/pinguin"
SYSROOT = Path(os.environ.get("PINGUIN_SYSROOT", CACHE / "sysroot"))
QEMU = os.environ.get("PINGUIN_QEMU", SYSROOT / "usr/bin/qemu-aarch64-static")
NATIVE_CACHE = Path(os.environ.get("PINGUIN_NATIVE_CACHE", CACHE)).resolve()
ROOT = Path(os.environ.get("PINGUIN_ROOT", NATIVE_CACHE / "root")).resolve()
FEX = Path(os.environ.get("PINGUIN_FEX", NATIVE_CACHE / "fex-pinguin-192"))
RUNTIME = NATIVE_CACHE / "downloads/slr4/assembled/usr/lib"
ARCH = {32: ("i386-linux-gnu", "ld-linux.so.2"), 64: ("x86_64-linux-gnu", "ld-linux-x86-64.so.2")}
PAGES = [16384, 4096]
MAPPING_MODES = ["relay-retain", "relay-unmap"]
CHAIN_MODES = ["relay-gl-direct", "relay-gl-fork"]
GL_MODES = ["relay-gl-after", "relay-gl", *CHAIN_MODES]
THREAD_MODES = ["relay-spawn", "relay-thread"]
MODES = ["direct", *MAPPING_MODES, *THREAD_MODES, "path", "once", "burst", "sync", "flush", "worker",
         "relay", "relay-x11"]
SDL_ENV = {"SDL_VIDEODRIVER": "x11", "DBUS_SESSION_BUS_ADDRESS": "unix:path=/run/md-test/no-bus"}


def qemu_options():
    # A host with 5-level paging honours mmap hints above 47 bits, which a 4-level host such as the reference PC never
    # returns: there FEX faulted at startup at 0x800004001000. The reservation keeps the guest below 47 bits.
    cpuinfo = Path("/proc/cpuinfo")
    if cpuinfo.exists() and re.search(r"^flags\s*:.*\bla57\b", cpuinfo.read_text(), re.M):
        return ["-R", str(1 << 47)]
    return []


def copy_sdl(source, libs):
    # Steam's SDL2 compatibility library opens SDL3 dynamically.
    pending = {"libSDL2-2.0.so.0", "libSDL3.so.0"}
    while pending:
        name = pending.pop()
        if (libs / name).exists():
            continue
        path = source / name
        if not path.exists():
            path = source / "pulseaudio" / name
        shutil.copyfile(path, libs / name)
        dynamic = subprocess.check_output(["readelf", "-d", path], text=True, env={**os.environ, "LC_ALL": "C"})
        pending.update(re.findall(r"\(NEEDED\).*\[([^\]]+)\]", dynamic))


def prepare_gl(root):
    mesa = root / "opt/pinguin/mesa"
    mesa.mkdir()
    archive = Path(os.environ.get("PINGUIN_MESA_ARCHIVE", NATIVE_CACHE / "mesa-pinguin-release.tar"))
    subprocess.run(["tar", "xf", archive, "-C", mesa], check=True)
    thunks = root / "opt/pinguin/x86"
    thunks.mkdir()
    (thunks / "thunks-gl.json").write_text(json.dumps({"ThunksDB": {"Vulkan": 1, "GL": 1}}))
    vk = root / "opt/pinguin/vk"
    vk.mkdir()
    shutil.copyfile(ROOT / "opt/pinguin/vk/libvulkan.so.1", vk / "libvulkan.so.1")
    driver = ROOT / "usr/lib/aarch64-linux-gnu/libvulkan_lvp.so"
    icd = {"library_path": str(driver), "api_version": "1.3.0"}
    (root.parent / "lvp.json").write_text(json.dumps({"file_format_version": "1.0.0", "ICD": icd}))


def build(bits, root, translated, modes, engine):
    flags = ["-O2", "-Wall", "-Wextra", "-Werror"]
    graphics = any(mode in GL_MODES for mode in modes)
    ios = engine / "ios/Engine"
    subprocess.run(["cc", *flags, "-pthread", "-I", ios, HERE / "viewer.c", ios / "RFB.c",
                    "-o", root.parent / "viewer"], check=True)
    (root / "tmp").mkdir(parents=True)
    if translated:
        target = root.parent / "linux"
        subprocess.run(["make", "-s", "-j2", "-C", engine, f"BUILD={target}", target / "pinguin-linux"],
                       check=True)
        paths = ["bin", "lib", "etc", "usr/bin", "usr/lib/aarch64-linux-gnu", "usr/lib/ld-linux-aarch64.so.1",
                 "usr/share/X11", "opt/pinguin/Xtigervnc"]
        for path in ["usr/lib/cargo/bin/coreutils/sleep", "usr/share/xkeyboard-config-2"]:
            if (ROOT / path).exists():
                paths.append(path)
        subprocess.run(["cp", "-a", "--reflink=auto", "--parents", *paths, root], check=True, cwd=ROOT)
        for path in ["tmp/.X11-unix", "home/deck", "run", "var/tmp", "var/lib/xkb", "dev", "proc", "sys"]:
            (root / path).mkdir(parents=True, exist_ok=True)
        shutil.copytree(FEX / "usr", root / "tmp/fex/usr", symlinks=True)
        (root / "tmp/fex/usr/bin").mkdir(exist_ok=True)
        for program in ("FEX", "FEXServer"):
            shutil.copy(FEX / program, root / "tmp/fex/usr/bin")
        shutil.copy(engine / "steam/x86-exec", root / "tmp/x86-exec")
        if graphics:
            prepare_gl(root)
    for bit in bits:
        arch, loader = ARCH[bit]
        runtime = root / "opt/pinguin/x86root"
        libs = runtime / "lib" / arch
        libs.mkdir(parents=True)
        for name in (loader, "libc.so.6", "libX11.so.6", "libxcb.so.1", "libXau.so.6", "libXdmcp.so.6"):
            shutil.copyfile(RUNTIME / arch / name, libs / name)
        if graphics:
            for name in ("libstdc++.so.6", "libm.so.6", "libgcc_s.so.1"):
                shutil.copyfile(RUNTIME / arch / name, libs / name)
        (libs / loader).chmod(0o755)
        interpreter = ("lib64/" if bit == 64 else "lib/") + loader
        (runtime / interpreter).parent.mkdir(exist_ok=True)
        (runtime / interpreter).symlink_to(os.path.relpath(libs / loader, (runtime / interpreter).parent))
        dev = OUT / "dev/usr" if (OUT / "dev/usr/lib32/Scrt1.o").exists() else Path("/usr")
        crt = dev / "lib32/Scrt1.o" if bit == 32 else Path("/usr/lib/x86_64-linux-gnu/Scrt1.o")
        headers = ["-isystem", dev / "include/x86_64-linux-gnu", "-isystem", "/usr/include/x86_64-linux-gnu"]
        if any(mode in CHAIN_MODES for mode in modes):
            subprocess.run(["gcc", *flags, f"-m{bit}", *headers, "-pthread", "-fPIE", "-pie", "-nostdlib",
                            crt, HERE / "renderer.c", f"-Wl,--dynamic-linker=/{interpreter}",
                            libs / "libc.so.6", "-o", root / f"tmp/renderer{bit}"], check=True)
        clients = {}
        if any(mode != "sdl2" for mode in modes):
            clients["window"] = "libX11.so.6"
        if "sdl2" in modes:
            copy_sdl(RUNTIME / arch, libs)
            clients["sdl"] = "libSDL2-2.0.so.0"
        for client, library in clients.items():
            gl = ["-DTEST_GLX", f"-Wl,-rpath-link,{RUNTIME / arch}", RUNTIME / arch / "libGL.so.1"] if graphics else []
            subprocess.run(["gcc", *flags, f"-m{bit}", *headers, "-pthread", "-fPIE", "-pie", "-nostdlib", crt, HERE / f"{client}.c",
                            f"-Wl,--dynamic-linker=/{interpreter}", f"-Wl,-rpath-link,{libs}",
                            *gl, libs / library, libs / "libc.so.6", "-o", root / f"tmp/{client}{bit}"],
                           check=True)


@contextmanager
def process(cmd, **kwargs):
    child = subprocess.Popen(cmd, **kwargs)
    try:
        yield child
    finally:
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


def start(stack, root, path, bit, mode, page, log):
    display = ["-geometry", "640x400", "-depth", "24", "-fp", "built-ins", "-nocursor",
               "-nolisten", "tcp", "-SecurityTypes", "None", "-rfbport", "-1", "-rfbunixpath"]
    arch, loader = ARCH[bit]
    client = f"sdl{bit}" if mode == "sdl2" else f"window{bit}"
    extra = SDL_ENV if mode == "sdl2" else {}
    if mode in GL_MODES:
        extra = {"LIBGL_ALWAYS_SOFTWARE": "1"}
    if not page:
        server = shutil.which("Xtigervnc") or OUT / "dev/usr/bin/Xtigervnc"
        pipe, writer = os.pipe()
        with os.fdopen(pipe, "rb") as ready:
            with os.fdopen(writer, "wb"):
                stack.enter_context(process([server, "-displayfd", str(writer), "-nolisten", "unix", "-listen", "local",
                                             *display, path],
                                            pass_fds=(writer,), stdout=log, stderr=log))
            if not select.select([ready], [], [], 10)[0] or not (number := ready.readline().strip()).isdigit():
                raise RuntimeError("private X server did not start")
        libs = root / "opt/pinguin/x86root/lib" / arch
        search = str(libs)
        if mode in GL_MODES:
            drivers = Path(os.environ.get("METALDECK_GL_LIBS", "/usr/lib")) / arch
            search = f"{libs}:{drivers}:{RUNTIME / arch}"
            extra["LIBGL_DRIVERS_PATH"] = str(drivers / "dri")
        helper = [root / f"tmp/renderer{bit}", libs / loader, libs] if mode in CHAIN_MODES else []
        return stack.enter_context(process([libs / loader, "--library-path", search, root / "tmp" / client, mode, *helper],
                                           env={**os.environ, **extra, "DISPLAY": ":" + number.decode()},
                                           stdout=log, stderr=log))

    server = "tmp/fex/usr/bin/fex-emu/Server"
    if (root / server).is_dir():
        shutil.rmtree(root / server)
    wait = (f"n=0; until [ -e /{server}/1000.FEXServer.Socket ]; do "
            'n=$((n+1)); if [ "$n" -gt 100 ]; then echo FEXServer-timeout; exit 1; fi; sleep 0.1; done')
    host = ROOT if mode in GL_MODES else SYSROOT / "usr/aarch64-linux-gnu"
    helper = f" /tmp/renderer{bit}" if mode in CHAIN_MODES else ""
    cmd = [QEMU, *qemu_options(), "-L", host, root.parent / "linux/pinguin-linux", "--root", root,
           "--env", "DISPLAY=:0", "--env", "FEX_PORTABLE=1", "--env", "PINGUIN_FEX_DIR=/tmp/fex",
           "--env", "FEX_ROOTFS=/opt/pinguin/x86root",
           *[arg for key, value in extra.items() for arg in ("--env", f"{key}={value}")],
           "--wait-unix", "/tmp/.X11-unix/X0", "--export-unix", f"/tmp/screen={path}",
           "--", "/opt/pinguin/Xtigervnc", ":0", *display, "/tmp/screen",
           ":::", "/tmp/fex/usr/bin/FEXServer", "-f", "-p", "20",
           ":::", "/bin/sh", "-c", f"{wait}; /bin/bash /tmp/x86-exec /tmp/{client} {mode}{helper}; echo fixture-status=$?"]
    for stale in ("tmp/.X0-lock", "tmp/.X11-unix/X0", "tmp/screen"):
        (root / stale).unlink(missing_ok=True)
    env = {**os.environ, "PINGUIN_NATIVE_PAGE_SIZE": str(page), "PINGUIN_NATIVE_EMULATE_LOW4G": "1",
           "PINGUIN_NATIVE_FEX_JIT": "native", "PINGUIN_NATIVE_FEX_JIT_MB": "272"}
    if mode.startswith("relay"):
        env.update(PINGUIN_NATIVE_IPC_TRACE="1", PINGUIN_NATIVE_PROFILE="1")
    if mode in GL_MODES:
        env.update(PINGUIN_TEST_VK=str(ROOT / "usr/lib/aarch64-linux-gnu/libvulkan.so.1"),
                   VK_DRIVER_FILES=str(root.parent / "lvp.json"), LP_NUM_THREADS="2")
    return stack.enter_context(process(cmd, env=env, stdout=log, stderr=log))


def confirmed(lines, mode=None):
    stages = [b"1", b"2", b"3"]
    if mode in CHAIN_MODES:
        order = [b"input 1", b"GL verified 1", b"GL verified 2", b"chain command",
                 b"renderer " + mode.rsplit("-", 1)[1].encode(), b"chain request a",
                 b"chain request b", b"chain request c", b"chain request d", b"chain window received d",
                 b"input 2", b"chain request e", b"chain window received e", b"input 3",
                 b"renderer complete", b"chain collected", b"complete"]
        indices = [lines.find(b"fixture " + marker + b"\n") for marker in order]
        if -1 in indices or indices != sorted(indices) or b"fork deadlock:" in lines:
            return False
        launched = lines.find(b"fixture chain launched\n")
        if not lines.find(b"fixture chain command\n") < launched < lines.find(b"fixture chain request d\n"):
            return False
        if re.findall(rb"fixture chain request ([a-z])\n", lines) != [b"a", b"b", b"c", b"d", b"e"]:
            return False
    elif mode in GL_MODES:
        order = [b"GL verified 1", b"relay started", b"relay thread created"]
        second = [b"GL draw 2", b"GL verified 2"]
        response = [b"relay command", b"worker mapping intact", b"relay thread joined"]
        order += second + response if mode == "relay-gl" else response + second
        indices = [lines.find(b"fixture " + marker + b"\n") for marker in order]
        if -1 in indices or indices != sorted(indices):
            return False
        mode = "relay-spawn"
    if mode in MAPPING_MODES or mode in THREAD_MODES:
        intact = lines.find(b"fixture worker mapping intact\n")
        if intact < 0:
            return False
        released = lines.find(b"fixture relay unmap complete\n")
        if mode != "relay-retain" and not 0 <= released < intact:
            return False
        if mode in THREAD_MODES:
            requested, created, running, joined = (lines.find(b"fixture relay thread " + step + b"\n")
                                                   for step in (b"requested", b"created", b"running", b"joined"))
            if not (released < requested < created < joined and requested < running < joined and intact < joined):
                return False
            if mode == "relay-thread" and running > intact:
                return False
            if mode == "relay-spawn" and created > intact:
                return False
    return (re.findall(rb"viewer confirmed (\d+)", lines) == stages
            and re.findall(rb"fixture input (\d+)", lines) == stages
            and b"fixture complete" in lines)


def last_observation(data):
    failure = re.search(r"^fixture renderer failed at (.*)$", data, re.M)
    if failure:
        return f"renderer failed at {failure[1]}"
    if "fixture GL draw 2" in data and "fixture GL verified 2" not in data:
        trace = data.rsplit("fixture GL draw 2", 1)[-1]
        if re.search(r"fork: pid \d+ waits for child before syscall 19780\b", trace):
            return "waiting for child before graphics host call"
        return "second GL draw started"
    failure = re.search(r"^fixture executable path failed with errno (\d+)$", data, re.M)
    if failure:
        return f"executable path resolution failed with errno {failure[1]}"
    markers = re.findall(r"^fixture (started|relay (?:started|display ready|unmap started|unmap complete|complete)|"
                         r"relay thread (?:requested|created|running|joined)|video driver \w+|"
                         r"chain (?:command|launched|request [a-e]|sent [de] to window|window received [de]|collected)|"
                         r"renderer (?:direct|fork|complete)|"
                         r"window created|surface \d+x\d+|filled \d+|drew \d+|input \d+|complete)$", data, re.M)
    last = markers[-1] if markers else "before client output"
    if "fork deadlock:" in data:
        return f"{last}, fork deadlock"
    if last.startswith("chain "):
        return last
    if last == "relay thread requested":
        trace = data.rsplit("fixture relay thread requested", 1)[-1]
        wait = re.search(r"fork: pid \d+ waits for child before (?:shared )?clone \(flags (0x[0-9a-f]+)\)", trace)
        if wait and int(wait[1], 16) & 0x10000:
            return "parent waiting for child before thread creation"
    if last == "relay thread created" and "fixture relay thread running" not in data:
        return "thread created, no start reported"
    if last == "relay unmap started":
        trace = data.rsplit("fixture relay unmap started", 1)[-1]
        if re.search(r"fork: pid \d+ waits for child before syscall 215\b", trace):
            return "parent waiting for child before munmap"
    if last == "relay started":
        trace = data.rsplit("fixture relay started", 1)[-1]
        connections = set(re.findall(r"x11 connect: pid (\d+) fd (\d+) socket (\d+)", trace))
        waits = re.findall(r"ipc wait: pid (\d+) tid \d+ frozen syscall 73 nfds 1 watch (\d+) mask 1 "
                           r"socket (\d+)/0 stream ready 1 queued ([1-9]\d*) rx \d+ tx \d+", trace)
        for pid, fd, sock, queued in reversed(waits):
            if (pid, fd, sock) in connections:
                return f"{last}, suspended X11 client with {queued} bytes queued"
    calls = re.findall(r"spent the most in (\w+) (\d+) x,", data)
    if calls and last != "complete":
        name, count = max(calls, key=lambda pair: int(pair[1]))
        return f"{last}, {count} {name} calls in one sample"
    return last


def run(root, bit, mode, page, timeout, logfile):
    with tempfile.TemporaryDirectory() as work, logfile.open("wb") as log, ExitStack() as stack:
        path = Path(work) / "screen"
        app = start(stack, root, path, bit, mode, page, log)
        viewer = None
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if viewer is None and path.is_socket():
                with socket.socket(socket.AF_UNIX) as sock:
                    try:
                        sock.connect(str(path))
                    except (FileNotFoundError, ConnectionRefusedError):
                        # The relay publishes its socket before listen() completes.
                        pass
                    else:
                        command = [root.parent / "viewer"]
                        if mode == "sdl2":
                            command.append("--keyboard")
                        viewer = stack.enter_context(process(command, stdin=sock, stdout=log, stderr=log))
            if app.poll() is not None or (viewer and viewer.poll() not in (0, None)):
                break
            if page:
                data = logfile.read_bytes()
                if b"PINGUIN cannot run " in data or b"FEXServer-timeout" in data:
                    raise RuntimeError("engine startup failed")
                if re.search(rb"fixture-status=\d+\n", data):
                    break
            time.sleep(0.1)
        else:
            raise RuntimeError(f"timeout after {timeout} s")
        lines = logfile.read_bytes()
        if page and mode in GL_MODES and b"fixture GL renderer zink " not in lines:
            raise RuntimeError("expected Zink in the translated client")
        clean = b"fixture-status=0\n" in lines if page else app.poll() == 0
        if viewer and clean:
            viewer.wait(timeout=2)
            lines = logfile.read_bytes()
        if not (viewer and viewer.returncode == 0 and confirmed(lines, mode) and clean):
            raise RuntimeError("launch did not complete")


def verify_fex(engine):
    subprocess.run([sys.executable, "-B", engine / "tools/fex/verify-build.py", FEX], check=True)


def version_info(translated, engine):
    head = subprocess.check_output(["git", "-C", engine, "rev-parse", "HEAD"], text=True).strip()
    versions = [f"Pinguin {head}"]
    if translated:
        verify_fex(engine)
        versions += ["FEX " + (FEX / "COMMIT").read_text().strip(),
                     subprocess.check_output([QEMU, "--version"], text=True).splitlines()[0]]
        for program in ("FEX", "FEXServer"):
            with (FEX / program).open("rb") as stream:
                versions.append(f"{program} SHA256 {hashlib.file_digest(stream, 'sha256').hexdigest()}")
    return versions


def run_cases(root, args, runs, stop_file=None):
    translated = list(itertools.product(args.pages, args.bits, args.modes))
    workers = min(args.workers, len(translated))
    roots = SimpleQueue()
    roots.put(root)
    for index in range(1, workers):
        private = root.with_name(f"root-{index}")
        subprocess.run(["cp", "-a", "--reflink=auto", root, private], check=True)
        roots.put(private)

    def execute(case):
        if stop_file and stop_file.exists():
            return None
        page, bit, mode = case
        logfile = runs / f"{page or 'native'}-{bit}-{mode}.log"
        local = root.parent / logfile.name
        result = "PASS"
        private = roots.get()
        began = time.monotonic()
        try:
            run(private, bit, mode, page, args.timeout, local)
        except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
            with local.open("a") as log:
                traceback.print_exc(file=log)
            print(error, flush=True)
            result = "FAIL"
            if stop_file:
                stop_file.touch()
        finally:
            roots.put(private)
        elapsed = time.monotonic() - began
        data = local.read_text(errors="replace")
        shutil.copyfile(local, logfile)
        return case, logfile, result, elapsed, data

    yield from filter(None, map(execute, itertools.product([0], args.bits, args.modes)))
    if workers <= 1:
        yield from filter(None, map(execute, translated))
    else:
        with ThreadPoolExecutor(max_workers=workers) as pool:
            yield from filter(None, pool.map(execute, translated))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", type=Path, default=ENGINE, help="engine checkout to test")
    parser.add_argument("--bits", type=int, nargs="+", choices=ARCH, default=list(ARCH))
    parser.add_argument("--modes", nargs="+", choices=[*MODES, *GL_MODES, "sdl2"], default=MODES)
    parser.add_argument("--pages", type=int, nargs="*", choices=PAGES, default=PAGES,
                        help="include these translated page sizes in addition to the native reference")
    parser.add_argument("--timeout", type=int, default=60)
    parser.add_argument("--workers", type=int, default=1, help="concurrent translated cases in separate guest roots")
    parser.add_argument("--output", type=Path, help="new directory for the logs and report")
    parser.add_argument("--stop-file", type=Path, help="signal a failure to other groups and stop scheduling cases")
    args = parser.parse_args()
    if set(args.modes).intersection(GL_MODES) and set(args.modes).difference(GL_MODES):
        parser.error("run GLX cases separately")
    if args.workers < 1:
        parser.error("--workers must be positive")
    for values in (args.pages, args.bits, args.modes):
        if len(set(values)) != len(values):
            parser.error("duplicate page, word size or mode")
    versions = version_info(args.pages, args.engine)
    if args.pages and set(args.modes).intersection(GL_MODES):
        mesa = Path(os.environ.get("PINGUIN_MESA_ARCHIVE", NATIVE_CACHE / "mesa-pinguin-release.tar"))
        for component in (mesa, ROOT / "opt/pinguin/vk/libvulkan.so.1"):
            with component.open("rb") as stream:
                versions.append(f"{component.name} SHA256 {hashlib.file_digest(stream, 'sha256').hexdigest()}")
    runs = args.output or OUT / datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
    runs.mkdir(parents=True)
    summary = runs / "results.md"
    print(summary, flush=True)
    report = ["# Launch checks", "", *versions, "",
              "Each row requires three verified frames, three input acknowledgements and a clean exit.", "",
              "| Target | Bits | Mode | Frames | Inputs | Exit | Last observation | Seconds | Result |",
              "| --- | ---: | --- | ---: | ---: | ---: | --- | ---: | --- |"]
    failed = total = 0
    references = set()
    cases = []
    with tempfile.TemporaryDirectory() as work:
        root = Path(work) / "root"
        build(args.bits, root, args.pages, args.modes, args.engine.resolve())
        for (page, bit, mode), logfile, result, elapsed, data in run_cases(root, args, runs, args.stop_file):
            total += 1
            if not page and result == "PASS":
                references.add((bit, mode))
            if page and (bit, mode) not in references:
                result = "INCONCLUSIVE"
            if result != "PASS":
                failed += 1
            frames = len(re.findall(r"viewer confirmed \d+", data))
            inputs = len(re.findall(r"fixture input \d+", data))
            exit_match = re.search(r"fixture-status=(\d+)", data)
            code = exit_match[1] if exit_match else ("0" if result == "PASS" else "?")
            observation = last_observation(data)
            cases.append(dict(target=page or "native", bits=bit, mode=mode, frames=frames, inputs=inputs,
                              exit=code, observation=observation, seconds=round(elapsed, 2),
                              result=result, log=logfile.name))
            print(result, logfile.stem, f"frames={frames} inputs={inputs} exit={code}", flush=True)
            report.append(f"| {page or 'native'} | {bit} | {mode} | {frames} | {inputs} | {code} | "
                          f"{observation} | {elapsed:.2f} | [{result}]({logfile.name}) |")
            summary.write_text("\n".join(report) + "\n")
    expected = (1 + len(args.pages)) * len(args.bits) * len(args.modes)
    score = f"{total - failed} of {expected} passed."
    if total < expected:
        score += f" Stopped with {expected - total} cases unrun."
    print(score)
    summary.write_text("\n".join([*report, "", score, ""]))
    (runs / "results.json").write_text(json.dumps(dict(versions=versions, cases=cases), indent=2) + "\n")
    return bool(failed) or total != expected


if __name__ == "__main__":
    raise SystemExit(main())
