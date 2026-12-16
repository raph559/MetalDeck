"""Build build/MetalDeck-<version>.ipa: the MetalDeck app, the Pinguin engine, its Linux root and graphics frameworks.

Runs on Linux (or WSL) with an iOS SDK installed as a Swift SDK and swiftly's toolchain first on PATH, after
external/pinguin/tools/host-toolchain.sh has prepared the cross toolchain. The guest root, ANGLE and KosmicKrisp come from
Pinguin's own packager (external/pinguin/ios/tools/package.py), so they always match the pinned engine. FEX and the
guest root are the ones the Compatibility workflow tested for the pinned engine (tests/ci.py), unless
--local-components takes PINGUIN_FEX and PINGUIN_ROOT. The IPA is unsigned: LiveContainer signs it on install.

    python3 tools/package.py             # the IPA
    python3 tools/package.py --check     # only compile and link the app binary
    python3 tools/package.py --compatibility  # check compatibility before packaging
    python3 tools/package.py --fresh-compatibility  # repeat all checks even for unchanged inputs
    python3 tools/package.py --ci-compatibility  # package from the Compatibility workflow's run on these inputs
    python3 tools/package.py --local-components  # this machine's FEX and guest root instead of the CI's
    python3 tools/package.py -j 2        # limit concurrent compiler jobs
"""

from pathlib import Path
import argparse
import concurrent.futures
import importlib.util
import json
import os
import platform
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import zipfile

REPO = Path(__file__).resolve().parents[1]
PINGUIN = REPO / "external/pinguin"
# Pinguin's iOS runtime that any embedding app needs: the screen, sound, controller, HUD, Steam installer.
ENGINE = PINGUIN / "ios/Engine"
STORES = REPO / "Stores"
STORES_INCLUDE = STORES / "include"
BUILD = REPO / "build"
# Compiled objects, kept between builds: only sources that changed are compiled again.
OBJECTS = BUILD / "objects"
DEPLOYMENT = "16.0"
sys.path.insert(0, str(PINGUIN / "ios/tools"))
_spec = importlib.util.spec_from_file_location("pinguin_package", PINGUIN / "ios/tools/package.py")
pinguin = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pinguin)

# Pinguin's packager writes its helper programs here instead of into the submodule.
pinguin.BUILD = BUILD / "pinguin"

# This toolchain's ld64.lld prints this for every iOS link; any other linker output fails the build.
KNOWN_LINKER_NOTICE = re.compile(r"^ld64\.lld: warning: This version of lld does not support linking for platform iOS\. "
                                 r"Proceed at your own risk\.$")


def swift_resources(sdk):
    for parent in sdk.parents:
        candidate = parent / "Toolchains/XcodeDefault.xctoolchain/usr/lib/swift"
        if (candidate / "iphoneos").is_dir():
            return candidate
    raise RuntimeError(f"No Swift resource directory next to {sdk}")


def compiler():
    flags = [str(flag) for flag in pinguin.ios_compiler()]
    target = flags.index("-target")
    flags[target + 1] = f"arm64-apple-ios{DEPLOYMENT}"
    return flags


def unchanged(output, stamp, key, inputs):
    """Whether `output` came from the same command and no input changed since."""
    if not output.exists() or not stamp.exists() or stamp.read_text() != key:
        return False
    built = output.stat().st_mtime
    return all(path.exists() and path.stat().st_mtime <= built for path in inputs)


def dependencies(depfile):
    if not depfile.exists():
        return [depfile]
    rule = depfile.read_text().replace("\\\n", " ").split(":", 1)[1]
    return [Path(name.replace("\\ ", " ")) for name in re.split(r"(?<!\\)\s+", rule.strip()) if name]


