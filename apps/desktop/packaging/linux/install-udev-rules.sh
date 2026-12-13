#!/usr/bin/env bash
# Install the HoloDisc optical drive udev rule for AppImage and source builds.
# .deb / .rpm packages already ship /usr/lib/udev/rules.d/70-holodisc-optical.rules.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RULES_NAME="70-holodisc-optical.rules"
RULES_SRC="$HERE/$RULES_NAME"
RULES_DST="/etc/udev/rules.d/$RULES_NAME"
# Older installs used 99-holodisc-optical.rules. That name runs after systemd's
# 71-seat.rules / 73-seat-late.rules, so its "uaccess" tag never took effect.
STALE_RULES_DST="/etc/udev/rules.d/99-holodisc-optical.rules"

# The user who should get drive access, also when the script runs under sudo.
TARGET_USER="${SUDO_USER:-${USER:-$(id -un)}}"

as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    sudo "$@"
  fi
}

if [ ! -f "$RULES_SRC" ]; then
  echo "Missing udev rules file: $RULES_SRC" >&2
  exit 1
fi

if ! getent group cdrom >/dev/null 2>&1; then
  echo "Creating system group 'cdrom'..."
  as_root groupadd --system cdrom
fi

echo "Installing HoloDisc optical drive udev rules to $RULES_DST..."
as_root install -m 0644 "$RULES_SRC" "$RULES_DST"

if [ -e "$STALE_RULES_DST" ]; then
  echo "Removing stale udev rules file $STALE_RULES_DST..."
  as_root rm -f "$STALE_RULES_DST"
fi

# `set -e` ignores a failure on the left of `&&`, so report it explicitly.
if ! { as_root udevadm control --reload-rules && as_root udevadm trigger --subsystem-match=block --subsystem-match=scsi_generic; }; then
  echo "Warning: udevadm could not reload the rules. Reboot (or re-plug the drive) to apply them." >&2
fi

if [ "$TARGET_USER" = "root" ]; then
  echo "Done. Re-plug your USB Blu-ray / DVD writer if it was already connected."
  exit 0
fi

user_groups=" $(id -nG "$TARGET_USER") "
if [[ "$user_groups" != *" cdrom "* ]]; then
  echo "Adding $TARGET_USER to the 'cdrom' group..."
  as_root usermod -aG cdrom "$TARGET_USER"
  echo "Done. Log out and back in (or re-plug your USB Blu-ray / DVD writer) so the new group membership and permissions take effect."
else
  echo "Done. Re-plug your USB Blu-ray / DVD writer if it was already connected, or log out and back in."
fi
