#!/usr/bin/env python3
"""Check per-flavor runtime inputs and built APK runtime payloads.

Pre-build mode validates runtime/out/<abi> inputs used by Android sourceSets.
Post-build mode (--apk <path>) opens the final APK ZIP and verifies that
assets/runtime/manifest.json, every declared archive, and every required JNI
binary are actually packaged with matching sizes and SHA-256 digests under the
same rules Android's RuntimeManifest.kt enforces.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys
import zipfile


ROOT = Path(__file__).resolve().parent.parent
ABIS = {"arm64": "arm64-v8a", "x64": "x86_64"}
REQUIRED_JNI = ("libproot.so", "libproot-loader.so", "libtalloc.so", "libandroid-shmem.so")
SHA256_RE = re.compile(r"[0-9a-f]{64}")


def _check_sha256_str(digest: object, label: str) -> str:
    if not isinstance(digest, str) or SHA256_RE.fullmatch(digest) is None:
        raise ValueError(f"invalid sha256 for {label}")
    return digest


def _check_int(value: object, label: str, *, minimum: int) -> int:
    if type(value) is not int or value < minimum:
        raise ValueError(f"invalid byte count for {label}: {value!r}")
    return value


def validate_manifest(manifest: object, abi: str, source: str) -> tuple[int, str, list[tuple[str, dict]], dict[str, dict]]:
    """Validate manifest.json under the exact rules Android's RuntimeManifest.kt requires."""
    if not isinstance(manifest, dict) or manifest.get("abi") != abi:
        raise ValueError(f"{source}: expected ABI {abi}")
    runtime_version = manifest.get("runtimeVersion")
    if not isinstance(runtime_version, str) or not runtime_version.strip():
        raise ValueError(f"{source}: missing or empty runtimeVersion")
    schema = manifest.get("schema", 1)
    if type(schema) is not int or schema not in (1, 2):
        raise ValueError(f"{source}: unsupported runtime schema {schema!r}")
    if schema == 1:
        if "layers" in manifest:
            raise ValueError(f"{source}: schema 1 must not contain layers")
        if "uncompressedBytes" in manifest:
            _check_int(manifest["uncompressedBytes"], f"{source}: uncompressedBytes", minimum=0)
        archives = [(
            "rootfs",
            {
                "asset": manifest["rootfs"],
                "bytes": _check_int(manifest["rootfsBytes"], f"{source}: rootfsBytes", minimum=1),
                "sha256": _check_sha256_str(manifest["rootfsSha256"], f"{source}: rootfsSha256"),
            },
        )]
    else:
        if any(key in manifest for key in ("rootfs", "rootfsSha256", "rootfsFormat")):
            raise ValueError(f"{source}: schema 2 must not contain a single rootfs archive")
        layers = manifest["layers"]
        if not isinstance(layers, dict) or set(layers) != {"base", "engine"}:
            raise ValueError(f"{source}: schema 2 requires base and engine layers")
        archives = []
        for kind in ("base", "engine"):
            layer = layers[kind]
            if not isinstance(layer, dict):
                raise ValueError(f"{source}: invalid {kind} archive record")
            _check_int(layer["bytes"], f"{source}: layers.{kind}.bytes", minimum=1)
            _check_sha256_str(layer["sha256"], f"{source}: layers.{kind}.sha256")
            _check_sha256_str(layer["tarSha256"], f"{source}: layers.{kind}.tarSha256")
            _check_int(layer["tarBytes"], f"{source}: layers.{kind}.tarBytes", minimum=0)
            _check_int(layer["uncompressedBytes"], f"{source}: layers.{kind}.uncompressedBytes", minimum=0)
            archives.append((kind, layer))
    for kind, archive in archives:
        name = archive["asset"]
        if name not in (f"{kind}-{abi}.tar.xz", f"{kind}-{abi}.tar.gz"):
            raise ValueError(f"{source}: invalid {kind} asset name for {abi}")
    jni = manifest["jniLibs"]
    if not isinstance(jni, dict):
        raise ValueError(f"{source}: invalid jniLibs record")
    for name in REQUIRED_JNI:
        if name not in jni:
            raise ValueError(f"{source}: missing required jniLibs entry {name}")
    validated_jni: dict[str, dict] = {}
    for name, record in jni.items():
        if Path(name).name != name or not name.startswith("lib") or not name.endswith(".so"):
            raise ValueError(f"{source}: invalid JNI filename {name!r}")
        if not isinstance(record, dict):
            raise ValueError(f"{source}: invalid JNI record for {name}")
        _check_int(record["bytes"], f"{source}: jniLibs.{name}.bytes", minimum=1)
        _check_sha256_str(record["sha256"], f"{source}: jniLibs.{name}.sha256")
        validated_jni[name] = record
    return schema, runtime_version, archives, validated_jni


