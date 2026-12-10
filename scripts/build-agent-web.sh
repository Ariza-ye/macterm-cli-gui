#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python3 - "$PROJECT_ROOT" "$@" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

root = Path(sys.argv[1])
args = sys.argv[2:]
if args not in ([], ["--check"]):
    sys.exit("Usage: scripts/build-agent-web.sh [--check]")

source = root / "agent-web"
output = root / "Macterm/Resources/agent-web"
stamp = root / "build/agent-web-state.json"


def node_version_spec(mise_path):
    try:
        for line in mise_path.read_text().splitlines():
            stripped = line.strip()
            if stripped.startswith("node") and "=" in stripped:
                return stripped
    except OSError:
        pass
    return ""


def fingerprint(paths, base, extra=""):
    digest = hashlib.sha256()
    for path in sorted(paths):
        digest.update(str(path.relative_to(base)).encode())
        digest.update(b"\0")
        digest.update(path.read_bytes())
        digest.update(b"\0")
    if extra:
        digest.update(extra.encode())
        digest.update(b"\0")
    return digest.hexdigest()


inputs = []
for directory, folders, names in os.walk(source):
    folders[:] = [name for name in folders if name != "node_modules"]
    inputs.extend(Path(directory) / name for name in names)
inputs.append(root / "scripts/build-agent-web.sh")
source_hash = fingerprint(inputs, root, extra=node_version_spec(root / "mise.toml"))


def output_hash():
    files = [path for path in output.rglob("*") if path.is_file()]
    if not (output / "index.html").is_file() or not files:
        return None
    return fingerprint(files, output)


try:
    state = json.loads(stamp.read_text())
except (OSError, ValueError):
    state = {}

if state.get("source") == source_hash and state.get("output") == output_hash():
    sys.exit(0)
if args == ["--check"]:
    sys.exit("error: Agent web resources are missing or stale. Run mise run web-build.")

if not shutil.which("node") or not shutil.which("npm"):
    sys.exit("error: Node.js or npm is missing. Run mise install, then mise run web-build.")

dependency_hash = fingerprint([source / "package.json", source / "package-lock.json"], source)
dependency_stamp = source / "node_modules/.macterm-dependencies"
if not dependency_stamp.is_file() or dependency_stamp.read_text() != dependency_hash:
    subprocess.run(["npm", "ci", "--no-audit", "--no-fund"], cwd=source, check=True)
    dependency_stamp.write_text(dependency_hash)
subprocess.run(["npm", "run", "build"], cwd=source, check=True)

built_hash = output_hash()
if built_hash is None:
    sys.exit("error: Agent web build has no index.html.")
stamp.parent.mkdir(parents=True, exist_ok=True)
temporary_stamp = stamp.with_suffix(f".{os.getpid()}.tmp")
temporary_stamp.write_text(json.dumps({"source": source_hash, "output": built_hash}) + "\n")
temporary_stamp.replace(stamp)
PY
