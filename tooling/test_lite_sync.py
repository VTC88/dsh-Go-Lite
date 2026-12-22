#!/usr/bin/env python3
"""Unit and synthetic end-to-end tests for tooling/lite_sync."""
from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
LITE_SYNC_DIR = REPO_ROOT / "tooling" / "lite_sync"
sys.path.insert(0, str(LITE_SYNC_DIR))

import check_invariants as ci  # noqa: E402
import sync  # noqa: E402


def _git(cwd: Path, *args: str) -> str:
    proc = subprocess.run(
        ["git", *args],
        cwd=cwd,
        text=True,
        capture_output=True,
        check=True,
    )
    return proc.stdout.strip()


def _write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


def _commit_all(cwd: Path, message: str) -> str:
    _git(cwd, "add", "-A")
    _git(cwd, "commit", "-m", message)
    return _git(cwd, "rev-parse", "HEAD")


def _parse_kv(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        k, v = line.split("=", 1)
        out[k] = v
    return out


class RealRepoInvariantTests(unittest.TestCase):
    def test_real_repo_passes_invariants(self) -> None:
        result = ci.run_all_checks(REPO_ROOT)
        self.assertTrue(result["ok"], f"Unexpected violations: {result}")

    def test_manifest_has_zero_false_positives_and_full_deletion_coverage(self) -> None:
        manifest = ci.load_manifest(REPO_ROOT)
        head_files = _git(REPO_ROOT, "ls-tree", "-r", "--name-only", "HEAD").splitlines()

        fp = [f for f in head_files if ci.matches_prune_rule(f, manifest) is not None]
        self.assertEqual(fp, [], f"Tracked HEAD files matched prune rules: {fp}")

        # Shallow/branch CI checkouts (e.g. sync PRs) may not have a local `main` ref.
        has_main = subprocess.run(
            ["git", "rev-parse", "--verify", "main"],
            cwd=REPO_ROOT,
            capture_output=True,
        ).returncode == 0
        if has_main:
            main_files = _git(REPO_ROOT, "ls-tree", "-r", "--name-only", "main").splitlines()
            deleted = sorted(set(main_files) - set(head_files))
            if deleted:
                uncovered = [f for f in deleted if ci.matches_prune_rule(f, manifest) is None]
                self.assertEqual(uncovered, [], f"Deleted files missing from manifest: {uncovered}")


class InvariantDetectionTests(unittest.TestCase):
    def _make_minimal_repo(self, root: Path) -> dict:
        manifest = {
            "schema_version": 1,
            "upstream": {
                "repo": "ccch1mneyyy/dsh-Go",
                "url": "https://github.com/ccch1mneyyy/dsh-Go.git",
                "release_tag_regex": r"^v[0-9]+\.[0-9]+\.[0-9]+$",
            },
            "prune_dirs": ["app/ios", "packages/dsh_tavern"],
            "prune_globs": ["docs/guide/**/06-pets.md"],
            "prune_files": [".github/workflows/goldens.yml"],
            "known_modules": {
                "root_dirs": [".github", "app", "docs", "packages", "tooling"],
                "packages": ["dsh_client", "dsh_remote"],
                "app_lib_dirs": ["links", "ui"],
                "app_lib_ui_dirs": ["chat"],
                "android_dsh_app_dirs": ["phone"],
                "runtime_dirs": ["bridge"],
                "workflows": ["ci.yml", "runtime.yml", "upstream-sync.yml"],
            },
            "identity_invariants": {
                "required_literals": [
                    {
                        "path": "app/android/app/build.gradle.kts",
                        "contains": 'applicationId = "io.github.vtc88.dsh_lite"',
                        "description": "appId",
                    },
                    {
                        "path": "app/android/app/src/main/AndroidManifest.xml",
                        "contains": 'android:scheme="dshlite"',
                        "description": "scheme",
                    },
                ],
                "forbidden_literals": [
                    {
                        "path": "app/android/app/src/main/AndroidManifest.xml",
                        "forbids": 'android:scheme="dshgo"',
                        "description": "no dshgo",
                    },
                    {
                        "path": "app/pubspec.yaml",
                        "forbids": "dsh_tavern",
                        "description": "no dsh_tavern",
                    },
                ],
                "forbidden_import_patterns": [
                    r"package:dsh_tavern/",
                    r"package:dsh_app/ui/(tavern|pets)/",
                    r"io\.github\.ccch1mneyyy\.dsh_app\.companion\.",
                ],
            },
        }
        _write(root / "tooling/lite_sync/manifest.json", json.dumps(manifest))
        _write(root / "app/android/app/build.gradle.kts", 'applicationId = "io.github.vtc88.dsh_lite"\n')
        _write(root / "app/android/app/src/main/AndroidManifest.xml", '<data android:scheme="dshlite" />\n')
        _write(root / "app/pubspec.yaml", "name: dsh_app\n")
        _write(root / "app/lib/links/link_router.dart", "const appLinkScheme = 'dshlite';\n")
        return manifest

    def test_detects_resurrection_unknown_identity_and_imports(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self._make_minimal_repo(root)
            self.assertTrue(ci.run_all_checks(root)["ok"])

            # 1) Pruned resurrections
            _write(root / "app/ios/Runner.swift", "// resurrected\n")
            _write(root / "docs/guide/en/06-pets.md", "pets\n")
            # 2) Unknown new modules across multiple checkpoints
            _write(root / "packages/new_pkg/pubspec.yaml", "name: new_pkg\n")
            _write(root / "app/lib/ui/arcade/page.dart", "class Arcade {}\n")
            _write(root / ".github/workflows/new-check.yml", "name: new\n")
            # 3) Identity regressions
            _write(root / "app/android/app/build.gradle.kts", 'applicationId = "io.github.ccch1mneyyy.dsh_app"\n')
            _write(root / "app/android/app/src/main/AndroidManifest.xml", '<data android:scheme="dshgo" />\n')
            _write(root / "app/pubspec.yaml", "dependencies:\n  dsh_tavern:\n")
            # 4) Forbidden imports
            _write(root / "app/lib/links/bad.dart", "import 'package:dsh_tavern/foo.dart';\n")
            _write(
                root / "app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/Bad.kt",
                "import io.github.ccch1mneyyy.dsh_app.companion.X\n",
            )

            res = ci.run_all_checks(root)
            self.assertFalse(res["ok"])
            self.assertEqual(
                {x["path"] for x in res["pruned_resurrections"]},
                {"app/ios/Runner.swift", "docs/guide/en/06-pets.md"},
            )
            self.assertEqual(
                {(x["checkpoint"], x["name"]) for x in res["unknown_modules"]},
                {
                    ("packages", "new_pkg"),
                    ("app_lib_ui_dirs", "arcade"),
                    ("workflows", "new-check.yml"),
                },
            )
            self.assertGreaterEqual(len(res["identity_violations"]), 4)
            self.assertEqual(len(res["forbidden_imports"]), 2)

    def test_android_res_parity_detects_and_prunes_extra_translations(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self._make_minimal_repo(root)
            res_dir = root / "app/android/app/src/main/res"
            _write(
                res_dir / "values/i18n_strings.xml",
                '<?xml version="1.0" encoding="utf-8"?>\n'
                "<resources>\n"
                '    <string name="keep_me">Keep</string>\n'
                '    <plurals name="keep_count">\n'
                '        <item quantity="one">%d item</item>\n'
                '        <item quantity="other">%d items</item>\n'
                "    </plurals>\n"
                "</resources>\n",
            )
            _write(
                res_dir / "values-es/i18n_strings.xml",
                '<?xml version="1.0" encoding="utf-8"?>\n'
                "<resources>\n"
                '    <string name="keep_me">Mantener</string>\n'
                '    <string name="pet_foo">Mascota</string>\n'
                '    <plurals name="pet_count">\n'
                '        <item quantity="one">%d mascota</item>\n'
                '        <item quantity="other">%d mascotas</item>\n'
                "    </plurals>\n"
                '    <plurals name="keep_count">\n'
                '        <item quantity="one">%d elemento</item>\n'
                '        <item quantity="other">%d elementos</item>\n'
                "    </plurals>\n"
                "</resources>\n",
            )
            _write(
                res_dir / "values-night/colors.xml",
                '<?xml version="1.0" encoding="utf-8"?>\n'
                "<resources>\n"
                '    <color name="night_only">#000000</color>\n'
                "</resources>\n",
            )

            extras = ci.check_android_res_parity(root)
            self.assertEqual(
                extras,
                [
                    {"path": "app/android/app/src/main/res/values-es/i18n_strings.xml", "tag": "string", "name": "pet_foo"},
                    {"path": "app/android/app/src/main/res/values-es/i18n_strings.xml", "tag": "plurals", "name": "pet_count"},
                ],
            )
            self.assertFalse(ci.run_all_checks(root)["ok"])

            modified = ci.prune_android_extra_translations(root)
            self.assertEqual(modified, ["app/android/app/src/main/res/values-es/i18n_strings.xml"])
            self.assertEqual(ci.check_android_res_parity(root), [])
            self.assertTrue(ci.run_all_checks(root)["ok"])
            cleaned = (res_dir / "values-es/i18n_strings.xml").read_text(encoding="utf-8")
            self.assertIn('name="keep_me"', cleaned)
            self.assertIn('name="keep_count"', cleaned)
            self.assertNotIn("pet_foo", cleaned)
            self.assertNotIn("pet_count", cleaned)


class SemverReleaseFilterTests(unittest.TestCase):
    def test_filters_run_draft_and_prerelease(self) -> None:
        releases = [
            {"tag_name": "v2.2.0-run.2", "draft": False, "prerelease": False, "html_url": "u1"},
            {"tag_name": "v2.2.0-run.1", "draft": False, "prerelease": False, "html_url": "u2"},
            {"tag_name": "v2.3.0", "draft": True, "prerelease": False, "html_url": "u3"},
            {"tag_name": "v2.4.0", "draft": False, "prerelease": True, "html_url": "u4"},
            {"tag_name": "v2.1.0", "draft": False, "prerelease": False, "html_url": "u5"},
            {"tag_name": "v2.2.0", "draft": False, "prerelease": False, "html_url": "u6"},
        ]
        found = sync.select_latest_release(releases, r"^v[0-9]+\.[0-9]+\.[0-9]+$")
        self.assertEqual(found, ("v2.2.0", "u6"))


class SyntheticUpstreamSyncTests(unittest.TestCase):
    def _init_repos(self, root: Path) -> tuple[Path, Path, str]:
        upstream = root / "upstream"
        lite = root / "lite"
        upstream.mkdir()
        _git(upstream, "init", "-b", "main")
        _git(upstream, "config", "user.email", "test@example.com")
        _git(upstream, "config", "user.name", "Test")

        # Base upstream v2.1.0
        _write(upstream / "app/lib/links/link_router.dart", "const appLinkScheme = 'dshgo';\nline2\nline3\n")
        _write(upstream / "app/lib/core/keep.dart", "int version = 1;\n")
        _write(upstream / "app/ios/Runner.swift", "ios v1\n")
        _write(upstream / "app/lib/tavern/a.dart", "tavern v1\n")
        _write(upstream / "app/lib/tavern/b.dart", "tavern b v1\n")
        _write(upstream / "app/lib/tavern/c.dart", "tavern c v1\n")
        _write(upstream / "app/lib/tavern/d.dart", "tavern d v1\n")
        _write(upstream / "app/lib/tavern/e.dart", "tavern e v1\n")
        _write(upstream / ".github/workflows/runtime.yml", "name: runtime\non: push\n")
        _write(upstream / "app/android/app/build.gradle.kts", 'applicationId = "io.github.ccch1mneyyy.dsh_app"\n')
        _write(upstream / "app/android/app/src/main/AndroidManifest.xml", '<data android:scheme="dshgo" />\n')
        base_sha = _commit_all(upstream, "upstream v2.1.0")
        _git(upstream, "tag", "v2.1.0")

        # Fork Lite from upstream base and prune + rebrand
        shutil.copytree(upstream, lite)
        _git(lite, "config", "user.email", "lite@example.com")
        _git(lite, "config", "user.name", "Lite")
        shutil.rmtree(lite / "app/ios")
        shutil.rmtree(lite / "app/lib/tavern")
        _write(lite / "app/lib/links/link_router.dart", "const appLinkScheme = 'dshlite';\nline2\nline3\n")
        _write(lite / "app/android/app/build.gradle.kts", 'applicationId = "io.github.vtc88.dsh_lite"\n')
        _write(lite / "app/android/app/src/main/AndroidManifest.xml", '<data android:scheme="dshlite" />\n')

        manifest = {
            "schema_version": 1,
            "upstream": {
                "repo": "ccch1mneyyy/dsh-Go",
                "url": str(upstream),
                "release_tag_regex": r"^v[0-9]+\.[0-9]+\.[0-9]+$",
            },
            "prune_dirs": ["app/ios", "app/lib/tavern"],
            "prune_globs": [],
            "prune_files": [],
            "known_modules": {
                "root_dirs": [".github", "app", "tooling"],
                "packages": [],
                "app_lib_dirs": ["core", "links"],
                "app_lib_ui_dirs": [],
                "android_dsh_app_dirs": [],
                "runtime_dirs": [],
                "workflows": ["runtime.yml"],
            },
            "identity_invariants": {
                "required_literals": [
                    {
                        "path": "app/android/app/build.gradle.kts",
                        "contains": 'applicationId = "io.github.vtc88.dsh_lite"',
                        "description": "appId",
                    },
                    {
                        "path": "app/android/app/src/main/AndroidManifest.xml",
                        "contains": 'android:scheme="dshlite"',
                        "description": "scheme",
                    },
                ],
                "forbidden_literals": [
                    {
                        "path": "app/android/app/src/main/AndroidManifest.xml",
                        "forbids": 'android:scheme="dshgo"',
                        "description": "no dshgo",
                    },
                ],
                "forbidden_import_patterns": [],
            },
        }
        state = {
            "upstream_repo": "ccch1mneyyy/dsh-Go",
            "last_synced_tag": "v2.1.0",
            "last_synced_sha": base_sha,
            "last_synced_at": "2026-12-22T00:00:00Z",
        }
        _write(lite / "tooling/lite_sync/manifest.json", json.dumps(manifest, indent=2))
        _write(lite / "tooling/lite_sync/state.json", json.dumps(state, indent=2))
        _commit_all(lite, "lite baseline")
        return upstream, lite, base_sha

    def _run_sync(self, lite: Path, upstream: Path, tag: str, report: Path, gh_out: Path, ci_mode: bool = True) -> dict[str, str]:
        argv = [
            "run",
            "--tag", tag,
            "--repo-root", str(lite),
            "--remote-url", str(upstream),
            "--report-out", str(report),
            "--github-output", str(gh_out),
        ]
        if ci_mode:
            argv.append("--ci")
        sync.main(argv)
        return _parse_kv(gh_out)

    def test_clean_upstream_release_creates_two_parent_merge(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            upstream, lite, _ = self._init_repos(root)
            _write(upstream / "app/lib/core/keep.dart", "int version = 2;\n")
            _write(upstream / "app/ios/Runner.swift", "ios v2\n")
            _write(upstream / "app/ios/NewFile.swift", "new pruned\n")
            _write(upstream / "app/lib/tavern/new.dart", "new tavern\n")
            v220_sha = _commit_all(upstream, "upstream v2.2.0")
            _git(upstream, "tag", "v2.2.0")

            kv = self._run_sync(lite, upstream, "v2.2.0", root / "report.md", root / "gh.out")
            self.assertEqual(kv["status"], "ready_for_ci")
            self.assertEqual(kv["reason"], "clean")
            self.assertEqual(kv["commit_created"], "true")
            self.assertEqual(kv["conflict_count"], "0")
            self.assertEqual(kv["unknown_count"], "0")
            self.assertGreaterEqual(int(kv["pruned_count"]), 3)
            self.assertFalse((lite / "app/ios").exists())
            self.assertFalse((lite / "app/lib/tavern").exists())
            self.assertEqual((lite / "app/lib/core/keep.dart").read_text(), "int version = 2;\n")

            parents = _git(lite, "rev-list", "--parents", "-n", "1", "HEAD").split()
            self.assertEqual(len(parents), 3, f"Expected 2-parent merge commit, got {parents}")
            state = json.loads((lite / "tooling/lite_sync/state.json").read_text())
            self.assertEqual(state["last_synced_tag"], "v2.2.0")
            self.assertEqual(state["last_synced_sha"], v220_sha)

    def test_unknown_module_then_register_prune_and_keep(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            upstream, lite, _ = self._init_repos(root)
            _write(upstream / "app/lib/mystery/feature.dart", "class Mystery {}\n")
            _commit_all(upstream, "upstream v2.2.0")
            _git(upstream, "tag", "v2.2.0")

            report = root / "report.md"
            gh_out = root / "gh.out"
            kv = self._run_sync(lite, upstream, "v2.2.0", report, gh_out)
            self.assertEqual(kv["status"], "needs_handoff")
            self.assertEqual(kv["reason"], "unknown_modules")
            self.assertEqual(kv["unknown_count"], "1")
            self.assertIn("app/lib/mystery", report.read_text(encoding="utf-8"))

            # Reset to main and register --prune, then re-run
            _git(lite, "checkout", "main")
            sync.main(["register", "--prune", "app/lib/mystery", "--repo-root", str(lite)])
            _commit_all(lite, "register prune mystery")

            kv2 = self._run_sync(lite, upstream, "v2.2.0", root / "report2.md", root / "gh2.out")
            self.assertEqual(kv2["status"], "ready_for_ci")
            self.assertFalse((lite / "app/lib/mystery").exists())

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            upstream, lite, _ = self._init_repos(root)
            _write(upstream / "app/lib/cool_new/feature.dart", "class Cool {}\n")
            _commit_all(upstream, "upstream v2.2.0")
            _git(upstream, "tag", "v2.2.0")

            kv = self._run_sync(lite, upstream, "v2.2.0", root / "report.md", root / "gh.out")
            self.assertEqual(kv["status"], "needs_handoff")
            self.assertEqual(kv["reason"], "unknown_modules")

            _git(lite, "checkout", "main")
            sync.main(["register", "--keep", "app/lib/cool_new", "--repo-root", str(lite)])
            _commit_all(lite, "register keep cool_new")

            kv2 = self._run_sync(lite, upstream, "v2.2.0", root / "report2.md", root / "gh2.out")
            self.assertEqual(kv2["status"], "ready_for_ci")
            self.assertTrue((lite / "app/lib/cool_new/feature.dart").is_file())

    def test_semantic_conflict_auto_clears_five_pruned_conflicts(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            upstream, lite, _ = self._init_repos(root)
            # 5 pruned-dir conflicts (modified in upstream, deleted in Lite)
            for name in ("a", "b", "c", "d", "e"):
                _write(upstream / f"app/lib/tavern/{name}.dart", f"tavern {name} v2\n")
            # 1 real semantic conflict on a kept file
            _write(upstream / "app/lib/links/link_router.dart", "const appLinkScheme = 'dshgo-v2';\nline2\nline3\n")
            _commit_all(upstream, "upstream v2.2.0")
            _git(upstream, "tag", "v2.2.0")

            report = root / "report.md"
            kv = self._run_sync(lite, upstream, "v2.2.0", report, root / "gh.out", ci_mode=False)
            self.assertEqual(kv["status"], "needs_handoff")
            self.assertEqual(kv["reason"], "semantic_conflicts")
            self.assertEqual(kv["conflict_count"], "1")
            self.assertEqual(kv["commit_created"], "false")

            text = report.read_text(encoding="utf-8")
            self.assertIn("app/lib/links/link_router.dart", text)
            for name in ("a", "b", "c", "d", "e"):
                self.assertNotIn(f"app/lib/tavern/{name}.dart", text)
            unmerged = _git(lite, "diff", "--name-only", "--diff-filter=U").splitlines()
            self.assertEqual(unmerged, ["app/lib/links/link_router.dart"])

    def test_workflow_change_stops_in_ci_mode(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            upstream, lite, _ = self._init_repos(root)
            _write(upstream / ".github/workflows/runtime.yml", "name: runtime\non: [push, pull_request]\n")
            _commit_all(upstream, "upstream v2.2.0")
            _git(upstream, "tag", "v2.2.0")

            report = root / "report.md"
            kv = self._run_sync(lite, upstream, "v2.2.0", report, root / "gh.out", ci_mode=True)
            self.assertEqual(kv["status"], "needs_handoff")
            self.assertEqual(kv["reason"], "workflow_changes")
            self.assertEqual(kv["commit_created"], "false")
            self.assertIn(".github/workflows/runtime.yml", report.read_text(encoding="utf-8"))
            self.assertEqual(_git(lite, "status", "--porcelain"), "")

    def test_annotated_tag_records_commit_sha(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            upstream, lite, _ = self._init_repos(root)
            _write(upstream / "app/lib/core/keep.dart", "int version = 2;\n")
            v220_commit_sha = _commit_all(upstream, "upstream v2.2.0")
            _git(upstream, "tag", "-a", "v2.2.0", "-m", "release v2.2.0")
            tag_obj_sha = _git(upstream, "rev-parse", "refs/tags/v2.2.0")
            self.assertNotEqual(tag_obj_sha, v220_commit_sha)

            kv = self._run_sync(lite, upstream, "v2.2.0", root / "report.md", root / "gh.out", ci_mode=True)
            self.assertEqual(kv["status"], "ready_for_ci")
            state = json.loads((lite / "tooling/lite_sync/state.json").read_text(encoding="utf-8"))
            self.assertEqual(state["last_synced_sha"], v220_commit_sha)

    def test_local_in_place_resume_after_register(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            upstream, lite, _ = self._init_repos(root)
            _write(upstream / "app/lib/mystery/feature.dart", "class Mystery {}\n")
            _commit_all(upstream, "upstream v2.2.0")
            _git(upstream, "tag", "v2.2.0")

            kv1 = self._run_sync(lite, upstream, "v2.2.0", root / "r1.md", root / "g1.out", ci_mode=False)
            self.assertEqual(kv1["status"], "needs_handoff")
            self.assertEqual(kv1["reason"], "unknown_modules")
            self.assertTrue((lite / ".git" / "MERGE_HEAD").exists())

            sync.main(["register", "--prune", "app/lib/mystery", "--repo-root", str(lite)])
            kv2 = self._run_sync(lite, upstream, "v2.2.0", root / "r2.md", root / "g2.out", ci_mode=False)
            self.assertEqual(kv2["status"], "ready_for_ci")
            self.assertEqual(kv2["commit_created"], "true")
            self.assertFalse((lite / "app/lib/mystery").exists())

            manifest = json.loads((lite / "tooling/lite_sync/manifest.json").read_text(encoding="utf-8"))
            self.assertIn("app/lib/mystery", manifest["prune_dirs"])
            parents = _git(lite, "rev-list", "--parents", "-n", "1", "HEAD").split()
            self.assertEqual(len(parents), 3, f"Expected 2-parent merge commit, got {parents}")


if __name__ == "__main__":
    unittest.main()
