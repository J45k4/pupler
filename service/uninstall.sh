#!/usr/bin/env bash
#
# Remove a user-service Pupler install. No root required.
# Data is kept by default; pass --purge to delete it too.
#
#   ./service/uninstall.sh
#   ./service/uninstall.sh --purge

set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
	echo "Run the user uninstaller as your own user, not root." >&2
	exit 1
fi

PURGE=0
for arg in "$@"; do
	case "$arg" in
		--purge) PURGE=1 ;;
		*) echo "Unknown argument: $arg (only --purge)" >&2 && exit 1 ;;
	esac
done

INSTALL_DIR="${PUPLER_INSTALL_DIR:-$HOME/.pupler}"
if [[ ! -f $INSTALL_DIR/.env || ! -L $INSTALL_DIR/current || ! -x $INSTALL_DIR/current/pupler-import ]]; then
	echo "No native Pupler installation in $INSTALL_DIR." >&2
	exit 1
fi
source "$INSTALL_DIR/.env"
SERVICE_NAME="${PUPLER_SERVICE_NAME:-pupler}"
[[ $SERVICE_NAME =~ ^[a-zA-Z0-9_-]+$ && $PUPLER_INSTALL_DIR == "$INSTALL_DIR" && $INSTALL_DIR == /* && $INSTALL_DIR != / && $INSTALL_DIR != "$HOME" ]] || exit 1
UNIT_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/${SERVICE_NAME}.service"
exec 9>"$INSTALL_DIR/.release.lock"
flock -n 9 || { echo "Another Pupler operation is running." >&2; exit 1; }
if [[ -f $UNIT_FILE ]]; then
	grep -Fxq "ExecStart=$INSTALL_DIR/current/run.sh serve" "$UNIT_FILE" || { echo "Unit belongs to a different installation." >&2; exit 1; }
	systemctl --user disable --now "$SERVICE_NAME"
	rm -f "$UNIT_FILE"
	systemctl --user daemon-reload
fi

if [ "$PURGE" -eq 1 ]; then
	rm -rf "$INSTALL_DIR"
	echo "Removed $INSTALL_DIR including data."
else
	echo "Kept data in $INSTALL_DIR (re-run with --purge to delete it)."
fi

echo "Pupler user service removed."
