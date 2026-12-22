#!/usr/bin/env bash
set -euo pipefail
umask 077

REPO="VTC88/dsh-Go-Lite"
SIGNING_DIR="${DSH_LITE_SIGNING_DIR:-$HOME/.dsh-lite-signing}"
KEY_ALIAS="dsh-lite"
FORCE=0
DRY_RUN=0
CHECK_ONLY=0

usage() {
  cat <<'EOF'
Usage: setup_signing.sh [--repo OWNER/REPO] [--dir DIR] [--force] [--dry-run] [--check]

Generates (or idempotently reuses) a DSH Lite Android release keystore outside
the git repository and uploads all 4 signing secrets via `gh secret set`.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)
      REPO="${2:?--repo requires a value}"
      shift 2
      ;;
    --dir)
      SIGNING_DIR="${2:?--dir requires a value}"
      shift 2
      ;;
    --force)
      FORCE=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --check)
      CHECK_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

find_keytool() {
  if command -v keytool >/dev/null 2>&1; then
    command -v keytool
    return 0
  fi
  local candidate
  for candidate in \
    /opt/homebrew/opt/openjdk/bin/keytool \
    /opt/homebrew/opt/openjdk@*/bin/keytool \
    /usr/local/opt/openjdk/bin/keytool \
    /usr/local/opt/openjdk@*/bin/keytool \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/keytool"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

resolve_abs() {
  local target="$1"
  python3 -c 'import os, sys; print(os.path.realpath(os.path.expanduser(sys.argv[1])))' "$target"
}

KEYTOOL_BIN=""
if KEYTOOL_BIN="$(find_keytool)"; then
  :
else
  KEYTOOL_BIN=""
fi

GH_OK=0
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  GH_OK=1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel 2>/dev/null || true)"
ABS_SIGNING_DIR="$(resolve_abs "$SIGNING_DIR")"

