#!/usr/bin/env python3
"""Upstream sync tool for DSH Lite (check / run / register)."""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

# Support running both as `python3 tooling/lite_sync/sync.py` and imported in tests.
if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import check_invariants as ci  # type: ignore[import-not-found]
else:
    from . import check_invariants as ci

MANIFEST_REL = Path("tooling/lite_sync/manifest.json")
STATE_REL = Path("tooling/lite_sync/state.json")

FILE_SUFFIXES = {
    ".arb", ".cjs", ".dart", ".gradle", ".js", ".json", ".kt", ".kts",
    ".md", ".mjs", ".py", ".sh", ".toml", ".ts", ".txt", ".xml", ".yaml", ".yml",
}

GENERATORS: tuple[tuple[str, str, list[str], str], ...] = (
    # (input_prefix, script_rel, command, required_tool)
    ("app/lib/l10n/parts/", "app/tool/l10n_merge.py", ["python3", "app/tool/l10n_merge.py"], "flutter"),
    ("docs/guide/", "app/tool/guide_sync.py", ["python3", "app/tool/guide_sync.py"], "python3"),
    ("sdk/plugin-kit/", "sdk/plugin-kit/scripts/sync-skill.mjs", ["node", "sdk/plugin-kit/scripts/sync-skill.mjs"], "node"),
)


def _git(repo_root: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", *args],
        cwd=repo_root,
        text=True,
        capture_output=True,
        check=check,
    )


def _git_list_z(repo_root: Path, *args: str) -> list[str]:
    proc = subprocess.run(
        ["git", *args],
        cwd=repo_root,
        capture_output=True,
        check=True,
    )
    raw = proc.stdout.decode("utf-8", errors="surrogateescape")
    return [entry for entry in raw.split("\0") if entry]


def _batched_git_rm(repo_root: Path, paths: list[str], chunk_size: int = 200) -> None:
    for i in range(0, len(paths), chunk_size):
        chunk = paths[i : i + chunk_size]
        _git(repo_root, "rm", "-rf", "--ignore-unmatch", "--", *chunk)


def parse_semver(tag: str) -> tuple[int, int, int]:
    m = re.match(r"^v?(\d+)\.(\d+)\.(\d+)$", tag.strip())
    if not m:
        raise ValueError(f"Invalid semver tag: {tag!r}")
    return int(m.group(1)), int(m.group(2)), int(m.group(3))


def load_state(repo_root: Path) -> dict[str, Any]:
    return json.loads((repo_root / STATE_REL).read_text(encoding="utf-8"))


def save_json(path: Path, data: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def append_github_output(path: Path | None, values: dict[str, Any]) -> None:
    if path is None:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8") as fh:
        for k, v in values.items():
            if isinstance(v, bool):
                s = "true" if v else "false"
            else:
                s = str(v).replace("\r", " ").replace("\n", " ")
            fh.write(f"{k}={s}\n")


def select_latest_release(
    releases: list[dict[str, Any]],
    tag_regex: str,
) -> tuple[str, str] | None:
    """Return (tag_name, html_url) for the highest non-draft, non-prerelease tag."""
    pat = re.compile(tag_regex)
    best: tuple[tuple[int, int, int], str, str] | None = None
    for rel in releases:
        if rel.get("draft") or rel.get("prerelease"):
            continue
        tag = str(rel.get("tag_name") or "").strip()
        if not pat.match(tag):
            continue
        ver = parse_semver(tag)
        url = str(rel.get("html_url") or "")
        if best is None or ver > best[0]:
            best = (ver, tag, url)
    if best is None:
        return None
    return best[1], best[2]


def _fetch_releases_api(repo: str) -> list[dict[str, Any]]:
    url = f"https://api.github.com/repos/{repo}/releases?per_page=30"
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "dsh-lite-sync",
    }
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    if not isinstance(data, list):
        raise ValueError("Unexpected GitHub releases payload")
    return data


def _fetch_latest_tag_git(repo_url: str, repo: str, tag_regex: str) -> tuple[str, str] | None:
    proc = subprocess.run(
        ["git", "ls-remote", "--tags", "--refs", repo_url],
        text=True,
        capture_output=True,
        check=True,
        timeout=30,
    )
    pat = re.compile(tag_regex)
    best: tuple[tuple[int, int, int], str] | None = None
    for line in proc.stdout.splitlines():
        parts = line.strip().split("\t", 1)
        if len(parts) != 2 or not parts[1].startswith("refs/tags/"):
            continue
        tag = parts[1][len("refs/tags/"):]
        if not pat.match(tag):
            continue
        ver = parse_semver(tag)
        if best is None or ver > best[0]:
            best = (ver, tag)
    if best is None:
        return None
    return best[1], f"https://github.com/{repo}/releases/tag/{best[1]}"


