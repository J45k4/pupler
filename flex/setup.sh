#!/bin/sh
# Bootstrap only ./flexscript. Never upgrade the user's installed compiler.
set -eu
cd "$(dirname "$0")/.."
sdk="$PWD/flexscript"
revision=$(cat flexscript.lock)
case "${1:-}" in
	""|--upgrade-seed) ;;
	*) echo "Usage: flex/setup.sh [--upgrade-seed]" >&2; exit 1 ;;
esac
if [ ! -e "$sdk" ]; then
	git clone --no-checkout "${FLEXSCRIPT_REPOSITORY:-https://github.com/J45k4/flexscript.git}" "$sdk"
	git -C "$sdk" checkout --detach "$revision"
fi
if [ ! -d "$sdk/.git" ] && [ ! -f "$sdk/.git" ]; then
	echo "Expected a Flexscript Git checkout in $sdk" >&2
	exit 1
fi
if [ "$(git -C "$sdk" rev-parse HEAD)" != "$revision" ]; then
	echo "Using existing Flexscript checkout (different from $revision)" >&2
fi
mkdir -p "$sdk/build"
seed=${FLEXSCRIPT_COMPILER:-"$sdk/build/flexscript"}
if [ ! -x "$seed" ]; then seed=$(command -v flexscript || command -v flex || true); fi
if [ ! -x "$seed" ]; then
	echo "A Flexscript seed compiler is required. Set FLEXSCRIPT_COMPILER to its path." >&2
	exit 1
fi
work=$(mktemp -d "$sdk/build/pupler-bootstrap.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp "$seed" "$work/flexscript"
cd "$sdk"
export FLEXSCRIPT_LIB="$sdk/libs"
if [ "${1:-}" = --upgrade-seed ]; then "$work/flexscript" upgrade; fi
if ! "$work/flexscript" compiler/main.flex -o "$work/stage1"; then
	echo "For an older seed compiler, try ./flex/setup.sh --upgrade-seed" >&2
	exit 1
fi
"$work/stage1" compiler/main.flex -o "$work/stage2"
"$work/stage2" compiler/main.flex -o "$work/stage3"
cmp "$work/stage2" "$work/stage3"
mv "$work/stage3" build/flexscript
build/flexscript --version
