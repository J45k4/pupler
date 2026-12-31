#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/release.sh"
START=1

# Only the deployment configuration selects the repository. Never let an
# archive override or a version pin from the user manager affect a web update.
stable_tag() {
	[[ $1 =~ ^v(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$ ]]
}

check_web_service() {
	local port=${PORT:-}
	release_init
	[[ ${DATA_PATH:-} == "$DATA_DIR" && $port == "$PORT" &&
		$(systemctl --user show --property=MainPID --value "$SERVICE_NAME") == "$PPID" ]] ||
		fail "The running server does not match the installed user service."
}

update_release() {
	release_init
	[[ -L $INSTALL_DIR/current && -x $INSTALL_DIR/current/pupler-import ]] || fail "Run service/install.sh to install the native release first."
	check_data
	if [[ -n ${WEB_TAG:-} ]]; then
		local installed
		installed=$(cat "$INSTALL_DIR/current/VERSION")
		stable_tag "$installed" && [[ $installed != "$WEB_TAG" && $(printf '%s\n' "$installed" "$WEB_TAG" | sort -V | head -1) == "$installed" ]] ||
			fail "Web updates require a newer stable release."
		[[ $(latest_release) == "$WEB_TAG" ]] || fail "The latest release changed. Check for updates again."
		unset PUPLER_RELEASE_ARCHIVE
		PUPLER_RELEASE_VERSION=$WEB_TAG
	fi
	fetch_release
	if [[ $(cat "$INSTALL_DIR/current/VERSION") == "$TAG" ]]; then
		rm -rf "$RELEASE_DIR"
		echo "Pupler $TAG is already installed."
		return
	fi
	activate_release
}

WEB_TAG=
case "${1:-}" in
	--web-check)
		check_web_service
		latest=$(latest_release) || fail "Could not check the latest release."
		stable_tag "$latest" || fail "Invalid release version."
		printf '%s\n' "$latest"
		exit 0 ;;
	--web-start|--web-apply)
		[[ $# == 2 && ${PUPLER_INSTALL_DIR:-} =~ ^/[a-zA-Z0-9_./-]+$ && $PUPLER_INSTALL_DIR != / ]] &&
			stable_tag "$2" || fail "Invalid update request."
		umask 077
		WEB_TAG=$2
		update_stage() {
			local tmp
			tmp=$(mktemp "$PUPLER_INSTALL_DIR/.update-XXXXXXXX") || return 1
			if ! printf '{"phase":"%s","progress":%d,"tag":"%s","time":%d}\n' "$1" "$2" "$WEB_TAG" "$(date +%s)" > "$tmp" ||
				! mv -fT "$tmp" "$PUPLER_INSTALL_DIR/web-update.json"; then
				rm -f "$tmp"
				return 1
			fi
		}
		if [[ $1 == --web-start ]]; then
			exec > "$PUPLER_INSTALL_DIR/update.log" 2>&1
			# Drop the preflight lock before the independent unit acquires it.
			(check_web_service)
			trap 'update_stage failed 0' EXIT
			update_stage starting 5
			# A separate unit survives systemctl stopping the HTTP process.
			systemd-run --user --quiet --collect --service-type=exec \
				--setenv="PUPLER_INSTALL_DIR=$PUPLER_INSTALL_DIR" \
				/usr/bin/bash "$SCRIPT_DIR/update.sh" --web-apply "$WEB_TAG"
		else
			# Keep our failure trap outside fetch_release's download cleanup.
			trap 'update_stage failed 0' EXIT
			(update_release) > "$PUPLER_INSTALL_DIR/update.log" 2>&1
			update_stage complete 100
		fi
		trap - EXIT
		exit 0 ;;
esac
if [[ $# == 1 && $1 == --no-start ]]; then START=0; elif [[ $# != 0 ]]; then fail "Usage: update.sh [--no-start]"; fi
update_release
