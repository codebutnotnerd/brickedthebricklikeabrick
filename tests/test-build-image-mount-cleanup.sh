#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$ROOT/scripts/lib-mount-cleanup.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
MOCK_BIN="$TMP/bin"
mkdir -p "$MOCK_BIN"
export MOCK_MOUNTPOINT="$TMP/target/dev"
export MOCK_STATE="$TMP/mounted"
export MOCK_CALLS="$TMP/umount-calls"
mkdir -p "$MOCK_MOUNTPOINT"

cat > "$MOCK_BIN/findmnt" <<'EOF_FINDMNT'
#!/usr/bin/env bash
if [[ "${1:-}" == "-R" ]]; then
  [[ -f "$MOCK_STATE" ]] && printf '%s\n' "$MOCK_MOUNTPOINT"
  exit 0
fi
if [[ -f "$MOCK_STATE" ]]; then
  printf '%s\n' "$MOCK_MOUNTPOINT"
fi
EOF_FINDMNT

cat > "$MOCK_BIN/umount" <<'EOF_UMOUNT'
#!/usr/bin/env bash
count=0
[[ -f "$MOCK_CALLS" ]] && count="$(cat "$MOCK_CALLS")"
count=$((count + 1))
printf '%s' "$count" > "$MOCK_CALLS"
case "${MOCK_MODE:-retry}" in
  retry)
    if (( count >= 2 )); then rm -f "$MOCK_STATE"; exit 0; fi
    exit 32
    ;;
  lazy)
    for arg in "$@"; do
      if [[ "$arg" == "-l" ]]; then rm -f "$MOCK_STATE"; exit 0; fi
    done
    exit 32
    ;;
  fail)
    exit 32
    ;;
esac
EOF_UMOUNT

cat > "$MOCK_BIN/sync" <<'EOF_SYNC'
#!/usr/bin/env bash
exit 0
EOF_SYNC
cat > "$MOCK_BIN/sleep" <<'EOF_SLEEP'
#!/usr/bin/env bash
exit 0
EOF_SLEEP
chmod +x "$MOCK_BIN"/*
export PATH="$MOCK_BIN:$PATH"
source "$HELPER"

reset_case() {
  printf '%s\n' mounted > "$MOCK_STATE"
  : > "$MOCK_CALLS"
}

reset_case
export MOCK_MODE=retry
umount_tree "$MOCK_MOUNTPOINT"
[[ ! -f "$MOCK_STATE" ]]
[[ "$(cat "$MOCK_CALLS")" == 2 ]]
echo "[+] normal retry path passed"

reset_case
export MOCK_MODE=lazy
umount_tree "$MOCK_MOUNTPOINT" yes
[[ ! -f "$MOCK_STATE" ]]
[[ "$(cat "$MOCK_CALLS")" == 4 ]]
echo "[+] opted-in lazy fallback path passed"

reset_case
export MOCK_MODE=fail
if umount_tree "$MOCK_MOUNTPOINT"; then
  echo "[-] busy root mount unexpectedly succeeded" >&2
  exit 1
fi
[[ -f "$MOCK_STATE" ]]
[[ "$(cat "$MOCK_CALLS")" == 3 ]]
echo "[+] root mount refuses lazy fallback and reports busy state"

rm -f "$MOCK_STATE"
: > "$MOCK_CALLS"
umount_tree "$MOCK_MOUNTPOINT"
[[ ! -s "$MOCK_CALLS" ]]
echo "[+] already-unmounted path is idempotent"
