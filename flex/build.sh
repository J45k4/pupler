#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sdk="$PWD/flexscript"
if [ ! -f "$sdk/libs/db/flexdb.flex" ]; then
	echo 'Missing ./flexscript checkout. Run ./flex/setup.sh.' >&2
	exit 1
fi
if [ ! -f "$sdk/libs/mcp.flex" ] || [ ! -f "$sdk/libs/monolith/requests.flex" ] || [ ! -f "$sdk/libs/monolith/permissions.flex" ] || [ ! -f "$sdk/libs/monolith/sync-flexdb.flex" ]; then
	echo 'The local Flexscript checkout needs the web service libraries. See docs/flexscript.md under Toolchain.' >&2
	exit 1
fi
case ${1:-build} in
	verify|verify-models|test)
		if [ ! -f "$sdk/scripts/verify-models.sh" ] || [ ! -f "$sdk/scripts/verify-sync-models.sh" ]; then
			echo 'The local Flexscript checkout needs native model verification. See docs/flexscript.md under Toolchain.' >&2
			exit 1
		fi ;;
esac
export FLEXSCRIPT_LIB="$sdk/libs"
compiler=${FLEXSCRIPT_COMPILER:-"$sdk/build/flexscript"}
if [ ! -x "$compiler" ]; then echo "Missing local compiler. Run ./flex/setup.sh." >&2; exit 1; fi
mkdir -p dist
# Encode binary and text assets alike. Keep the generated Flexscript module
# inside the private build directory and resolve all imports against the SDK.
embed_assets() {
	printf '%s\n' 'import "../../flex/server.flex";' 'fn pupler_resource(path, type) {'
	for asset in flexscript/libs/monolith/sync*.js flex/web/style.css flex/web/*.js flex/web/offline.html src/web/favicon.png flex/mcp/tools.json; do
		test -s "$asset"
		printf '\tif m_eq(path, "%s") {\n\t\tlet data = "' "$asset"
		base64 -w0 "$asset" > "$work/encoded"
		tr '/+' '_-' < "$work/encoded" | tr -d '='
		printf '%s\n' '";' '		return mono_resource_bytes(enc_base64url_decode(data), enc_base64url_size(data), type);' '	}'
	done
	printf '%s\n' '	return 0;' '}'
}
build_native() (
	work=$(mktemp -d dist/.pupler-build.XXXXXX)
	trap 'rm -f "$work/binary" "$work/server.flex" "$work/encoded"; rmdir "$work"' EXIT
	source=$1
	if [ "$source" = pupler.flex ]; then
		embed_assets > "$work/server.flex"
		source="$work/server.flex"
	fi
	"$compiler" "$source" -o "$work/binary"
	mv "$work/binary" "$2"
)
build_all() {
	build_native pupler.flex dist/pupler-flex
	build_native flex/import.flex dist/pupler-import
	build_native flex/cli.flex dist/pupler-cli-flex
}
case ${1:-build} in
	build) build_all ;;
	verify) exec sh flex/proofs/check.sh "$compiler" ;;
	verify-models)
		if [ "$#" -gt 2 ]; then echo 'Choose one model verification mode.' >&2; exit 1; fi
		case ${2:-} in
			"") ;;
			--native-only) export FLEXSCRIPT_MODELS_NATIVE_ONLY=1 ;;
			--z3) export Z3="${Z3:-z3}" FLEXSCRIPT_MODELS_NATIVE_ONLY=0 ;;
			*) echo 'Usage: flex/build.sh verify-models [--native-only|--z3]' >&2; exit 1 ;;
		esac
		sh flexscript/scripts/verify-sync-models.sh "$compiler"
		exec sh flex/proofs/check-models.sh "$compiler" ;;
	run) shift; build_native pupler.flex dist/pupler-flex; exec dist/pupler-flex "$@" ;;
	backup) shift; build_native pupler.flex dist/pupler-flex; exec dist/pupler-flex --backup "$@" ;;
	cli) shift; build_native flex/cli.flex dist/pupler-cli-flex; exec dist/pupler-cli-flex "$@" ;;
	import) shift; build_native flex/import.flex dist/pupler-import; exec dist/pupler-import "$@" ;;
	test)
		sh flex/proofs/check.sh "$compiler"
		build_all
		bun test ./flexscript/tests/web-services/sync.test.js
		bun test ./flex/tests/api.ts
		# Reuse HTTP-only contracts. Browser and SQLite-specific checks stay
		# with the existing Bun app. The native suite covers embedded images.
		export PUPLER_TEST_SERVER=flex
		bun test ./flex/tests/permissions.ts ./flex/tests/mcp-products-todos.ts ./flex/tests/mcp-time.ts
		bun test ./test/api.test.ts ./test/mcp.test.ts
		PUPLER_TEST_CLI=flex bun test \
			./test/cli.test.ts ./test/e2e.test.ts ./test/tracks.test.ts \
			./test/locations.test.ts ./test/punisher.test.ts \
			-t '^(?!.*(?:serves the|PUBLIC_ORIGIN rejects|uploads and fetches)).*'
		bun test ./test/passkeys.test.ts ./test/api-keys.test.ts \
			-t '^(toolbar |admins create|passkey login rejects|users with a password|signed-in users add)'
		exec bun test ./test/cli.test.ts ;;
	*) echo 'Usage: flex/build.sh [build|verify|verify-models|test|run [PORT [FILE]]|backup SOURCE NEW|cli ARGS...|import SQLITE FILE [FILES]]' >&2; exit 1 ;;
esac
