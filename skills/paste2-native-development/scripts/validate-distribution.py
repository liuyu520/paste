#!/usr/bin/env python3
"""Validate a project-built DMG using a relocated, isolated --self-test app."""

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dmg", type=Path, help="Explicit DMG from scripts/package-app.sh")
    parser.add_argument("--artifacts", type=Path, help="New, non-existing result directory")
    parser.add_argument("--timeout", type=int, default=180, help="Seconds per command/self-test")
    args = parser.parse_args()
    require(args.timeout > 0, "Timeout must be positive")
    root = Path(__file__).resolve().parents[3]
    dmg = args.dmg.resolve(strict=True)
    if args.artifacts:
        artifacts = args.artifacts.resolve()
        artifacts.mkdir(parents=True, exist_ok=False)
    else:
        (root / "artifacts").mkdir(exist_ok=True)
        stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
        artifacts = Path(tempfile.mkdtemp(prefix=f"package-validation-{stamp}-", dir=root / "artifacts"))
    print(f"Artifacts: {artifacts}", flush=True)
    summary = {"dmg": str(dmg), "result": "failed", "runtime": {}}
    work = Path(tempfile.mkdtemp(prefix="paste2-distribution-check-"))
    mount = work / "mount"
    mount.mkdir()
    detach_needed = False

    def run(command, log_name, **kwargs):
        with (artifacts / log_name).open("w") as log:
            result = subprocess.run([str(value) for value in command], stdout=log,
                                    stderr=subprocess.STDOUT, timeout=args.timeout, **kwargs)
        require(result.returncode == 0, f"Command failed ({result.returncode}); see {artifacts / log_name}")
        return (artifacts / log_name).read_text()

    try:
        checksum = Path(str(dmg) + ".sha256").read_text().strip().split(maxsplit=1)
        require(len(checksum) == 2 and checksum[1] == dmg.name, "Checksum filename mismatch")
        digest = hashlib.sha256()
        with dmg.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        summary["sha256"] = digest.hexdigest()
        require(digest.hexdigest() == checksum[0], "DMG SHA-256 mismatch")
        run(["hdiutil", "verify", dmg], "image-verify.log")
        # If attach fails after mounting, still attempt to detach only our unique mountpoint.
        detach_needed = True
        run(["hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, dmg], "attach.log")
        require(os.readlink(mount / "Applications") == "/Applications", "Invalid Applications link")
        require((mount / "安装说明.txt").read_bytes() == (root / "Resources/INSTALL.txt").read_bytes(),
                "Bundled instructions differ from current source")
        app = work / "Paste2.app"
        run(["ditto", "--norsrc", mount / "Paste2.app", app], "copy.log")
        run(["hdiutil", "detach", mount], "detach.log")
        detach_needed = False
        binary = app / "Contents/MacOS/Paste2"
        resources = app / "Contents/Resources"
        run(["codesign", "--verify", "--deep", "--strict", app], "signature.log")
        architectures = run(["lipo", "-archs", binary], "architectures.log").split()
        require(architectures == ["arm64"], "Expected an arm64-only distribution")
        summary["architectures"] = architectures
        build = run(["xcrun", "vtool", "-show-build", binary], "minimum-os.log")
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        summary["version"] = info["CFBundleShortVersionString"]
        minimum = info["LSMinimumSystemVersion"]
        require(re.findall(r"\bminos\s+(\S+)", build) == [minimum], "Minimum OS mismatch")
        summary["minimumOS"] = minimum
        require(os.access(binary, os.X_OK), "Main executable lacks execute permission")
        require((resources / "THIRD_PARTY_NOTICES.md").is_file(), "Missing third-party notices")
        require((resources / "AppIcon.icns").is_file(), "Missing app icon")
        require((resources / "GRDB_GRDB.bundle").is_dir(), "Missing GRDB resources")
        require((resources / "KeyboardShortcuts_KeyboardShortcuts.bundle").is_dir(), "Missing shortcut resources")
        require(not list(app.rglob("._*")), "Unexpected AppleDouble files")
        require(not any(p.suffix in {".sqlite", ".db"} for p in app.rglob("*")), "Unexpected database files")
        host = run(["sysctl", "-n", "hw.optional.arm64"], "host.log").strip()
        require(host == "1", "arm64 runtime validation requires an Apple Silicon host")
        env = os.environ.copy()
        for key in ["PACKAGE_RESOURCE_BUNDLE_PATH", "PACKAGE_RESOURCE_BUNDLE_URL"]:
            env.pop(key, None)
        for arch in architectures:
            output = artifacts / arch
            output.mkdir()
            env["PASTE2_ARTIFACTS"] = str(output)
            run(["/usr/bin/arch", f"-{arch}", binary, "--self-test"], f"{arch}/run.log", cwd=work, env=env)
            report = json.loads((output / "smoke-test.json").read_text())
            require(report.get("result") == "passed", f"{arch} smoke-test did not pass")
            require(report.get("systemClipboardTouched") is False and report.get("inputEventsSent") is False,
                    f"{arch} report does not confirm test isolation")
            summary["runtime"][arch] = "passed"
            print(f"{arch}: smoke-test passed", flush=True)
        summary["result"] = "passed"
    except Exception as error:
        summary["error"] = str(error)
        raise
    finally:
        try:
            if detach_needed:
                run(["hdiutil", "detach", mount], "cleanup-detach.log")
                detach_needed = False
            shutil.rmtree(work)
        except Exception as error:
            summary["cleanupWarning"] = f"{error}; preserved {work}"
            print(summary["cleanupWarning"], flush=True)
        (artifacts / "validation.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n")
    print("Package checks passed. Inspect generated screenshots separately; target Mac and notarization are not verified.")


if __name__ == "__main__":
    main()