def compile_stores(sdk, jobs=None):
    """Builds Stores/ as an arm64 iOS static library unless its inputs are unchanged."""
    output = STORES / "target/aarch64-apple-ios/release/libmetaldeckstores.a"
    stamp = OBJECTS / "stores.cmd"
    clang = shutil.which("clang") or "clang"
    ar = shutil.which("llvm-ar") or shutil.which("ar") or "ar"
    command = ["cargo", "rustc", "--lib", "--release", "--target", "aarch64-apple-ios", "--", "-D", "warnings"]
    # The aes crate uses the ARMv8 AES instructions only when asked, and decrypts each chunk in software otherwise.
    rustflags = "--cfg aes_armv8"
    env = {
        **os.environ,
        "CARGO_TARGET_AARCH64_APPLE_IOS_RUSTFLAGS": rustflags,
        "SDKROOT": str(sdk),
        "IPHONEOS_DEPLOYMENT_TARGET": DEPLOYMENT,
        "CC_aarch64_apple_ios": clang,
        "AR_aarch64_apple_ios": ar,
        "CFLAGS_aarch64_apple_ios": f"-target arm64-apple-ios{DEPLOYMENT} -isysroot {sdk}",
    }
    if jobs is not None:
        env["CARGO_BUILD_JOBS"] = str(jobs)
    key = shlex.join([*command, rustflags, str(sdk), clang, ar])
    inputs = [STORES / "Cargo.toml", STORES / "Cargo.lock", *sorted((STORES / "src").rglob("*.rs"))]
    if not unchanged(output, stamp, key, inputs):
        stamp.unlink(missing_ok=True)
        subprocess.run(command, cwd=STORES, env=env, check=True)
        stamp.write_text(key)
    return output


def compile_swift():
    sdk = pinguin.apple_sdk()
    sources = sorted((REPO / "App").glob("*.swift"))
    header = OBJECTS / "include/MetalDeck-Swift.h"
    header.parent.mkdir(parents=True, exist_ok=True)
    if platform.system() == "Darwin":
        swiftc = ["xcrun", "--sdk", "iphoneos", "swiftc"]
        resources = []
    else:
        swiftc = ["swiftc", "-resource-dir", swift_resources(sdk), "-Xfrontend", "-enable-cross-import-overlays"]
        resources = [swift_resources(sdk)]
    output = OBJECTS / "swift.o"
    command = [str(part) for part in [
        *swiftc, "-target", f"arm64-apple-ios{DEPLOYMENT}", "-sdk", sdk, "-O", "-wmo",
        "-parse-as-library", "-swift-version", "5", "-warnings-as-errors", "-module-name", "MetalDeck",
        "-import-objc-header", REPO / "App/MetalDeck-Bridging.h", "-Xcc", "-I", "-Xcc", ENGINE,
        "-Xcc", "-I", "-Xcc", STORES_INCLUDE,
        "-emit-object", "-o", output, "-emit-objc-header-path", header, *sources]]
    # The bridging header pulls in the app's, stores' and engine's headers.
    inputs = [*sources, *(REPO / "App").glob("*.h"), *STORES_INCLUDE.glob("*.h"), *ENGINE.glob("*.h"),
              *(PINGUIN / "include").rglob("*.h")]
    stamp = OBJECTS / "swift.cmd"
    if not unchanged(output, stamp, shlex.join(command), inputs) or not header.exists():
        stamp.unlink(missing_ok=True)
        subprocess.run(command, cwd=OBJECTS, check=True)
        stamp.write_text(shlex.join(command))
    return output, header.parent, resources


def compile_object(flags, source):
    """Compiles one C or Objective-C file into OBJECTS, unless its object is current. Returns the object and any
    compiler output, which fails the build."""
    output = OBJECTS / (source.relative_to(REPO).as_posix().replace("/", "__") + ".o")
    depfile, stamp = output.with_suffix(".d"), output.with_suffix(".cmd")
    command = [str(part) for part in [*flags, "-c", source, "-o", output, "-MMD", "-MF", depfile]]
    key = shlex.join(command)
    if unchanged(output, stamp, key, dependencies(depfile)):
        return output, ""
    stamp.unlink(missing_ok=True)
    result = subprocess.run(command, stderr=subprocess.PIPE, text=True)
    if result.returncode or result.stderr.strip():
        output.unlink(missing_ok=True)
        return output, result.stderr.strip() or f"{source} failed to compile"
    stamp.write_text(key)
    return output, ""


