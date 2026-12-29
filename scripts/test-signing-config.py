#!/usr/bin/env python3
"""Exercise signing selection without accessing a Keychain or compiling an app."""
import os
from pathlib import Path
import subprocess
import tempfile

project = Path(__file__).resolve().parents[1]
certificate = "A" * 40
other_certificate = "B" * 40
identities = f'  1) {certificate} "Fixture Signing"\n  2) {other_certificate} "Fixture Signing Extra"\n'
cases = [
    ("default ad-hoc", None, identities, True),
    ("explicit ad-hoc", "-", identities, True),
    ("exact name", "Fixture Signing", identities, True),
    ("SHA-1", certificate.lower(), identities, True),
    ("missing", "Missing Identity", identities, False),
    ("partial name", "Fixture", identities, False),
    ("empty", "", identities, False),
    ("ambiguous", "Fixture Signing", identities + f'  3) {other_certificate} "Fixture Signing"\n', False),
]
with tempfile.TemporaryDirectory(prefix="paste2-signing-test-") as temporary:
    root = Path(temporary)
    commands = root / "bin"
    commands.mkdir()
    scripts = {
        "security": '#!/bin/bash\nprintf "%s" "$PASTE2_SIGNING_FIXTURE"\n',
        "swift": '#!/bin/bash\ntouch "$PASTE2_SWIFT_REACHED"\nexit 86\n',
    }
    for name, source in scripts.items():
        command = commands / name
        command.write_text(source)
        command.chmod(0o755)
    for index, (name, identity, fixture, allowed) in enumerate(cases):
        reached = root / f"compiled-{index}"
        environment = dict(os.environ, PATH=f"{commands}:{os.environ['PATH']}",
                           PASTE2_SIGNING_FIXTURE=fixture, PASTE2_SWIFT_REACHED=str(reached))
        environment.pop("CODESIGN_IDENTITY", None)
        if identity is not None:
            environment["CODESIGN_IDENTITY"] = identity
        result = subprocess.run(["/bin/bash", str(project / "scripts/build-app.sh"), "debug", str(root / f"output-{index}")],
                                env=environment, text=True, capture_output=True)
        assert reached.exists() == allowed, (name, result.stderr)
        assert result.returncode == (86 if allowed else 2 if identity == "" else 1), (name, result.stderr)
        print(f"PASS {name}")
print("8 signing configuration checks passed; no real signing or compilation was performed.")
