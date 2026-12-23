#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
export REPO_DIR

exec python3 - <<'PY'
import bz2
import gzip
import hashlib
import os
import subprocess
import sys
import time
from pathlib import Path

repo = Path(os.environ["REPO_DIR"])
debs_dir = repo / "debs"
packages_file = repo / "Packages"
release_file = repo / "Release"

debs_dir.mkdir(parents=True, exist_ok=True)
debs = sorted(debs_dir.glob("*.deb"), key=lambda p: p.name)
if not debs:
    print("Warning: no .deb files found in debs/", file=sys.stderr)


def parse_control(text: str) -> dict:
    """Parse one deb control stanza, preserving continuation lines."""
    fields: dict = {}
    current = None
    for raw in text.splitlines():
        if not raw.strip():
            continue
        if raw[0] in " \t" and current is not None:
            fields[current] += "\n" + raw
        elif ":" in raw:
            key, value = raw.split(":", 1)
            current = key.strip().lower()
            fields[current] = value.strip()
        else:
            current = None
    return fields


def field_values(path: Path) -> dict:
    out = subprocess.run(
        ["dpkg-deb", "-f", str(path)],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    ).stdout
    return parse_control(out)


def add_multiline_fields(lines: list, name: str, value: str, default: str = "") -> None:
    value = (value or default).strip()
    if not value:
        return
    parts = value.splitlines()
    lines.append(f"{name}: {parts[0]}")
    for extra in parts[1:]:
        lines.append(extra if extra.startswith((" ", "\t")) else " " + extra)


stanzas = []
for deb in debs:
    fields = field_values(deb)
    package = fields.get("package", "")
    version = fields.get("version", "")
    arch = fields.get("architecture", "")
    if not package or not version or not arch:
        raise SystemExit(f"ERROR: {deb.name} is missing Package/Version/Architecture in control")

    data = deb.read_bytes()
    lines = [f"Package: {package}"]
    if fields.get("name"):
        lines.append(f"Name: {fields['name']}")
    lines.append(f"Version: {version}")
    lines.append(f"Architecture: {arch}")
    for key, label in (("maintainer", "Maintainer"), ("author", "Author")):
        if fields.get(key):
            add_multiline_fields(lines, label, fields[key])
    for key, label in (("depends", "Depends"), ("pre-depends", "Pre-Depends"), ("section", "Section")):
        if fields.get(key):
            lines.append(f"{label}: {fields[key]}")
    if fields.get("description"):
        add_multiline_fields(lines, "Description", fields["description"])
    else:
        lines.append(f"Description: {package}")
    lines.append(f"Filename: debs/{deb.name}")
    lines.append(f"Size: {len(data)}")
    lines.append(f"MD5sum: {hashlib.md5(data).hexdigest()}")
    lines.append(f"SHA1: {hashlib.sha1(data).hexdigest()}")
    lines.append(f"SHA256: {hashlib.sha256(data).hexdigest()}")
    stanzas.append("\n".join(lines))

packages_text = "\n\n".join(stanzas) + ("\n" if stanzas else "")
packages_bytes = packages_text.encode("utf-8")
packages_file.write_bytes(packages_bytes)

gz_name = "Packages.gz"
bz2_name = "Packages.bz2"
gz_bytes = gzip.compress(packages_bytes, compresslevel=9, mtime=0)
bz2_bytes = bz2.compress(packages_bytes, compresslevel=9)
(repo / gz_name).write_bytes(gz_bytes)
(repo / bz2_name).write_bytes(bz2_bytes)

artifacts = [
    ("Packages", packages_bytes),
    (gz_name, gz_bytes),
    (bz2_name, bz2_bytes),
]

date = time.strftime("%a, %d %b %Y %H:%M:%S UTC", time.gmtime())
release_lines = [
    "Origin: dungxrepo",
    "Label: dungxrepo",
    "Suite: stable",
    "Version: 1.0",
    "Codename: ios",
    "Architectures: iphoneos-arm iphoneos-arm64 iphoneos-arm64e",
    "Components: main",
    "Description: Sileo/Cydia package repository for dungxrepo",
    f"Date: {date}",
]
for title, algorithm in (("MD5Sum", "md5"), ("SHA1", "sha1"), ("SHA256", "sha256")):
    release_lines.append(f"{title}:")
    for name, data in artifacts:
        digest = hashlib.new(algorithm, data).hexdigest()
        release_lines.append(f" {digest} {len(data)} {name}")

release_file.write_text("\n".join(release_lines) + "\n", encoding="utf-8")
print(f"Indexed {len(stanzas)} package(s) into {packages_file} and {release_file}")
PY