if [[ -n "$REPO_ROOT" ]]; then
  ABS_REPO_ROOT="$(resolve_abs "$REPO_ROOT")"
  case "$ABS_SIGNING_DIR" in
    "$ABS_REPO_ROOT"|"$ABS_REPO_ROOT"/*)
      echo "Error: signing directory must be outside the git repository ($ABS_REPO_ROOT)." >&2
      exit 1
      ;;
  esac
fi

KEYSTORE_PATH="$ABS_SIGNING_DIR/dsh-lite-release.jks"
KEY_ENV_PATH="$ABS_SIGNING_DIR/key.env"
README_PATH="$ABS_SIGNING_DIR/README.txt"

if [[ $CHECK_ONLY -eq 1 ]]; then
  status=0
  [[ -n "$KEYTOOL_BIN" ]] && echo "keytool: OK ($KEYTOOL_BIN)" || { echo "keytool: MISSING" >&2; status=1; }
  [[ $GH_OK -eq 1 ]] && echo "gh auth: OK" || { echo "gh auth: NOT AUTHENTICATED" >&2; status=1; }
  command -v openssl >/dev/null 2>&1 && echo "openssl: OK" || { echo "openssl: MISSING" >&2; status=1; }
  echo "signing dir: $ABS_SIGNING_DIR"
  [[ -f "$KEYSTORE_PATH" && -f "$KEY_ENV_PATH" ]] && echo "keystore: PRESENT (would reuse)" || echo "keystore: ABSENT (would generate)"
  echo "target repo: $REPO"
  exit "$status"
fi

if [[ $DRY_RUN -eq 1 ]]; then
  echo "[dry-run] repo=$REPO"
  echo "[dry-run] signing_dir=$ABS_SIGNING_DIR (outside repo)"
  echo "[dry-run] keytool=${KEYTOOL_BIN:-MISSING}"
  echo "[dry-run] gh_auth=$([[ $GH_OK -eq 1 ]] && echo OK || echo NOT_AUTHENTICATED)"
  if [[ -f "$KEYSTORE_PATH" && -f "$KEY_ENV_PATH" && $FORCE -eq 0 ]]; then
    echo "[dry-run] Would reuse existing keystore at $KEYSTORE_PATH"
  else
    echo "[dry-run] Would generate PKCS12 RSA-4096 keystore at $KEYSTORE_PATH"
  fi
  echo "[dry-run] Would upload secrets: ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD"
  exit 0
fi

if [[ -z "$KEYTOOL_BIN" ]]; then
  echo "Error: keytool not found. Install JDK (e.g. brew install openjdk) or Android Studio." >&2
  exit 1
fi
if ! command -v openssl >/dev/null 2>&1; then
  echo "Error: openssl not found." >&2
  exit 1
fi
if [[ $GH_OK -ne 1 ]]; then
  echo "Error: gh is missing or not authenticated. Run 'gh auth login' first." >&2
  exit 1
fi

mkdir -p "$ABS_SIGNING_DIR"
chmod 700 "$ABS_SIGNING_DIR"

if [[ -f "$KEYSTORE_PATH" && -f "$KEY_ENV_PATH" && $FORCE -eq 0 ]]; then
  echo "Reusing existing keystore at $KEYSTORE_PATH"
  # shellcheck disable=SC1090
  source "$KEY_ENV_PATH"
  if [[ "$ANDROID_KEY_PASSWORD" != "$ANDROID_KEYSTORE_PASSWORD" ]]; then
    # PKCS12 ignores a distinct -keypass and encrypts the private key with -storepass.
    ANDROID_KEY_PASSWORD="$ANDROID_KEYSTORE_PASSWORD"
    cat > "$KEY_ENV_PATH" <<EOF
ANDROID_KEY_ALIAS='$ANDROID_KEY_ALIAS'
ANDROID_KEYSTORE_PASSWORD='$ANDROID_KEYSTORE_PASSWORD'
ANDROID_KEY_PASSWORD='$ANDROID_KEY_PASSWORD'
EOF
    chmod 600 "$KEY_ENV_PATH"
    echo "Aligned ANDROID_KEY_PASSWORD with ANDROID_KEYSTORE_PASSWORD in $KEY_ENV_PATH"
  fi
else
  if [[ -f "$KEYSTORE_PATH" && $FORCE -eq 1 ]]; then
    rm -f "$KEYSTORE_PATH" "$KEY_ENV_PATH"
  fi
  # PKCS12 does not support separate store/key passwords; keytool ignores -keypass and uses -storepass.
  ANDROID_KEYSTORE_PASSWORD="$(openssl rand -hex 16)"
  ANDROID_KEY_PASSWORD="$ANDROID_KEYSTORE_PASSWORD"
  ANDROID_KEY_ALIAS="$KEY_ALIAS"

  kt_out=""
  if ! kt_out="$("$KEYTOOL_BIN" -genkeypair \
    -keystore "$KEYSTORE_PATH" \
    -storetype PKCS12 \
    -keyalg RSA \
    -keysize 4096 \
    -validity 10000 \
    -alias "$ANDROID_KEY_ALIAS" \
    -storepass "$ANDROID_KEYSTORE_PASSWORD" \
    -keypass "$ANDROID_KEY_PASSWORD" \
    -dname "CN=DSH Lite, OU=Community, O=VTC88, C=CN" 2>&1)"; then
    printf '%s\n' "$kt_out" >&2
    exit 1
  fi

  cat > "$KEY_ENV_PATH" <<EOF
ANDROID_KEY_ALIAS='$ANDROID_KEY_ALIAS'
ANDROID_KEYSTORE_PASSWORD='$ANDROID_KEYSTORE_PASSWORD'
ANDROID_KEY_PASSWORD='$ANDROID_KEY_PASSWORD'
EOF
  chmod 600 "$KEYSTORE_PATH" "$KEY_ENV_PATH"

  cat > "$README_PATH" <<EOF
DSH Lite Android Release Signing Backup
=======================================
Keep this directory backed up safely (password manager / encrypted drive).
DO NOT commit these files to any git repository.

Files:
  dsh-lite-release.jks  Release keystore (PKCS12, RSA 4096, alias: $ANDROID_KEY_ALIAS)
  key.env               Keystore and key passwords (mode 600)

If you lose this keystore, future APKs cannot upgrade existing installs in place.
EOF
  chmod 600 "$README_PATH"
  echo "Generated new release keystore at $KEYSTORE_PATH"
fi

if [[ "$ANDROID_KEY_PASSWORD" != "$ANDROID_KEYSTORE_PASSWORD" ]]; then
  echo "Error: ANDROID_KEY_PASSWORD must match ANDROID_KEYSTORE_PASSWORD for PKCS12 keystores." >&2
  exit 1
fi
if ! "$KEYTOOL_BIN" -list -keystore "$KEYSTORE_PATH" -storetype PKCS12 -alias "$ANDROID_KEY_ALIAS" -storepass "$ANDROID_KEYSTORE_PASSWORD" >/dev/null; then
  echo "Error: failed to open PKCS12 keystore $KEYSTORE_PATH with alias '$ANDROID_KEY_ALIAS'." >&2
  exit 1
fi

# Strip all newlines from base64 output across macOS and GNU coreutils.
base64 < "$KEYSTORE_PATH" | tr -d '\r\n' | gh secret set ANDROID_KEYSTORE_BASE64 --repo "$REPO"
printf '%s' "$ANDROID_KEYSTORE_PASSWORD" | gh secret set ANDROID_KEYSTORE_PASSWORD --repo "$REPO"
printf '%s' "$ANDROID_KEY_ALIAS" | gh secret set ANDROID_KEY_ALIAS --repo "$REPO"
printf '%s' "$ANDROID_KEY_PASSWORD" | gh secret set ANDROID_KEY_PASSWORD --repo "$REPO"

echo "Uploaded 4 signing secrets to $REPO."
echo "Back up $ABS_SIGNING_DIR to a safe offline location."