def check_file(path: Path, size: int, digest: str) -> None:
    if not path.is_file():
        raise ValueError(f"missing runtime file: {path}")
    _check_int(size, str(path), minimum=1)
    _check_sha256_str(digest, str(path))
    actual_size = path.stat().st_size
    if actual_size != size:
        raise ValueError(f"size mismatch: {path} (got {actual_size}, expected {size})")
    actual = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            actual.update(block)
    if actual.hexdigest() != digest:
        raise ValueError(f"sha256 mismatch: {path}")


def check_zip_member(apk: zipfile.ZipFile, member: str, size: int, digest: str, apk_path: Path) -> None:
    try:
        info = apk.getinfo(member)
    except KeyError as error:
        raise ValueError(f"{apk_path}: missing packaged entry {member}") from error
    if info.file_size != size:
        raise ValueError(f"{apk_path}: size mismatch for {member} (got {info.file_size}, expected {size})")
    actual = hashlib.sha256()
    with apk.open(info, "r") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            actual.update(block)
    if actual.hexdigest() != digest:
        raise ValueError(f"{apk_path}: sha256 mismatch for {member}")


def check_bundle(flavor: str) -> None:
    abi = ABIS[flavor]
    bundle = ROOT / "runtime" / "out" / abi
    assets = bundle / "assets" / "runtime"
    manifest_path = assets / "manifest.json"
    if not manifest_path.is_file():
        raise ValueError(f"missing runtime manifest: {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    schema, runtime_version, archives, jni = validate_manifest(manifest, abi, str(manifest_path))
    for _, archive in archives:
        check_file(assets / archive["asset"], archive["bytes"], archive["sha256"])
    for name, record in jni.items():
        check_file(bundle / "jniLibs" / abi / name, record["bytes"], record["sha256"])
    print(f"runtime verified: {flavor} ({abi}), version {runtime_version}, schema {schema}, {len(archives) + len(jni)} files")


def check_apk(apk_path: Path, flavor: str) -> None:
    abi = ABIS[flavor]
    if not apk_path.is_file():
        raise ValueError(f"missing APK: {apk_path}")
    try:
        with zipfile.ZipFile(apk_path, "r") as apk:
            try:
                manifest_bytes = apk.read("assets/runtime/manifest.json")
            except KeyError as error:
                raise ValueError(f"{apk_path}: missing packaged assets/runtime/manifest.json") from error
            manifest = json.loads(manifest_bytes.decode("utf-8"))
            schema, runtime_version, archives, jni = validate_manifest(
                manifest, abi, f"{apk_path}:assets/runtime/manifest.json"
            )
            for _, archive in archives:
                check_zip_member(apk, f"assets/runtime/{archive['asset']}", archive["bytes"], archive["sha256"], apk_path)
            for name, record in jni.items():
                check_zip_member(apk, f"lib/{abi}/{name}", record["bytes"], record["sha256"], apk_path)
    except zipfile.BadZipFile as error:
        raise ValueError(f"{apk_path}: invalid APK zip: {error}") from error
    print(f"APK runtime verified: {apk_path.name} ({abi}), version {runtime_version}, schema {schema}, {len(archives) + len(jni)} entries")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", type=Path, help="Verify the runtime payload inside this built APK instead of runtime/out/")
    parser.add_argument("flavors", nargs="+", choices=ABIS)
    args = parser.parse_args()
    if args.apk is not None and len(args.flavors) != 1:
        parser.error("--apk requires exactly one flavor")
    failed = False
    for flavor in args.flavors:
        try:
            if args.apk is not None:
                check_apk(args.apk, flavor)
            else:
                check_bundle(flavor)
        except (OSError, ValueError, KeyError, TypeError) as error:
            failed = True
            print(f"build-apk: {flavor}: {error}", file=sys.stderr)
            if args.apk is None:
                print(f"build-apk: rebuild runtime first: bash runtime/build-runtime.sh {ABIS[flavor]}", file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