def compile_app(binary, jobs=None):
    """Compiles what changed since the last build into build/objects and links the app binary."""
    OBJECTS.mkdir(parents=True, exist_ok=True)
    sdk = pinguin.apple_sdk()
    stores_lib = compile_stores(sdk, jobs)
    swift_object, swift_headers, resources = compile_swift()
    engine = [*sorted((PINGUIN / "core").glob("*.c")), *sorted((PINGUIN / "core").glob("*_darwin.S")),
              PINGUIN / "host/host_darwin.c", PINGUIN / "gl/host_gl.c", PINGUIN / "vk/host_vk.c"]
    shell = [*sorted(ENGINE.glob("*.m")), *sorted(ENGINE.glob("*.c")), *sorted((REPO / "App").glob("*.m"))]
    flags = [*(flag for flag in compiler() if not str(flag).endswith(".a")),  # the runtime library is a link input
             "-fobjc-arc", "-Wno-unused-command-line-argument", "-Wno-missing-field-initializers",
             "-I", PINGUIN / "ios/external/libarchive", "-I", ENGINE, "-I", STORES_INCLUDE, "-I", REPO / "App",
             "-I", swift_headers, "-I", PINGUIN / "include", "-I", PINGUIN / "core", "-I", PINGUIN / "host",
             "-I", PINGUIN / "gl", "-I", PINGUIN / "vk"]
    with concurrent.futures.ThreadPoolExecutor(jobs or os.cpu_count()) as pool:
        compiled = list(pool.map(lambda source: compile_object(flags, source), [*shell, *engine]))
    failures = [message for _, message in compiled if message]
    for message in failures:
        print(message, file=sys.stderr)
    if failures:
        raise SystemExit("The app build failed or printed warnings.")
    swift_libraries = [flag for path in resources for flag in ("-L", path / "iphoneos")]
    command = [*compiler(), "-fobjc-arc", "-framework", "Foundation", "-framework", "UIKit",
               "-framework", "SwiftUI", "-framework", "CoreGraphics", "-framework", "CoreImage",
               "-framework", "Metal", "-framework", "QuartzCore", "-framework", "AVFoundation",
               "-framework", "GameController", "-framework", "CoreHaptics",
               "-weak_framework", "MetalFX",
               "-Wl,-rpath,@executable_path/Frameworks", "-Wl,-rpath,/usr/lib/swift",
               *swift_libraries, "-L", sdk / "usr/lib/swift",
               "-larchive", "-lz", "-lresolv", *(output for output, _ in compiled), swift_object, stores_lib,
               "-o", binary]
    result = subprocess.run([str(part) for part in command], stderr=subprocess.PIPE, text=True)
    output = [line for line in result.stderr.splitlines() if line.strip()]
    unexpected = [line for line in output if not KNOWN_LINKER_NOTICE.match(line)]
    for line in unexpected:
        print(line, file=sys.stderr)
    if result.returncode or unexpected:
        raise SystemExit(f"The app link {'failed' if result.returncode else 'printed warnings'}.")
    if output:
        print(f"ld64.lld printed its iOS platform notice {len(output)} times and nothing else.", flush=True)


STEAMCLIENT = REPO / "SteamClient/src"
# The oldest glibc the library may need: games ship for old Steam runtimes.
STEAMCLIENT_GLIBC = (2, 17)


def verify_steamclient(output):
    dynamic = subprocess.run(["readelf", "-dW", str(output)], capture_output=True, text=True, check=True).stdout
    needed = re.findall(r"\(NEEDED\)\s+Shared library: \[(.+?)\]", dynamic)
    has_textrel = "(TEXTREL)" in dynamic or "TEXTREL" in re.findall(r"\(FLAGS\)\s+(.+)", dynamic)
    symbols = subprocess.run(["readelf", "-VW", str(output)], capture_output=True, text=True, check=True).stdout
    versions = {tuple(int(part) for part in found.split(".")) for found in re.findall(r"GLIBC_([0-9.]+)", symbols)}
    too_new = sorted(version for version in versions if version > STEAMCLIENT_GLIBC)
    if set(needed) - {"libc.so.6", "libpthread.so.0"} or too_new or has_textrel:
        output.unlink(missing_ok=True)
        raise SystemExit(f"{output.name} needs {needed}, glibc {too_new}, textrel={has_textrel}; only PIC libc up to "
                         f"{'.'.join(map(str, STEAMCLIENT_GLIBC))} is allowed.")


