#!/usr/bin/env python3
"""Check DSH Lite invariants against tooling/lite_sync/manifest.json.

Covers pruned-file resurrections, unknown upstream modules at the 7 structural
checkpoints, identity literals (package ID / deep-link scheme / forbidden deps),
and forbidden imports across Dart and Kotlin sources.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

MANIFEST_REL = Path("tooling/lite_sync/manifest.json")

# Non-git fallback skips build/cache dirs; git repos already exclude .gitignore entries.
SKIP_DIRS = {
    ".git",
    ".dart_tool",
    ".gradle",
    ".harness-tmp",
    ".work",
    "__pycache__",
    "build",
    "node_modules",
}
SKIP_PREFIXES = (
    "runtime/out/",
    "runtime/out-tawcroot/",
    "runtime/.cache/",
    "runtime/.work/",
    "app/build/",
    "app/android/build/",
    "app/android/.gradle/",
)

IMPORT_LINE_RE = re.compile(r"^\s*import\s+")
IMPORT_SCAN_PREFIXES = ("app/lib/", "app/android/app/src/main/", "packages/")
IMPORT_SCAN_EXTS = (".dart", ".kt")

CHECKPOINT_SPECS: tuple[tuple[str, str, str], ...] = (
    # (checkpoint_key, prefix, kind: "dir" | "file")
    ("root_dirs", "", "dir"),
    ("packages", "packages/", "dir"),
    ("app_lib_dirs", "app/lib/", "dir"),
    ("app_lib_ui_dirs", "app/lib/ui/", "dir"),
    (
        "android_dsh_app_dirs",
        "app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/",
        "dir",
    ),
    ("runtime_dirs", "runtime/", "dir"),
    ("workflows", ".github/workflows/", "file"),
)


def normalize_rel(path: str) -> str:
    p = path.replace("\\", "/").strip()
    while p.startswith("./"):
        p = p[2:]
    return p.strip("/")


def glob_to_regex(pattern: str) -> re.Pattern[str]:
    out = ["^"]
    i = 0
    n = len(pattern)
    while i < n:
        c = pattern[i]
        if c == "*":
            if i + 1 < n and pattern[i + 1] == "*":
                if i + 2 < n and pattern[i + 2] == "/":
                    out.append("(?:.*/)?")
                    i += 3
                    continue
                out.append(".*")
                i += 2
                continue
            out.append("[^/]*")
        elif c == "?":
            out.append("[^/]")
        else:
            out.append(re.escape(c))
        i += 1
    out.append("$")
    return re.compile("".join(out))


def load_manifest(repo_root: Path) -> dict[str, Any]:
    path = repo_root / MANIFEST_REL
    return json.loads(path.read_text(encoding="utf-8"))


def _compile_prune_rules(manifest: dict[str, Any]) -> tuple[list[str], set[str], list[tuple[str, re.Pattern[str]]]]:
    dirs = [normalize_rel(d) for d in manifest.get("prune_dirs", [])]
    files = {normalize_rel(f) for f in manifest.get("prune_files", [])}
    globs = [(g, glob_to_regex(normalize_rel(g))) for g in manifest.get("prune_globs", [])]
    return dirs, files, globs


def matches_prune_rule(rel_path: str, manifest: dict[str, Any]) -> str | None:
    norm = normalize_rel(rel_path)
    dirs, files, globs = _compile_prune_rules(manifest)
    for d in dirs:
        if norm == d or norm.startswith(d + "/"):
            return f"dir:{d}"
    if norm in files:
        return f"file:{norm}"
    for pattern, regex in globs:
        if regex.match(norm):
            return f"glob:{pattern}"
    return None


def _is_git_repo(repo_root: Path) -> bool:
    return (repo_root / ".git").exists()


def list_repo_files(repo_root: Path) -> list[str]:
    """List existing tracked and untracked non-ignored files as sorted POSIX rel paths."""
    if _is_git_repo(repo_root):
        proc = subprocess.run(
            ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
            cwd=repo_root,
            capture_output=True,
            check=True,
        )
        raw = proc.stdout.decode("utf-8", errors="surrogateescape")
        seen: set[str] = set()
        out: list[str] = []
        for entry in raw.split("\0"):
            if not entry or entry in seen:
                continue
            seen.add(entry)
            if entry.startswith(SKIP_PREFIXES):
                continue
            if (repo_root / entry).is_file():
                out.append(entry)
        return sorted(out)

    out = []
    for root, dirnames, filenames in os.walk(repo_root):
        rel_root = Path(root).relative_to(repo_root).as_posix()
        prefix = "" if rel_root == "." else rel_root + "/"
        dirnames[:] = [
            d
            for d in sorted(dirnames)
            if d not in SKIP_DIRS and not (prefix + d + "/").startswith(SKIP_PREFIXES)
        ]
        for fname in sorted(filenames):
            rel = prefix + fname
            if not rel.startswith(SKIP_PREFIXES):
                out.append(rel)
    return out


def find_pruned_resurrections(
    repo_root: Path,
    manifest: dict[str, Any],
    files: list[str] | None = None,
) -> list[dict[str, str]]:
    dirs, exact_files, globs = _compile_prune_rules(manifest)
    hits: list[dict[str, str]] = []
    for rel in files if files is not None else list_repo_files(repo_root):
        norm = normalize_rel(rel)
        matched: str | None = None
        for d in dirs:
            if norm == d or norm.startswith(d + "/"):
                matched = f"dir:{d}"
                break
        if matched is None and norm in exact_files:
            matched = f"file:{norm}"
        if matched is None:
            for pattern, regex in globs:
                if regex.match(norm):
                    matched = f"glob:{pattern}"
                    break
        if matched is not None:
            hits.append({"path": norm, "rule": matched})
    return hits


def find_unknown_modules(
    repo_root: Path,
    manifest: dict[str, Any],
    files: list[str] | None = None,
) -> list[dict[str, str]]:
    known = manifest.get("known_modules", {})
    allowed_map = {key: set(known.get(key, [])) for key, _, _ in CHECKPOINT_SPECS}
    dirs, exact_files, globs = _compile_prune_rules(manifest)

    def _is_pruned(norm: str) -> bool:
        if any(norm == d or norm.startswith(d + "/") for d in dirs):
            return True
        if norm in exact_files:
            return True
        return any(regex.match(norm) for _, regex in globs)

    found: dict[tuple[str, str], dict[str, str]] = {}
    for rel in files if files is not None else list_repo_files(repo_root):
        norm = normalize_rel(rel)
        if _is_pruned(norm):
            continue
        for checkpoint, prefix, kind in CHECKPOINT_SPECS:
            if prefix and not norm.startswith(prefix):
                continue
            rest = norm[len(prefix):] if prefix else norm
            if "/" in rest:
                if kind != "dir":
                    continue
                name = rest.split("/", 1)[0]
                if name in SKIP_DIRS or name in allowed_map[checkpoint]:
                    continue
                key = (checkpoint, name)
                if key not in found:
                    found[key] = {
                        "checkpoint": checkpoint,
                        "path": f"{prefix}{name}",
                        "name": name,
                    }
            elif kind == "file":
                name = rest
                if name in allowed_map[checkpoint]:
                    continue
                key = (checkpoint, name)
                if key not in found:
                    found[key] = {
                        "checkpoint": checkpoint,
                        "path": f"{prefix}{name}",
                        "name": name,
                    }
    return [found[k] for k in sorted(found)]


def check_identity_invariants(repo_root: Path, manifest: dict[str, Any]) -> list[dict[str, str]]:
    inv = manifest.get("identity_invariants", {})
    violations: list[dict[str, str]] = []
    cache: dict[str, str | None] = {}

    def _read(rel: str) -> str | None:
        if rel not in cache:
            p = repo_root / rel
            cache[rel] = p.read_text(encoding="utf-8") if p.is_file() else None
        return cache[rel]

    for rule in inv.get("required_literals", []):
        rel = normalize_rel(rule["path"])
        needle = rule["contains"]
        text = _read(rel)
        if text is None:
            violations.append(
                {
                    "kind": "missing_file",
                    "path": rel,
                    "value": needle,
                    "description": rule.get("description", ""),
                }
            )
        elif needle not in text:
            violations.append(
                {
                    "kind": "missing_literal",
                    "path": rel,
                    "value": needle,
                    "description": rule.get("description", ""),
                }
            )

    for rule in inv.get("forbidden_literals", []):
        rel = normalize_rel(rule["path"])
        needle = rule["forbids"]
        text = _read(rel)
        if text is not None and needle in text:
            violations.append(
                {
                    "kind": "forbidden_literal",
                    "path": rel,
                    "value": needle,
                    "description": rule.get("description", ""),
                }
            )

    return violations


def check_forbidden_imports(
    repo_root: Path,
    manifest: dict[str, Any],
    files: list[str] | None = None,
) -> list[dict[str, Any]]:
    patterns = [
        (pat, re.compile(pat))
        for pat in manifest.get("identity_invariants", {}).get("forbidden_import_patterns", [])
    ]
    if not patterns:
        return []

    hits: list[dict[str, Any]] = []
    for rel in files if files is not None else list_repo_files(repo_root):
        if not rel.startswith(IMPORT_SCAN_PREFIXES) or not rel.endswith(IMPORT_SCAN_EXTS):
            continue
        p = repo_root / rel
        if not p.is_file():
            continue
        text = p.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), 1):
            if not IMPORT_LINE_RE.match(line):
                continue
            for pat_str, pat_re in patterns:
                if pat_re.search(line):
                    hits.append(
                        {
                            "path": rel,
                            "line": lineno,
                            "text": line.strip(),
                            "pattern": pat_str,
                        }
                    )
                    break
    return hits


def run_all_checks(repo_root: Path) -> dict[str, Any]:
    manifest = load_manifest(repo_root)
    files = list_repo_files(repo_root)
    resurrections = find_pruned_resurrections(repo_root, manifest, files=files)
    unknown = find_unknown_modules(repo_root, manifest, files=files)
    identity = check_identity_invariants(repo_root, manifest)
    imports = check_forbidden_imports(repo_root, manifest, files=files)
    ok = not (resurrections or unknown or identity or imports)
    return {
        "ok": ok,
        "pruned_resurrections": resurrections,
        "unknown_modules": unknown,
        "identity_violations": identity,
        "forbidden_imports": imports,
    }


def _print_summary(result: dict[str, Any]) -> None:
    if result["ok"]:
        print("DSH Lite invariants OK (0 violations).")
        return
    if result["pruned_resurrections"]:
        print(f"Pruned resurrections ({len(result['pruned_resurrections'])}):")
        for item in result["pruned_resurrections"]:
            print(f"  - {item['path']} ({item['rule']})")
    if result["unknown_modules"]:
        print(f"Unknown upstream modules ({len(result['unknown_modules'])}):")
        for item in result["unknown_modules"]:
            print(f"  - [{item['checkpoint']}] {item['path']}")
    if result["identity_violations"]:
        print(f"Identity violations ({len(result['identity_violations'])}):")
        for item in result["identity_violations"]:
            print(f"  - [{item['kind']}] {item['path']}: {item['value']!r} ({item['description']})")
    if result["forbidden_imports"]:
        print(f"Forbidden imports ({len(result['forbidden_imports'])}):")
        for item in result["forbidden_imports"]:
            print(f"  - {item['path']}:{item['line']}: {item['text']}")


def main(argv: list[str] | None = None) -> int:
    default_root = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description="Check DSH Lite invariants.")
    parser.add_argument("--repo-root", type=Path, default=default_root)
    parser.add_argument("--json", action="store_true", help="Emit JSON result.")
    args = parser.parse_args(argv)

    result = run_all_checks(args.repo_root.resolve())
    if args.json:
        print(json.dumps(result, indent=2, ensure_ascii=False))
    else:
        _print_summary(result)
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