def cmd_check(args: argparse.Namespace) -> int:
    repo_root = args.repo_root.resolve()
    manifest = ci.load_manifest(repo_root)
    state = load_state(repo_root)
    upstream = manifest["upstream"]
    repo = upstream["repo"]
    repo_url = upstream["url"]
    tag_regex = upstream["release_tag_regex"]
    current_tag = state["last_synced_tag"]

    if args.tag:
        if not re.match(tag_regex, args.tag):
            raise SystemExit(f"Tag {args.tag!r} does not match {tag_regex}")
        target_tag = args.tag
        release_url = f"https://github.com/{repo}/releases/tag/{target_tag}"
        has_update = (
            parse_semver(target_tag) > parse_semver(current_tag)
            or target_tag != current_tag
        )
    else:
        found: tuple[str, str] | None
        try:
            releases = _fetch_releases_api(repo)
            found = select_latest_release(releases, tag_regex)
        except (urllib.error.URLError, TimeoutError, ValueError, OSError):
            found = _fetch_latest_tag_git(repo_url, repo, tag_regex)
        if found is None:
            raise SystemExit(f"No formal release tag matching {tag_regex} found in {repo}")
        target_tag, release_url = found
        if not release_url:
            release_url = f"https://github.com/{repo}/releases/tag/{target_tag}"
        has_update = parse_semver(target_tag) > parse_semver(current_tag)

    target_version = target_tag.lstrip("v")
    lite_version = f"{target_version}-lite.1"
    result = {
        "has_update": has_update,
        "current_tag": current_tag,
        "target_tag": target_tag,
        "target_version": target_version,
        "lite_version": lite_version,
        "release_url": release_url,
    }
    append_github_output(args.github_output, result)
    print(json.dumps(result, indent=2, ensure_ascii=False))
    return 0


def _ensure_upstream_remote(repo_root: Path, remote_url: str) -> None:
    existing = _git(repo_root, "remote", "get-url", "upstream", check=False)
    if existing.returncode != 0:
        _git(repo_root, "remote", "add", "upstream", remote_url)
    elif existing.stdout.strip() != remote_url:
        _git(repo_root, "remote", "set-url", "upstream", remote_url)


def _prune_worktree(repo_root: Path, manifest: dict[str, Any]) -> int:
    pruned: set[str] = set()

    # 1) Clear conflicts on already-pruned paths before touching the rest of the tree.
    unmerged = _git_list_z(repo_root, "diff", "--name-only", "--diff-filter=U", "-z")
    pruned_unmerged = [p for p in unmerged if ci.matches_prune_rule(p, manifest) is not None]
    if pruned_unmerged:
        _batched_git_rm(repo_root, pruned_unmerged)
        pruned.update(pruned_unmerged)

    # 2) Remove any tracked file matching prune rules (e.g. new upstream files inside pruned dirs).
    tracked = _git_list_z(repo_root, "ls-files", "-z")
    pruned_tracked = [p for p in tracked if ci.matches_prune_rule(p, manifest) is not None]
    if pruned_tracked:
        _batched_git_rm(repo_root, pruned_tracked)
        pruned.update(pruned_tracked)

    # 3) Remove untracked non-ignored files matching prune rules.
    untracked = _git_list_z(repo_root, "ls-files", "--others", "--exclude-standard", "-z")
    for rel in untracked:
        if ci.matches_prune_rule(rel, manifest) is not None:
            full = repo_root / rel
            if full.is_dir() and not full.is_symlink():
                shutil.rmtree(full)
            elif full.exists() or full.is_symlink():
                full.unlink()
            pruned.add(rel)

    return len(pruned)


def _changed_since_base(repo_root: Path, base_sha: str, prefix: str) -> list[str]:
    changed = set(_git_list_z(repo_root, "diff", "--name-only", "-z", base_sha, "--", prefix))
    untracked = _git_list_z(repo_root, "ls-files", "--others", "--exclude-standard", "-z", "--", prefix)
    changed.update(untracked)
    return sorted(changed)


def _stage_sync_changes(repo_root: Path, exclude_path: Path | None) -> None:
    _git(repo_root, "add", "-u")
    untracked = _git_list_z(repo_root, "ls-files", "--others", "--exclude-standard", "-z")
    excl_rel: str | None = None
    if exclude_path is not None:
        try:
            excl_rel = exclude_path.resolve().relative_to(repo_root.resolve()).as_posix()
        except ValueError:
            excl_rel = None
    to_add = [p for p in untracked if p != excl_rel]
    for i in range(0, len(to_add), 200):
        _git(repo_root, "add", "--", *to_add[i : i + 200])


