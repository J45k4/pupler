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
	migrate) shift; exec "$bin/pupler-import" --migrate "$@" ;;
	serve) shift ;;
esac
exec "$bin/pupler-server" "$@"
