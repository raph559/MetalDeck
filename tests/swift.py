"""Build a Foundation-only test program from MetalDeck's production sources."""
import argparse
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
COMMON = ["VDF", "SteamLibrary", "Updates", "HomeLogic"]
SUITES = {"lifecycle": ["PlayHistory"], "controls": ["TouchLayout", "TouchInput", "TouchEditing", "ScreenFit",
                                                 "RenderScales", "ScreenFollow"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", choices=SUITES)
    suite = parser.parse_args().suite
    sources = [HERE.parent / "App" / f"{name}.swift" for name in COMMON + SUITES[suite]]
    with tempfile.TemporaryDirectory() as work:
        executable = Path(work) / suite
        subprocess.run(["swiftc", "-warnings-as-errors", "-swift-version", "5", "-j", "2",
                        *sources, HERE / suite / "main.swift", "-o", executable], check=True)
        return subprocess.run([executable]).returncode


if __name__ == "__main__":
    raise SystemExit(main())
