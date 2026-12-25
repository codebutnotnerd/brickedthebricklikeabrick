#!/usr/bin/env bash
# Helpers for safely tearing down recursive bind mounts used by the image chroot.

# Return success if the mountpoint or any child mount is still attached in the
# current mount namespace. The builder's mktemp path contains no whitespace.
mount_tree_is_mounted() {
  local root="${1%/}"
  findmnt -rn -o TARGET 2>/dev/null | awk -v root="$root" '
    $0 == root || index($0, root "/") == 1 { found = 1 }
    END { exit(found ? 0 : 1) }
  '
}

# Try a normal recursive unmount first. A package hook or a process spawned in
# the chroot can briefly retain a /dev or /sys reference, so retry before an
# optional lazy recursive detach. Callers must explicitly opt in to lazy detach;
# the actual root filesystem mount is always unmounted normally.
umount_tree() {
  local root="$1" allow_lazy="${2:-no}" attempt
  if ! mount_tree_is_mounted "$root"; then
    return 0
  fi

  for attempt in 1 2 3; do
    umount -R "$root" 2>/dev/null || true
    if ! mount_tree_is_mounted "$root"; then
      return 0
    fi
    sync || true
    sleep "$attempt"
  done

  if [[ "$allow_lazy" == yes ]]; then
    echo "[!] Mount tree is still busy: $root; trying lazy recursive detach." >&2
    umount -R -l "$root" 2>/dev/null || true
    for attempt in 1 2 3 4 5; do
      if ! mount_tree_is_mounted "$root"; then
        echo "[+] Detached mount tree: $root" >&2
        return 0
      fi
      sleep 1
    done
  fi

  echo "[-] Could not detach mount tree: $root" >&2
  findmnt -R "$root" >&2 || true
  return 1
}

# Run a chroot command in private mount and PID namespaces. When its namespace
# init exits, Linux terminates remaining children (including detached gpg-agent
# processes started by pacman-key), releasing references to host-side bind mounts.
run_isolated_chroot() {
  local root="$1"
  shift
  [[ -d "$root/proc" ]] || {
    echo "[-] Missing chroot proc mountpoint: $root/proc" >&2
    return 1
  }
  unshare --mount --pid --fork --kill-child --mount-proc="$root/proc" -- \
    chroot "$root" "$@"
}
