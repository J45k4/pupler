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
	for asset in flexscript/libs/monolith/sync*.js flex/web/style.css flex/web/*.js flex/web/offline.html flex/web/favicon.png flex/mcp/tools.json; do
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
	build_native pupler.flex dist/pupler-server
	build_native flex/import.flex dist/pupler-import
	build_native flex/cli.flex dist/pupler-cli
}
case ${1:-build} in
	build) build_all ;;
	converter) build_native flex/import.flex dist/pupler-import ;;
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
	run) shift; build_native pupler.flex dist/pupler-server; exec dist/pupler-server "$@" ;;
	backup) shift; build_native pupler.flex dist/pupler-server; exec dist/pupler-server --backup "$@" ;;
	cli) shift; build_native flex/cli.flex dist/pupler-cli; exec dist/pupler-cli "$@" ;;
	import) shift; build_native flex/import.flex dist/pupler-import; exec dist/pupler-import "$@" ;;
	test|test-integration|test-mcp-sdk)
		mode=$1
		shift
		if [ "$mode" = test ]; then sh flex/proofs/check.sh "$compiler"; fi
		if [ "$mode" = test-mcp-sdk ]; then
			if ! command -v node >/dev/null || [ ! -f test/mcp-sdk/node_modules/@modelcontextprotocol/sdk/package.json ]; then
				echo 'For the optional MCP client install Node 24+ and run npm ci --ignore-scripts --prefix test/mcp-sdk.' >&2
				exit 1
			fi
			build_all
			build_native test/mcp-sdk/main.flex dist/pupler-sdk-tests
			exec dist/pupler-sdk-tests "$@"
		fi
		build_all
		build_native flex/tests/age-oauth.flex dist/pupler-age-oauth
		build_native test/main.flex dist/pupler-tests
		exec dist/pupler-tests "$@" ;;
	smoke)
		shift
		build_native scripts/smoke-release.flex dist/pupler-smoke
		exec dist/pupler-smoke "$@" ;;
	*) echo 'Usage: flex/build.sh [build|converter|verify|verify-models|test|test-integration|test-mcp-sdk|smoke|run [PORT [FILE]]|backup SOURCE NEW|cli ARGS...|import SQLITE [NEW.flexdb [FILES]]]' >&2; exit 1 ;;
esac