def compile_steamclient():
    """Builds build/steamclient.so, MetalDeck's x86-64 Linux library that games load as Steam's, unless current.
    Fails on any compiler output, on a library beyond libc, or on a glibc symbol newer than STEAMCLIENT_GLIBC."""
    output, stamp = BUILD / "steamclient.so", BUILD / "steamclient.cmd"
    sources = sorted(STEAMCLIENT.glob("*.c"))
    command = ["gcc", "-std=gnu11", "-O2", "-fPIC", "-shared", "-fvisibility=hidden", "-D_FORTIFY_SOURCE=0",
               "-Wall", "-Wextra", "-Werror", "-Wl,--no-undefined", "-Wl,-z,relro,-z,now", "-Wl,--hash-style=both",
               "-Wl,-soname,steamclient.so", "-o", str(output), *map(str, sources), "-lpthread"]
    key = shlex.join(command)
    if unchanged(output, stamp, key, [*sources, *STEAMCLIENT.glob("*.h")]):
        return output
    BUILD.mkdir(parents=True, exist_ok=True)
    stamp.unlink(missing_ok=True)
    result = subprocess.run(command, stderr=subprocess.PIPE, text=True)
    if result.returncode or result.stderr.strip():
        output.unlink(missing_ok=True)
        print(result.stderr, file=sys.stderr)
        raise SystemExit("steamclient.so failed to build or printed warnings.")
    verify_steamclient(output)
    stamp.write_text(key)
    return output


def compile_steamclient32():
    """Builds build/steamclient32.so, MetalDeck's i386 Linux library for 32-bit games (~/.steam/sdk32/steamclient.so)."""
    output, stamp = BUILD / "steamclient32.so", BUILD / "steamclient32.cmd"
    sources = sorted(STEAMCLIENT.glob("*.c"))
    libc32 = Path("/usr/lib32/libc.so.6")
    if not libc32.exists():
        raise SystemExit(f"Missing {libc32} (install libc6-i386 to build 32-bit steamclient.so).")
    inc32 = BUILD / "inc32"
    (inc32 / "gnu").mkdir(parents=True, exist_ok=True)
    (inc32 / "gnu/stubs-32.h").touch()
    # Ubuntu's x86_64 multiarch headers guard 32/64-bit types by __x86_64__; -nostdlib links directly against
    # /usr/lib32/libc.so.6 without needing gcc-multilib's crti.o/libgcc.a.
    command = ["gcc", "-m32", "-isystem", str(inc32), "-isystem", "/usr/include/x86_64-linux-gnu",
               "-std=gnu11", "-O2", "-fPIC", "-shared", "-nostdlib", "-fvisibility=hidden", "-D_FORTIFY_SOURCE=0",
               "-Wall", "-Wextra", "-Werror", "-Wl,--no-undefined", "-Wl,-z,relro,-z,now", "-Wl,--hash-style=both",
               "-Wl,-soname,steamclient.so", "-o", str(output), *map(str, sources), str(libc32)]
    key = shlex.join(command)
    if unchanged(output, stamp, key, [*sources, *STEAMCLIENT.glob("*.h")]):
        return output
    BUILD.mkdir(parents=True, exist_ok=True)
    stamp.unlink(missing_ok=True)
    result = subprocess.run(command, stderr=subprocess.PIPE, text=True)
    if result.returncode or result.stderr.strip():
        output.unlink(missing_ok=True)
        print(result.stderr, file=sys.stderr)
        raise SystemExit("steamclient32.so failed to build or printed warnings.")
    verify_steamclient(output)
    stamp.write_text(key)
    return output