def _run_generators(repo_root: Path, base_sha: str) -> list[str]:
    failures: list[str] = []
    for input_prefix, script_rel, cmd, required_tool in GENERATORS:
        if not (repo_root / script_rel).is_file():
            continue
        if not _changed_since_base(repo_root, base_sha, input_prefix):
            continue
        if shutil.which(required_tool) is None:
            failures.append(f"{script_rel}: required tool `{required_tool}` not found in PATH")
            continue
        proc = subprocess.run(cmd, cwd=repo_root, text=True, capture_output=True)
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip().splitlines()
            first = detail[-1] if detail else f"exit {proc.returncode}"
            failures.append(f"{script_rel}: {first}")
    return failures


def _merge_in_progress(repo_root: Path) -> bool:
    return (repo_root / ".git" / "MERGE_HEAD").exists()


def _abort_merge_if_active(repo_root: Path) -> None:
    if _merge_in_progress(repo_root):
        _git(repo_root, "merge", "--abort", check=False)


def _render_report(payload: dict[str, Any]) -> str:
    tag = payload["target_tag"]
    lines = [
        f"# 上游同步报告：{tag}",
        "",
        f"- **上游版本**：`{tag}`（Lite 目标版本 `{payload['lite_version']}`）",
        f"- **目标分支**：`{payload['branch']}`",
        f"- **状态**：`{payload['status']}`（原因：`{payload['reason']}`）",
        f"- **已自动裁剪文件数**：{payload['pruned_count']}",
        f"- **已创建提交**：{'是' if payload['commit_created'] else '否'}",
        "",
    ]

    if payload["unknown_modules"]:
        lines.append(f"## 发现未知上游新模块（{len(payload['unknown_modules'])}）")
        lines.append("")
        lines.append("以下模块不在 `tooling/lite_sync/manifest.json` 白名单内，请决定保留或裁剪：")
        for item in payload["unknown_modules"]:
            lines.append(f"- `[{item['checkpoint']}]` `{item['path']}`")
        lines.append("")
        lines.append("登记命令示例：")
        lines.append("```bash")
        first = payload["unknown_modules"][0]["path"]
        lines.append(f"python3 tooling/lite_sync/sync.py register --prune {first}")
        lines.append(f"python3 tooling/lite_sync/sync.py register --keep {first}")
        lines.append("```")
        lines.append("")

    if payload["semantic_conflicts"]:
        lines.append(f"## 需要人工/AI 处理的语义冲突（{len(payload['semantic_conflicts'])}）")
        lines.append("")
        for path in payload["semantic_conflicts"]:
            lines.append(f"- `{path}`")
        lines.append("")

    if payload["workflow_changes"]:
        lines.append(f"## 上游修改了保留的 CI 工作流（{len(payload['workflow_changes'])}）")
        lines.append("")
        lines.append("CI 模式不会自动提交对 `.github/workflows/` 的上游改动，请人工审阅：")
        for path in payload["workflow_changes"]:
            lines.append(f"- `{path}`")
        lines.append("")

    if payload["generator_failures"]:
        lines.append(f"## 生成器失败（{len(payload['generator_failures'])}）")
        lines.append("")
        for err in payload["generator_failures"]:
            lines.append(f"- {err}")
        lines.append("")

    inv = payload.get("invariants")
    if inv and not inv.get("ok", True):
        lines.append("## 不变量检查未通过")
        lines.append("")
        for item in inv.get("pruned_resurrections", []):
            lines.append(f"- 裁剪文件复活：`{item['path']}`（`{item['rule']}`）")
        for item in inv.get("identity_violations", []):
            lines.append(f"- 身份不变量 `{item['kind']}`：`{item['path']}` — {item['value']!r}（{item['description']}）")
        for item in inv.get("forbidden_imports", []):
            lines.append(f"- 禁止导入：`{item['path']}:{item['line']}` `{item['text']}`")
        for item in inv.get("android_extra_translations", []):
            lines.append(
                f"- Android 多余译文：`{item['path']}` `<{item['tag']} name=\"{item['name']}\">`"
            )
        lines.append("")

    lines.extend(
        [
            "## 交接提示词",
            "",
            "如需在本地交给 Antigravity 接手，可直接复制：",
            "",
            f"> 请按 upstream-sync 技能接手同步上游 {tag}",
            "",
        ]
    )
    return "\n".join(lines)


