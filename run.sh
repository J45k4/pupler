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
case "${1:-}" in
	cli) shift; exec "$bin/pupler-cli" "$@" ;;
	import) shift; exec "$bin/pupler-import" "$@" ;;
	backup) shift; exec "$bin/pupler-server" --backup "$@" ;;
	migrate)
		[ "$#" -eq 1 ] || { echo 'Usage: DATA_PATH=/path/to/data ./run.sh migrate' >&2; exit 1; }
		[ -z "${DB_PATH+x}" ] || { echo 'Unset DB_PATH and set DATA_PATH to the source directory.' >&2; exit 1; }
		data=${DATA_PATH:-$PWD}
		[ -f "$data/pupler.db" ] && [ -s "$data/pupler.db" ] && [ ! -L "$data/pupler.db" ] || { echo 'Expected a regular pupler.db in DATA_PATH.' >&2; exit 1; }
		[ ! -e "$data/pupler.flexdb" ] && [ ! -L "$data/pupler.flexdb" ] || { echo 'Refusing to overwrite pupler.flexdb.' >&2; exit 1; }
		exec "$bin/pupler-import" "$data/pupler.db" "$data/pupler.flexdb" "$data/files" ;;
	serve) shift ;;
esac
exec "$bin/pupler-server" "$@"
