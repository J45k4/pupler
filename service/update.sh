#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/release.sh"
START=1
if [[ $# == 1 && $1 == --no-start ]]; then START=0; elif [[ $# != 0 ]]; then fail "Usage: update.sh [--no-start]"; fi
release_init
[[ -L $INSTALL_DIR/current && -x $INSTALL_DIR/current/pupler-import ]] || fail "Run service/install.sh to install the native release first."
check_data
fetch_release
if [[ $(cat "$INSTALL_DIR/current/VERSION") == "$TAG" ]]; then
	rm -rf "$RELEASE_DIR"
	echo "Pupler $TAG is already installed."
	exit 0
fi
activate_release