def cmd_run(args: argparse.Namespace) -> int:
    repo_root = args.repo_root.resolve()
    manifest = ci.load_manifest(repo_root)
    tag = args.tag
    base_ref = args.base if args.base is not None else ("main" if args.ci else "HEAD")
    branch = args.branch or f"sync/upstream-{tag}"
    remote_url = args.remote_url or manifest["upstream"]["url"]
    lite_version = f"{tag.lstrip('v')}-lite.1"
    report_out: Path | None = args.report_out.resolve() if args.report_out else None

    _ensure_upstream_remote(repo_root, remote_url)
    # Fetch directly into FETCH_HEAD so Lite's own tag namespace is never polluted.
    _git(repo_root, "fetch", "--no-tags", "upstream", f"refs/tags/{tag}")
    fetch_sha = _git(repo_root, "rev-parse", "FETCH_HEAD^{commit}").stdout.strip()

    # In local mode, resume an active merge in place so register edits survive.
    resuming_merge = False
    if not args.ci and _merge_in_progress(repo_root):
        cur_branch = _git(repo_root, "rev-parse", "--abbrev-ref", "HEAD").stdout.strip()
        merge_sha = _git(repo_root, "rev-parse", "MERGE_HEAD^{commit}").stdout.strip()
        if cur_branch == branch and merge_sha == fetch_sha:
            resuming_merge = True

    if resuming_merge:
        base_sha = _git(repo_root, "rev-parse", "HEAD").stdout.strip()
    else:
        base_sha = _git(repo_root, "rev-parse", base_ref).stdout.strip()
        _git(repo_root, "checkout", "-B", branch, base_sha)
        merge_proc = _git(repo_root, "merge", "--no-commit", "--no-ff", fetch_sha, check=False)
        if merge_proc.returncode != 0 and not _merge_in_progress(repo_root):
            unmerged_check = _git_list_z(repo_root, "diff", "--name-only", "--diff-filter=U", "-z")
            if not unmerged_check:
                raise RuntimeError(f"git merge failed unexpectedly: {merge_proc.stderr.strip()}")

    pruned_count = _prune_worktree(repo_root, manifest)
    semantic_conflicts = _git_list_z(repo_root, "diff", "--name-only", "--diff-filter=U", "-z")
    unknown_modules = ci.find_unknown_modules(repo_root, manifest)
    workflow_changes = _changed_since_base(repo_root, base_sha, ".github/workflows/")

    generator_failures: list[str] = []
    invariants: dict[str, Any] | None = None
    commit_created = False

    if semantic_conflicts:
        status = "needs_handoff"
        reason = "semantic_conflicts"
        if args.ci:
            _abort_merge_if_active(repo_root)
    elif unknown_modules:
        status = "needs_handoff"
        reason = "unknown_modules"
        if args.ci and not workflow_changes:
            _stage_sync_changes(repo_root, report_out)
            _git(repo_root, "commit", "-m", f"sync(upstream): preview {tag} (pending new-module decision)")
            commit_created = True
        elif args.ci:
            _abort_merge_if_active(repo_root)
    elif args.ci and workflow_changes:
        status = "needs_handoff"
        reason = "workflow_changes"
        _abort_merge_if_active(repo_root)
    else:
        # Remove upstream translations for pruned keys before generators and invariant checks.
        pruned_android = ci.prune_android_extra_translations(repo_root)
        if pruned_android:
            pruned_count += len(pruned_android)
        generator_failures = _run_generators(repo_root, base_sha)
        invariants = ci.run_all_checks(repo_root)

        if generator_failures:
            status = "needs_handoff"
            reason = "generator_failed"
            if args.ci:
                _abort_merge_if_active(repo_root)
        elif not invariants["ok"]:
            status = "needs_handoff"
            reason = "invariant_violations"
            if args.ci:
                _abort_merge_if_active(repo_root)
        else:
            state = load_state(repo_root)
            state.update(
                {
                    "upstream_repo": manifest["upstream"]["repo"],
                    "last_synced_tag": tag,
                    "last_synced_sha": fetch_sha,
                    "last_synced_at": dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"),
                }
            )
            save_json(repo_root / STATE_REL, state)
            _stage_sync_changes(repo_root, report_out)
            _git(repo_root, "commit", "--allow-empty" if not _merge_in_progress(repo_root) else "--no-edit", "-m", f"sync(upstream): merge {tag} into DSH Lite")
            commit_created = True
            status = "ready_for_ci"
            reason = "clean"

    payload: dict[str, Any] = {
        "status": status,
        "reason": reason,
        "branch": branch,
        "commit_created": commit_created,
        "target_tag": tag,
        "lite_version": lite_version,
        "pruned_count": pruned_count,
        "conflict_count": len(semantic_conflicts),
        "unknown_count": len(unknown_modules),
        "semantic_conflicts": semantic_conflicts,
        "unknown_modules": unknown_modules,
        "workflow_changes": workflow_changes,
        "generator_failures": generator_failures,
        "invariants": invariants,
    }

    if report_out is not None:
        report_out.parent.mkdir(parents=True, exist_ok=True)
        report_out.write_text(_render_report(payload), encoding="utf-8")

    append_github_output(
        args.github_output,
        {
            "status": status,
            "reason": reason,
            "branch": branch,
            "commit_created": commit_created,
            "target_tag": tag,
            "lite_version": lite_version,
            "pruned_count": pruned_count,
            "conflict_count": len(semantic_conflicts),
            "unknown_count": len(unknown_modules),
        },
    )
    print(json.dumps(payload, indent=2, ensure_ascii=False))
    return 0


