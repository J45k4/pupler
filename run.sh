#!/bin/sh
# The same entry point works in a checkout, an extracted release and Docker.
set -eu
umask 077
app=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)
if [ -f "$app/flex/build.sh" ]; then
	if [ ! -x "$app/flexscript/build/flexscript" ] && [ -z "${FLEXSCRIPT_COMPILER:-}" ]; then
		"$app/flex/setup.sh" >&2
	fi
	"$app/flex/build.sh" build >&2
	bin=$app/dist
else
	bin=$app
fi
if [ -z "${PUPLER_VERSION:-}" ] && [ -f "$app/VERSION" ]; then
	PUPLER_VERSION=$(cat "$app/VERSION")
	export PUPLER_VERSION
fi
unset PUPLER_UPDATE_SERVICE
case "${1:-}" in
	cli) shift; exec "$bin/pupler-cli" "$@" ;;
	import) shift; exec "$bin/pupler-import" "$@" ;;
	backup) shift; exec "$bin/pupler-server" --backup "$@" ;;
	migrate) shift; exec "$bin/pupler-import" --migrate "$@" ;;
	serve)
		shift
		# The installed user unit starts current/run.sh, including on v0.2.0.
		# An extracted archive, checkout or container has no service to update.
		if [ "$#" = 0 ] && [ -n "${INVOCATION_ID:-}" ] && [ "${SYSTEMD_EXEC_PID:-$$}" = "$$" ] &&
			[ "${app##*/}" = current ] && [ -L "$app" ] &&
			[ -f "${app%/*}/.env" ] && [ -x "$app/service/update.sh" ] &&
			[ "${PUPLER_WEB_UPDATES:-1}" != 0 ] && command -v systemd-run >/dev/null 2>&1; then
			export PUPLER_INSTALL_DIR="${app%/*}"
			export PUPLER_UPDATE_SERVICE=1
		fi ;;
esac
exec "$bin/pupler-server" "$@"
