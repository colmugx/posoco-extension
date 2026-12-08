#!/usr/bin/env python3
"""Assemble a minimal, isolated MoonBit workspace for HawDB SessionStore CI.

Writing an isolated `moon.work` containing only `posoco-ext-hawdb-session`,
the local HawDB MoonBit binding checkout, and (when present) a local Posoco
checkout prevents unrelated workspace members (such as frontend prebuild
packages or other extensions pinned to older Posoco versions) from breaking
HawDB integration checks.
"""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / "moon.work"


def module_version(path: Path) -> str:
    text = path.read_text(encoding="utf-8")
    match = re.search(r'(?m)^version\s*=\s*"([^"]+)"\s*$', text)
    if not match:
        raise SystemExit(f"Missing module version in {path}")
    return match.group(1)


def set_import_version(path: Path, module: str, version: str) -> None:
    text = path.read_text(encoding="utf-8")
    pattern = re.compile(r'("' + re.escape(module) + r'@)[^"]+(")')
    updated, count = pattern.subn(lambda m: m.group(1) + version + m.group(2), text)
    if count != 1:
        raise SystemExit(f"Expected one {module} import in {path}; found {count}")
    path.write_text(updated, encoding="utf-8")


def main() -> None:
    posoco = ROOT / "_posoco_checkout" / "moon.mod"
    hawdb = ROOT / "_hawdb_checkout" / "bindings" / "moonbit" / "moon.mod"
    integration = ROOT / "posoco-ext-hawdb-session" / "moon.mod"

    members: list[str] = []
    if posoco.is_file():
        set_import_version(integration, "colmugx/posoco", module_version(posoco))
        members.append('  "./_posoco_checkout",')
    set_import_version(integration, "nowledge-co/hawdb", module_version(hawdb))
    members.append('  "./_hawdb_checkout/bindings/moonbit",')
    members.append('  "./posoco-ext-hawdb-session",')

    WORK.write_text("members = [\n" + "\n".join(members) + "\n]\n", encoding="utf-8")


if __name__ == "__main__":
    main()