def pinguin_commit():
    """The engine's commit, which Settings' Diagnostics and its report show."""
    result = subprocess.run(["git", "-C", str(PINGUIN), "rev-parse", "HEAD"], stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


def write_info(app, version, build, digest, trace_launch=False):
    with (REPO / "App/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    info["CFBundleShortVersionString"], info["CFBundleVersion"] = version, build
    if trace_launch:
        info["MDTraceLaunch"] = True
    info["PinguinIncludesMesa"] = bool(digest)
    if digest:
        info["PinguinMesaSHA256"] = digest
    commit = pinguin_commit()
    if commit:
        info["PinguinCommit"] = commit
    (app / "Info.plist").write_bytes(plistlib.dumps(info))


def notices(app):
    shutil.copyfile(REPO / "LICENSE", app / "LICENSE")
    shutil.copyfile(PINGUIN / "LICENSE", app / "Pinguin-LICENSE")
    shutil.copyfile(PINGUIN / "NOTICE", app / "Pinguin-NOTICE")
    shutil.copyfile(PINGUIN / "ios/external/libarchive/COPYING", app / "libarchive-LICENSE")
    for notice in sorted((PINGUIN / "ios/licenses").iterdir()):
        shutil.copyfile(notice, app / notice.name)


def components_command(options, output):
    """Gets the FEX and guest root the Compatibility workflow tested for the pin, from the accepted run with
    --ci-compatibility, and writes their paths to `output`."""
    command = [sys.executable, "-B", REPO / "tests/ci.py", "accept" if options.ci_compatibility else "components",
               "--output", output]
    return command + (["--run", options.ci_run] if options.ci_run else [])


def compatibility_command(options):
    """The checks to run before packaging: CI evidence for the same inputs, or a local pass that can reuse one."""
    if options.ci_compatibility:
        command = [sys.executable, "-B", REPO / "tests/ci.py", "accept"]
        return command + (["--run", options.ci_run] if options.ci_run else [])
    command = [sys.executable, "-B", REPO / "tests/compatibility.py"]
    if options.compatibility:
        command.append("--reuse")
    if options.test_workers:
        command.extend(["--workers", str(options.test_workers)])
    elif options.jobs != 1:
        command.append("--parallel")
    return command


def check(jobs=None):
    compile_steamclient()
    compile_steamclient32()
    compile_app(BUILD / "MetalDeck", jobs)
    print(BUILD / "MetalDeck")


def package(version, build, mesa, jobs=None, trace_launch=False):
    digest = pinguin.mesa_digest(mesa) if mesa else None
    print(f"GLX Mesa: {mesa} (SHA-256 {digest})" if mesa else "GLX Mesa: system driver", flush=True)
    BUILD.mkdir(parents=True, exist_ok=True)
    output = BUILD / f"MetalDeck-{version}.ipa"
    with tempfile.TemporaryDirectory(prefix="metaldeck-ipa-") as tmp:
        work = Path(tmp)
        app = work / "Payload/MetalDeck.app"
        app.mkdir(parents=True)
        compile_app(app / "MetalDeck", jobs)
        # Staged into the guest root by the app before a session starts, so the root archive stays as it is.
        shutil.copyfile(compile_steamclient(), app / "steamclient.so")
        shutil.copyfile(compile_steamclient32(), app / "steamclient32.so")
        pinguin.embed_graphics(app)
        pinguin.BUILD.mkdir(parents=True, exist_ok=True)
        pinguin.guest_root(app, mesa)
        notices(app)
        resources = [*sorted((REPO / "App/Icon").glob("AppIcon*.png")), *sorted((REPO / "App/Sound").glob("*.caf")),
                     REPO / "CHANGELOG.md", REPO / "App/WhatsNew.md"]
        for resource in resources:
            shutil.copyfile(resource, app / resource.name)
        write_info(app, version, build, digest, trace_launch)
        partial = output.with_suffix(".part")
        with zipfile.ZipFile(partial, "w", zipfile.ZIP_DEFLATED, compresslevel=3) as archive:
            for path in sorted(app.rglob("*")):
                if path.is_file():
                    archive.write(path, path.relative_to(work))
        partial.replace(output)
    print(output)
    return output


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    with (REPO / "App/Info.plist").open("rb") as source:
        defaults = plistlib.load(source)
    parser.add_argument("--version", default=defaults["CFBundleShortVersionString"])
    parser.add_argument("--build", default=defaults["CFBundleVersion"], help="CFBundleVersion")
    parser.add_argument("--trace-launch", action="store_true", help="include host IPC and game launch diagnostics")
    parser.add_argument("--check", action="store_true", help="only compile and link the app binary into build/")
    checks = parser.add_mutually_exclusive_group()
    checks.add_argument("--compatibility", action="store_true",
                        help="check the app and reuse verified guest checks when all inputs match")
    checks.add_argument("--fresh-compatibility", action="store_true",
                        help="run all app, runtime and graphical checks from scratch")
    checks.add_argument("--ci-compatibility", action="store_true",
                        help="run no check here: accept the Compatibility workflow's successful run on the same "
                             "engine, test sources, FEX and guest root")
    parser.add_argument("--ci-run", metavar="ID", help="with --ci-compatibility, that run instead of the latest match")
    parser.add_argument("--local-components", action="store_true",
                        help="package PINGUIN_FEX and PINGUIN_ROOT (default ~/.cache/pinguin) instead of the FEX and "
                             "guest root the Compatibility workflow tested for this pin")
    parser.add_argument("--test-workers", type=int, help="override the automatic limit on concurrent guest tests")
    parser.add_argument("-j", "--jobs", type=int, help="compiler job limit. Use 1 for serial tests by default")
    mesa = parser.add_mutually_exclusive_group()
    mesa.add_argument("--mesa", type=Path, default=pinguin.RELEASE_MESA, metavar="ARCHIVE",
                      help=f"use the Mesa overlay in ARCHIVE (default: {pinguin.RELEASE_MESA})")
    mesa.add_argument("--stock-mesa", action="store_true", help="use the guest's system Mesa for GLX programs")
    options = parser.parse_args()
    if options.jobs is not None and options.jobs < 1:
        parser.error("--jobs must be positive")
    if options.test_workers is not None and (options.test_workers < 1 or
                                             not (options.compatibility or options.fresh_compatibility)):
        parser.error("--test-workers needs a positive count and compatibility checks")
    if options.ci_run and not options.ci_compatibility:
        parser.error("--ci-run needs --ci-compatibility")
    checks = options.compatibility or options.fresh_compatibility or options.ci_compatibility
    if checks and options.stock_mesa:
        parser.error("The compatibility suite requires the bundled Mesa overlay.")
    env = dict(os.environ, PINGUIN_NATIVE_CACHE=str(pinguin.NATIVE_CACHE.resolve()))
    if checks:
        print("Checking Mesa SHA-256", pinguin.mesa_digest(options.mesa), flush=True)
        env["PINGUIN_MESA_ARCHIVE"] = str(options.mesa.resolve())
    if (checks or not options.check) and not options.local_components:
        selection = BUILD / "ci-components.json"
        BUILD.mkdir(parents=True, exist_ok=True)
        selection.unlink(missing_ok=True)
        subprocess.run(components_command(options, selection), env=env, cwd=REPO, check=True)
        chosen = json.loads(selection.read_text())
        os.environ.update(PINGUIN_FEX=chosen["fex"], PINGUIN_ROOT=chosen["root"])
        print(f"FEX {chosen['fex']}, guest root {chosen['root']}: tested by the Compatibility workflow", flush=True)
    if checks and not (options.ci_compatibility and not options.local_components):
        root = Path(os.environ.get("PINGUIN_ROOT", pinguin.NATIVE_CACHE / "root"))
        fex = Path(os.environ.get("PINGUIN_FEX", pinguin.NATIVE_CACHE / "fex-pinguin-192"))
        env.update(PINGUIN_ROOT=str(root.resolve()), PINGUIN_FEX=str(fex.resolve()))
        subprocess.run(compatibility_command(options), env=env, cwd=REPO, check=True)
    if options.check:
        check(options.jobs)
    else:
        package(options.version, options.build, None if options.stock_mesa else options.mesa, options.jobs, options.trace_launch)
