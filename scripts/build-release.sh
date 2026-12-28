#!/usr/bin/env bash
# Package exactly the same three native executables used in the container.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -sm) == 'Linux x86_64' ]] || { echo "Expected Linux x86-64" >&2; exit 1; }
version=${PUPLER_VERSION:-local-$(git rev-parse --short HEAD)}
[[ $version =~ ^(v[0-9]|local-)[a-zA-Z0-9._-]+$ ]] || { echo "Invalid release version" >&2; exit 1; }
[[ -x ${FLEXSCRIPT_COMPILER:-flexscript/build/flexscript} ]] || ./flex/setup.sh
./flex/build.sh build

mkdir -p dist/assets
stage=$(mktemp -d dist/.package-XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/release/service"
install -m 0755 dist/pupler-{server,cli,import} run.sh "$stage/release/"
install -m 0755 service/{install,update,backup,release,uninstall}.sh "$stage/release/service/"
install -m 0644 service/README.md "$stage/release/service/"
printf '%s\n' "$version" > "$stage/release/VERSION"
asset=pupler-linux-x64.tar.gz
(
	cd "$stage"
	tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="@${SOURCE_DATE_EPOCH:-0}" -czf "$asset" -C release .
	sha256sum "$asset" > "$asset.sha256"
)
if [[ -e dist/release ]]; then mv dist/release "$stage/previous"; fi
mv "$stage/release" dist/release
mv "$stage/$asset" "$stage/$asset.sha256" dist/assets/
echo "Packaged $version in dist/assets/$asset"
