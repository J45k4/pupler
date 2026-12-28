#!/usr/bin/env bash
# Install the Compose deployment from a checkout. For a user unit see service/.
set -euo pipefail
umask 077
fail() { echo "$*" >&2; exit 1; }
[[ $(uname -sm) == 'Linux x86_64' && $(id -u) == 0 ]] || fail "Run as root on Linux x86-64."
[[ ${PUPLER_MODE:-docker} == docker ]] || fail "Use service/install.sh for a native user service."
script_dir=$(cd "$(dirname "$0")" && pwd)
install_dir=${PUPLER_INSTALL_DIR:-/opt/pupler}
data_dir=${PUPLER_DATA_DIR:-$install_dir/data}
service=${PUPLER_SERVICE_NAME:-pupler}
unit=/etc/systemd/system/$service.service
port=${PUPLER_PORT:-5995}
address=${PUPLER_BIND_ADDRESS:-127.0.0.1}
image=${PUPLER_IMAGE:-jaska/pupler:flexscript}
uid=${PUPLER_UID:-10001}
gid=${PUPLER_GID:-10001}

[[ $install_dir =~ ^/[a-zA-Z0-9_./-]+$ && $data_dir =~ ^/[a-zA-Z0-9_./-]+$ ]] || fail "Supply absolute paths without shell characters."
[[ $service =~ ^[a-zA-Z0-9_-]+$ && $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || fail "Invalid service name or port."
[[ $address =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ && $image =~ ^[a-zA-Z0-9._/@:-]+$ ]] || fail "Invalid address or image."
[[ $uid =~ ^[1-9][0-9]*$ && $gid =~ ^[1-9][0-9]*$ ]] || fail "Set a numeric, non-root UID and GID."
[[ ! -e $install_dir/.env && ! -e $unit ]] || fail "Install already exists. Keep its configuration and use update.sh for native updates."
[[ ! -e $data_dir/pupler.db || -s $data_dir/pupler.flexdb ]] || fail "Back up and migrate $data_dir/pupler.db before installing."
docker compose version >/dev/null
if ! docker image inspect "$image" >/dev/null 2>&1; then docker pull "$image"; fi
docker run --rm --entrypoint /usr/bin/test "$image" -x /app/pupler-import || fail "Use the native Flexscript image."
mkdir -p "$install_dir"
if [[ ! -e $data_dir ]]; then install -d -m 0700 -o "$uid" -g "$gid" "$data_dir"; fi
docker run --rm --user "$uid:$gid" --mount "type=bind,src=$data_dir,dst=/data" --entrypoint /bin/sh "$image" -ec \
	'test -w /data && { test ! -e /data/pupler.flexdb || test -w /data/pupler.flexdb; }' || fail "The data directory must be writable by $uid:$gid."
install -m 0755 "$script_dir"/{update,backup}.sh "$install_dir/"
install -m 0644 "$script_dir/compose.yaml" "$install_dir/"
cat > "$install_dir/.env" <<ENV
PUPLER_IMAGE=$image
PUPLER_PORT=$port
PUPLER_BIND_ADDRESS=$address
PUPLER_DATA_DIR=$data_dir
PUPLER_UID=$uid
PUPLER_GID=$gid
ENV
sed "s|@INSTALL_DIR@|$install_dir|g" "$script_dir/pupler.service" > "$unit"
chmod 0644 "$unit"
systemctl daemon-reload
systemctl enable --now "$service"
echo "Installed $service using $install_dir/compose.yaml"
