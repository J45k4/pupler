#!/usr/bin/env bash
# Compose backup. Restart only a container that was running when we started.
set -euo pipefail
umask 077
cd "${PUPLER_INSTALL_DIR:-$(dirname "$0")}"
backup_dir=${PUPLER_BACKUP_DIR:-$PWD/backups}
keep=${PUPLER_BACKUP_KEEP:-14}
[[ $backup_dir == /* && $keep =~ ^(0|[1-9][0-9]{0,5})$ ]] || { echo "Invalid backup path or retention." >&2; exit 1; }
mkdir -p "$backup_dir"
exec 9>"$backup_dir/.pupler-backup.lock"
flock -n 9 || { echo "Another backup is running." >&2; exit 1; }
stage=$(mktemp -d "$backup_dir/.pupler-XXXXXXXX")
archive="$backup_dir/pupler-flexdb-$(date -u +%Y%m%dT%H%M%SZ)-${stage##*-}.tar.gz"
restart=0
cleanup() {
	local status=$?
	if [[ $restart == 1 ]]; then docker compose start pupler || status=1; fi
	rm -rf "$stage"
	rm -f "$archive.tmp"
	exit "$status"
}
trap cleanup EXIT
mkdir -p "$stage/data" "$stage/settings"
cp compose.yaml "$stage/settings/"
if [[ -f .env ]]; then cp .env "$stage/settings/compose.env"; fi
running=$(docker compose ps -q --status running pupler)
if [[ -n $running ]]; then
	restart=1
	docker compose stop pupler
fi
# Stream one checked file so host and container UIDs can differ, including
# rootless Docker. Both ends check the tar stream for a complete transfer.
docker compose run --rm --no-deps -T --entrypoint /bin/sh pupler -ec '
	umask 077
	work=$(mktemp -d /data/.pupler-backup-XXXXXXXX)
	trap '\''rm -rf "$work"'\'' EXIT
	/app/run.sh backup /data/pupler.flexdb "$work/pupler.flexdb" >&2
	tar -cf - -C "$work" pupler.flexdb
' | tar --no-same-owner -xf - -C "$stage/data" pupler.flexdb
if [[ $restart == 1 ]]; then docker compose start pupler; restart=0; fi
[[ -s $stage/data/pupler.flexdb ]]
tar -czf "$archive.tmp" -C "$stage" .
tar -tzf "$archive.tmp" >/dev/null
mv "$archive.tmp" "$archive"
if [[ $keep -gt 0 ]]; then
	mapfile -d '' -t backups < <(find "$backup_dir" -maxdepth 1 -type f -name 'pupler-flexdb-*.tar.gz' -print0 | sort -z)
	for ((i=0; i<${#backups[@]}-keep; i++)); do rm -f -- "${backups[i]}"; done
fi
echo "Saved $archive"
