#!/bin/sh
# Build the pinned checkout locally. Never update a system compiler.
set -eu
cd "$(dirname "$0")/.."
sdk="$PWD/flexscript"
revision=$(cat flexscript.lock)
case "${1:-}" in
	""|--upgrade-seed|--download-seed) ;;
	*) echo "Usage: flex/setup.sh [--download-seed|--upgrade-seed]" >&2; exit 1 ;;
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
work=$(mktemp -d "$sdk/build/pupler-bootstrap.XXXXXX")
trap 'rm -rf "$work"' EXIT
seed=${FLEXSCRIPT_COMPILER:-"$sdk/build/flexscript"}
if [ "${1:-}" = --upgrade-seed ] && [ ! -x "$seed" ]; then
	seed=$(command -v flexscript || command -v flex || true)
fi
if [ "${1:-}" = --download-seed ] || { [ ! -x "$seed" ] && [ -z "${FLEXSCRIPT_COMPILER:-}" ]; }; then
	url=https://github.com/J45k4/flexscript/releases/download/0.0.8/flexscript-0.0.8-linux-x86_64
	curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 "$url" -o "$work/flexscript"
	(cd "$work" && echo '3ad39184bf029620a0673c63bdccc94d6eb515f88e3d67839b1dc9a59168384e  flexscript' | sha256sum --check)
	chmod +x "$work/flexscript"
else
	[ -x "$seed" ] || { echo "Seed compiler is not executable: $seed" >&2; exit 1; }
	cp "$seed" "$work/flexscript"
fi
cd "$sdk"
export FLEXSCRIPT_LIB="$sdk/libs"
if [ "${1:-}" = --upgrade-seed ]; then "$work/flexscript" upgrade; fi
"$work/flexscript" compiler/main.flex -o "$work/stage1"
"$work/stage1" compiler/main.flex -o "$work/stage2"
"$work/stage2" compiler/main.flex -o "$work/stage3"
cmp "$work/stage2" "$work/stage3"
mv "$work/stage3" build/flexscript
build/flexscript --version