def _infer_prune_bucket(repo_root: Path, norm: str) -> str:
    target = repo_root / norm
    if target.is_file():
        return "prune_files"
    if target.is_dir():
        return "prune_dirs"
    if norm.startswith(".github/workflows/"):
        return "prune_files"
    if Path(norm).suffix.lower() in FILE_SUFFIXES:
        return "prune_files"
    return "prune_dirs"


def _infer_keep_checkpoint(norm: str) -> tuple[str, str] | None:
    best: tuple[int, str, str] | None = None
    for checkpoint, prefix, kind in ci.CHECKPOINT_SPECS:
        if prefix and not norm.startswith(prefix):
            continue
        rest = norm[len(prefix):] if prefix else norm
        if not rest:
            continue
        if kind == "file":
            if "/" in rest:
                continue
            name = rest
        else:
            name = rest.split("/", 1)[0]
        rank = len(prefix)
        if best is None or rank > best[0]:
            best = (rank, checkpoint, name)
    if best is None:
        return None
    return best[1], best[2]


def cmd_register(args: argparse.Namespace) -> int:
    repo_root = args.repo_root.resolve()
    manifest_path = repo_root / MANIFEST_REL
    manifest = ci.load_manifest(repo_root)
    norm = ci.normalize_rel(args.path)
    if not norm:
        raise SystemExit("Path must not be empty.")

    if args.prune:
        bucket = _infer_prune_bucket(repo_root, norm)
        entries = set(manifest.get(bucket, []))
        entries.add(norm)
        manifest[bucket] = sorted(entries)
        save_json(manifest_path, manifest)
        print(json.dumps({"action": "prune", "bucket": bucket, "entry": norm}, ensure_ascii=False))
        return 0

    inferred = _infer_keep_checkpoint(norm)
    if inferred is None:
        raise SystemExit(f"Cannot map {norm!r} to any known_modules checkpoint.")
    checkpoint, name = inferred
    known = manifest.setdefault("known_modules", {})
    entries = set(known.get(checkpoint, []))
    entries.add(name)
    known[checkpoint] = sorted(entries)
    save_json(manifest_path, manifest)
    print(json.dumps({"action": "keep", "checkpoint": checkpoint, "entry": name}, ensure_ascii=False))
    return 0


def build_parser() -> argparse.ArgumentParser:
    default_root = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description="DSH Lite upstream sync helper.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_check = sub.add_parser("check", help="Check upstream for a newer formal release.")
    p_check.add_argument("--repo-root", type=Path, default=default_root)
    p_check.add_argument("--github-output", type=Path, default=None)
    p_check.add_argument("--tag", default=None)
    p_check.set_defaults(func=cmd_check)

    p_run = sub.add_parser("run", help="Fetch, merge, prune, and verify an upstream release tag.")
    p_run.add_argument("--tag", required=True)
    p_run.add_argument("--repo-root", type=Path, default=default_root)
    p_run.add_argument("--ci", action="store_true")
    p_run.add_argument("--base", default=None)
    p_run.add_argument("--branch", default=None)
    p_run.add_argument("--remote-url", default=None)
    p_run.add_argument("--report-out", type=Path, default=None)
    p_run.add_argument("--github-output", type=Path, default=None)
    p_run.set_defaults(func=cmd_run)

    p_reg = sub.add_parser("register", help="Persist a keep/prune decision into manifest.json.")
    group = p_reg.add_mutually_exclusive_group(required=True)
    group.add_argument("--keep", action="store_true")
    group.add_argument("--prune", action="store_true")
    p_reg.add_argument("path")
    p_reg.add_argument("--repo-root", type=Path, default=default_root)
    p_reg.set_defaults(func=cmd_register)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
