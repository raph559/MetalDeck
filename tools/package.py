"""Build build/MetalDeck-<version>.ipa: the MetalDeck app, the Pinguin engine, its Linux root and graphics frameworks.

Runs on Linux (or WSL) with an iOS SDK installed as a Swift SDK and swiftly's toolchain first on PATH, after
external/pinguin/tools/host-toolchain.sh has prepared the guest root. The guest root, ANGLE and KosmicKrisp come from
Pinguin's own packager (external/pinguin/ios/tools/package.py), so they always match the pinned engine. The IPA is
unsigned: LiveContainer signs it on install.

    python3 tools/package.py             # the IPA
    python3 tools/package.py --check     # only compile and link the app binary
"""

from pathlib import Path
import argparse
import importlib.util
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

REPO = Path(__file__).resolve().parents[1]
PINGUIN = REPO / "external/pinguin"
# Pinguin's iOS runtime that any embedding app needs: the screen, sound, controller, HUD, Steam installer.
ENGINE = PINGUIN / "ios/Engine"
BUILD = REPO / "build"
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


def compile_swift(objects):
    sdk = pinguin.apple_sdk()
    sources = sorted((REPO / "App").glob("*.swift"))
    header = objects / "include/MetalDeck-Swift.h"
    header.parent.mkdir(parents=True, exist_ok=True)
    if platform.system() == "Darwin":
        swiftc = ["xcrun", "--sdk", "iphoneos", "swiftc"]
        resources = []
    else:
        swiftc = ["swiftc", "-resource-dir", swift_resources(sdk), "-Xfrontend", "-enable-cross-import-overlays"]
        resources = [swift_resources(sdk)]
    subprocess.run([*swiftc, "-target", f"arm64-apple-ios{DEPLOYMENT}", "-sdk", sdk, "-O", "-wmo",
                    "-parse-as-library", "-swift-version", "5", "-warnings-as-errors", "-module-name", "MetalDeck",
                    "-import-objc-header", REPO / "App/MetalDeck-Bridging.h",
                    "-Xcc", "-I", "-Xcc", ENGINE,
                    "-emit-object", "-o", objects / "swift.o", "-emit-objc-header-path", header, *sources], check=True)
    return objects / "swift.o", header.parent, resources


def compile_app(app, objects):
    swift_object, swift_headers, resources = compile_swift(objects)
    sdk = pinguin.apple_sdk()
    engine = [*sorted((PINGUIN / "core").glob("*.c")), *sorted((PINGUIN / "core").glob("*_darwin.S")),
              PINGUIN / "host/host_darwin.c", PINGUIN / "gl/host_gl.c", PINGUIN / "vk/host_vk.c"]
    shell = [*sorted(ENGINE.glob("*.m")), *sorted(ENGINE.glob("*.c")), *sorted((REPO / "App").glob("*.m"))]
    swift_libraries = [flag for path in resources for flag in ("-L", path / "iphoneos")]
    command = [*compiler(), "-fobjc-arc", "-framework", "Foundation", "-framework", "UIKit",
               "-framework", "SwiftUI", "-framework", "CoreGraphics", "-framework", "Metal",
               "-framework", "QuartzCore", "-framework", "AVFoundation", "-framework", "GameController",
               "-weak_framework", "MetalFX", "-Wl,-rpath,@executable_path/Frameworks", "-Wl,-rpath,/usr/lib/swift",
               *swift_libraries, "-L", sdk / "usr/lib/swift",
               "-I", PINGUIN / "ios/external/libarchive", "-larchive", "-lz", "-lresolv",
               "-I", ENGINE, "-I", REPO / "App", "-I", swift_headers,
               "-I", PINGUIN / "include", "-I", PINGUIN / "core", "-I", PINGUIN / "host", "-I", PINGUIN / "gl",
               "-I", PINGUIN / "vk", "-Wno-missing-field-initializers",
               *shell, *engine, swift_object, "-o", app / "MetalDeck"]
    result = subprocess.run([str(part) for part in command], stderr=subprocess.PIPE, text=True)
    output = [line for line in result.stderr.splitlines() if line.strip()]
    unexpected = [line for line in output if not KNOWN_LINKER_NOTICE.match(line)]
    for line in unexpected:
        print(line, file=sys.stderr)
    if result.returncode or unexpected:
        raise SystemExit(f"The app build {'failed' if result.returncode else 'printed warnings'}.")
    if output:
        print(f"ld64.lld printed its iOS platform notice {len(output)} times and nothing else.", flush=True)


def write_info(app, version, build, digest):
    with (REPO / "App/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    info["CFBundleShortVersionString"], info["CFBundleVersion"] = version, build
    info["PinguinIncludesMesa"] = bool(digest)
    if digest:
        info["PinguinMesaSHA256"] = digest
    (app / "Info.plist").write_bytes(plistlib.dumps(info))


def notices(app):
    shutil.copyfile(REPO / "LICENSE", app / "LICENSE")
    shutil.copyfile(PINGUIN / "LICENSE", app / "Pinguin-LICENSE")
    shutil.copyfile(PINGUIN / "NOTICE", app / "Pinguin-NOTICE")
    shutil.copyfile(PINGUIN / "ios/external/libarchive/COPYING", app / "libarchive-LICENSE")
    for notice in sorted((PINGUIN / "ios/licenses").iterdir()):
        shutil.copyfile(notice, app / notice.name)


def check():
    BUILD.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="metaldeck-check-") as tmp:
        compile_app(BUILD, Path(tmp))
    print(BUILD / "MetalDeck")


def package(version, build, mesa):
    digest = pinguin.mesa_digest(mesa) if mesa else None
    print(f"GLX Mesa: {mesa} (SHA-256 {digest})" if mesa else "GLX Mesa: system driver", flush=True)
    BUILD.mkdir(parents=True, exist_ok=True)
    output = BUILD / f"MetalDeck-{version}.ipa"
    with tempfile.TemporaryDirectory(prefix="metaldeck-ipa-") as tmp:
        work = Path(tmp)
        app = work / "Payload/MetalDeck.app"
        app.mkdir(parents=True)
        compile_app(app, work / "objects")
        pinguin.embed_graphics(app)
        pinguin.BUILD.mkdir(parents=True, exist_ok=True)
        pinguin.guest_root(app, mesa)
        notices(app)
        for png in sorted((REPO / "App/Icon").glob("AppIcon*.png")):
            shutil.copyfile(png, app / png.name)
        write_info(app, version, build, digest)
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
    parser.add_argument("--build", default=defaults["CFBundleVersion"],
                        help="CFBundleVersion; raise it with every install, the app unpacks its root once per build")
    parser.add_argument("--check", action="store_true", help="only compile and link the app binary into build/")
    mesa = parser.add_mutually_exclusive_group()
    mesa.add_argument("--mesa", type=Path, default=pinguin.RELEASE_MESA, metavar="ARCHIVE",
                      help=f"use the Mesa overlay in ARCHIVE (default: {pinguin.RELEASE_MESA})")
    mesa.add_argument("--stock-mesa", action="store_true", help="use the guest's system Mesa for GLX programs")
    options = parser.parse_args()
    if options.check:
        check()
    else:
        package(options.version, options.build, None if options.stock_mesa else options.mesa)
