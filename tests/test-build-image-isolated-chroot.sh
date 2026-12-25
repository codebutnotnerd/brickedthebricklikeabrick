#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
MOCK_BIN="$TMP/bin"
ROOTFS="$TMP/rootfs"
CAPTURE="$TMP/unshare-args"
mkdir -p "$MOCK_BIN" "$ROOTFS/proc"
cat > "$MOCK_BIN/unshare" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$UNSHARE_CAPTURE"
MOCK
chmod +x "$MOCK_BIN/unshare"
export UNSHARE_CAPTURE="$CAPTURE"
export PATH="$MOCK_BIN:$PATH"
source "$ROOT/scripts/lib-mount-cleanup.sh"
run_isolated_chroot "$ROOTFS" /usr/bin/env -i PATH=/usr/bin /bin/bash -euc true
mapfile -t args < "$CAPTURE"
expected=(--mount --pid --fork --kill-child "--mount-proc=$ROOTFS/proc" -- chroot "$ROOTFS" /usr/bin/env -i PATH=/usr/bin /bin/bash -euc true)
[[ "${#args[@]}" -eq "${#expected[@]}" ]] || { echo "[-] Wrong unshare argument count" >&2; exit 1; }
for i in "${!expected[@]}"; do
  [[ "${args[$i]}" == "${expected[$i]}" ]] || { echo "[-] Argument $i mismatch" >&2; exit 1; }
done
echo "[+] Isolated chroot uses private mount/PID namespaces and kill-child"
