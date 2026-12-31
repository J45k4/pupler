#!/usr/bin/env bash
# Shared by the installer, updater and cold backup tool.
set -euo pipefail

fail() { echo "$*" >&2; exit 1; }

# The browser worker overrides this hook. SSH installs and updates stay silent.
update_stage() { :; }

latest_release() {
	local url base="https://github.com/$REPOSITORY/releases"
	url=$(curl -fsSL --connect-timeout 5 --max-time 12 --proto '=https' --proto-redir '=https' \
		-o /dev/null -w '%{url_effective}' "$base/latest") || return 1
	[[ $url == "$base/tag/"* ]] || return 1
	printf '%s\n' "${url#"$base/tag/"}"
}

release_init() {
	umask 077
	[[ $(uname -sm) == 'Linux x86_64' ]] || fail "Releases require Linux x86-64."
	[[ $(id -u) != 0 ]] || fail "Run as the service user."
	for command in curl tar sha256sum systemctl flock; do command -v "$command" >/dev/null || fail "Missing $command"; done
	INSTALL_DIR="${PUPLER_INSTALL_DIR:-$HOME/.pupler}"
	[[ $INSTALL_DIR =~ ^/[a-zA-Z0-9_./-]+$ && $INSTALL_DIR != / ]] || fail "Use an absolute install path without spaces or shell characters."
	mkdir -p "$INSTALL_DIR"
	exec 9>"$INSTALL_DIR/.release.lock"
	flock -n 9 || fail "Another installation, update or backup is running."
	if [[ -f $INSTALL_DIR/.env ]]; then source "$INSTALL_DIR/.env"; fi
	SERVICE_NAME="${PUPLER_SERVICE_NAME:-pupler}"
	DATA_DIR="${PUPLER_DATA_DIR:-$INSTALL_DIR/data}"
	BACKUP_DIR="${PUPLER_BACKUP_DIR:-$DATA_DIR/backups}"
	BACKUP_KEEP="${PUPLER_BACKUP_KEEP:-14}"
	PORT="${PUPLER_PORT:-5995}"
	BIND_ADDRESS="${PUPLER_BIND_ADDRESS:-127.0.0.1}"
	REPOSITORY="${PUPLER_RELEASE_REPOSITORY:-J45k4/pupler}"
	[[ $SERVICE_NAME =~ ^[a-zA-Z0-9_-]+$ ]] || fail "Invalid service name."
	[[ $DATA_DIR =~ ^/[a-zA-Z0-9_./-]+$ && $BACKUP_DIR == /* ]] || fail "Use absolute data and backup paths."
	[[ $PORT =~ ^[1-9][0-9]{0,4}$ && $PORT -le 65535 ]] || fail "Invalid port."
	[[ $BIND_ADDRESS == localhost || $BIND_ADDRESS =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || fail "Use an IPv4 bind address."
	[[ $REPOSITORY =~ ^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$ ]] || fail "Invalid release repository."
	[[ $BACKUP_KEEP =~ ^(0|[1-9][0-9]{0,5})$ ]] || fail "Invalid PUPLER_BACKUP_KEEP."
	mkdir -p "$INSTALL_DIR/releases" "$DATA_DIR" "$BACKUP_DIR"
}

check_data() {
	local file="$DATA_DIR/pupler.flexdb"
	if [[ -L $file || ( -e $file && ( ! -f $file || ! -s $file ) ) ]]; then
		fail "Expected a non-empty regular database at $file."
	fi
	if [[ ! -s $file ]]; then
		[[ ! -e $DATA_DIR/pupler.db && ! -L $DATA_DIR/pupler.db ]] || fail "Stop the old service, back up your data and run DATA_PATH=$DATA_DIR ./run.sh migrate before installing."
		[[ ! -L $INSTALL_DIR/current ]] || fail "Installed database missing at $file. Restore it first."
	fi
	if systemctl --user is-active --quiet "$SERVICE_NAME"; then
		[[ -x $INSTALL_DIR/current/pupler-import ]] || fail "Stop the previous service before migration."
	fi
}

# FlexDB contains the uploaded files. A running server holds an exclusive lock.
snapshot_full_backup() {
	local staging="$1" server="$2" version_file="$3" trigger="$4" target_version="${5:-}"
	mkdir -p "$staging/data" "$staging/settings" || return 1
	"$server" --backup "$DATA_DIR/pupler.flexdb" "$staging/data/pupler.flexdb" || return 1
	cp "$INSTALL_DIR/.env" "$staging/settings/install.env" || return 1
	if [[ -f $INSTALL_DIR/server.env ]]; then cp "$INSTALL_DIR/server.env" "$staging/settings/server.env" || return 1; fi
	if [[ -f $version_file ]]; then cp "$version_file" "$staging/VERSION" || return 1; else printf 'unversioned\n' > "$staging/VERSION" || return 1; fi
	systemctl --user cat "$SERVICE_NAME" > "$staging/settings/pupler.service" || return 1
	cat > "$staging/manifest.txt" <<MANIFEST || return 1
created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
trigger=$trigger
version=$(cat "$staging/VERSION")
service_name=$SERVICE_NAME
data_dir=$DATA_DIR
install_dir=$INSTALL_DIR
target_version=$target_version
MANIFEST
}

prune_full_backups() {
	[[ $BACKUP_KEEP -gt 0 ]] || return 0
	local backups=() i
	mapfile -d '' -t backups < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'pupler-flexdb-*.tar.gz' -print0 | sort -z)
	for ((i=0; i<${#backups[@]}-BACKUP_KEEP; i++)); do rm -f -- "${backups[i]}"; done
}

fetch_release() {
	local asset=pupler-linux-x64.tar.gz base file entry digest checksum_file
	TAG="${PUPLER_RELEASE_VERSION:-latest}"
	DOWNLOAD=$(mktemp -d "$INSTALL_DIR/releases/.download-XXXXXX")
	trap 'rm -rf "$DOWNLOAD"' EXIT
	update_stage downloading 20
	if [[ -n ${PUPLER_RELEASE_ARCHIVE:-} ]]; then
		cp "$PUPLER_RELEASE_ARCHIVE" "$DOWNLOAD/$asset"
		cp "$PUPLER_RELEASE_ARCHIVE.sha256" "$DOWNLOAD/$asset.sha256"
	else
		if [[ $TAG == latest ]]; then TAG=$(latest_release) || fail "Could not check the latest release."; fi
		[[ $TAG =~ ^v[0-9][a-zA-Z0-9._-]*$ ]] || fail "Expected a release tag such as v1.0.0."
		base="https://github.com/$REPOSITORY/releases/download/$TAG"
		for file in "$asset" "$asset.sha256"; do
			curl -fsSL --retry 3 --connect-timeout 10 --max-time 120 --proto '=https' --proto-redir '=https' "$base/$file" -o "$DOWNLOAD/$file"
		done
	fi
	update_stage verifying 55
	read -r digest checksum_file < "$DOWNLOAD/$asset.sha256"
	[[ $digest =~ ^[a-fA-F0-9]{64}$ && $checksum_file == "$asset" ]] || fail "Invalid checksum file."
	printf '%s  %s\n' "$digest" "$DOWNLOAD/$asset" | sha256sum --check --status || fail "Release checksum mismatch."
	tar -tzf "$DOWNLOAD/$asset" > "$DOWNLOAD/entries"
	while IFS= read -r entry; do
		case "$entry" in
			./|./service/|./VERSION|./run.sh|./pupler-server|./pupler-cli|./pupler-import|./service/install.sh|./service/update.sh|./service/release.sh|./service/uninstall.sh|./service/README.md|./service/backup.sh) ;;
			*) fail "Incompatible release archive entry $entry. Use a native Flexscript release." ;;
		esac
	done < "$DOWNLOAD/entries"
	tar -tvzf "$DOWNLOAD/$asset" > "$DOWNLOAD/types"
	while IFS= read -r entry; do
		[[ $entry == -* || $entry == d* ]] || fail "Release archive contains a link or special file."
	done < "$DOWNLOAD/types"
	mkdir "$DOWNLOAD/release"
	tar -xzf "$DOWNLOAD/$asset" -C "$DOWNLOAD/release" --no-same-owner --no-same-permissions
	if [[ -n ${PUPLER_RELEASE_ARCHIVE:-} && $TAG == latest ]]; then TAG=$(cat "$DOWNLOAD/release/VERSION"); fi
	[[ $TAG =~ ^(v[0-9]|local-)[a-zA-Z0-9._-]*$ && $(cat "$DOWNLOAD/release/VERSION") == "$TAG" ]] || fail "Invalid release version or tag mismatch."
	for file in run.sh pupler-server pupler-cli pupler-import service/{install,update,release,uninstall,backup}.sh; do
		[[ -f $DOWNLOAD/release/$file ]] || fail "Missing release file $file."
		chmod 0755 "$DOWNLOAD/release/$file"
	done
	"$DOWNLOAD/release/run.sh" cli --help >/dev/null
	"$DOWNLOAD/release/run.sh" serve --help >/dev/null
	RELEASE_DIR="$INSTALL_DIR/releases/$TAG-$(date +%s)-$$"
	mv "$DOWNLOAD/release" "$RELEASE_DIR"
}

activate_release() {
	local was_running=0 staging archive server health_host
	staging=$(mktemp -d "$DOWNLOAD/backup-XXXXXX")
	update_stage backing_up 70
	if systemctl --user is-active --quiet "$SERVICE_NAME"; then
		was_running=1
		systemctl --user stop "$SERVICE_NAME"
	fi
	if [[ -s $DATA_DIR/pupler.flexdb ]]; then
		archive="$BACKUP_DIR/pupler-flexdb-$(date -u +%Y%m%dT%H%M%SZ)-before-$TAG-${staging##*-}.tar.gz"
		server="$RELEASE_DIR/pupler-server"
		if [[ -x $INSTALL_DIR/current/pupler-import ]]; then server="$INSTALL_DIR/current/pupler-server"; fi
		if ! snapshot_full_backup "$staging" "$server" "$INSTALL_DIR/current/VERSION" auto "$TAG" ||
			! tar -czf "$archive.tmp" -C "$staging" . || ! tar -tzf "$archive.tmp" >/dev/null || ! mv "$archive.tmp" "$archive"; then
			rm -f "$archive.tmp"
			if [[ $was_running == 1 ]]; then systemctl --user start "$SERVICE_NAME"; fi
			fail "Backup failed. Previous release retained."
		fi
		echo "Saved $archive"
	fi
	# A progress write must never leave the old service stopped.
	update_stage restarting 90 || echo "Could not report restart progress." >&2
	if ! ln -s "$RELEASE_DIR" "$INSTALL_DIR/.current-$$" ||
		! mv -Tf "$INSTALL_DIR/.current-$$" "$INSTALL_DIR/current"; then
		if [[ $was_running == 1 ]]; then systemctl --user start "$SERVICE_NAME"; fi
		fail "Could not switch releases. Previous release retained."
	fi
	if [[ ${START:-1} == 0 ]]; then
		echo "Installed Pupler $TAG. Service remains stopped."
		prune_full_backups
		return
	fi
	systemctl --user start "$SERVICE_NAME"
	health_host="$BIND_ADDRESS"
	[[ $health_host != 0.0.0.0 && $health_host != localhost ]] || health_host=127.0.0.1
	for _ in {1..30}; do
		if systemctl --user is-active --quiet "$SERVICE_NAME" && curl --noproxy '*' -fs --max-time 2 -H "Host: 127.0.0.1:$PORT" "http://$health_host:$PORT/health" | grep -qx ok; then
			echo "Pupler $TAG is running with data in $DATA_DIR."
			prune_full_backups
			return
		fi
		sleep 1
	done
	fail "Health check failed. Inspect journalctl --user -u $SERVICE_NAME. Previous releases and backups are retained."
}
