#!/usr/bin/env bash
# Install a packaged native release as a systemd user service.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/release.sh"
START=1
if [[ $# == 1 && $1 == --no-start ]]; then START=0; elif [[ $# != 0 ]]; then fail "Usage: install.sh [--no-start]"; fi
EXPLICIT_DATA_DIR="${PUPLER_DATA_DIR:-}"
release_init
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
if [[ ! -f $INSTALL_DIR/.env ]] && systemctl --user cat "$SERVICE_NAME" >/dev/null 2>&1 && [[ -z $EXPLICIT_DATA_DIR ]]; then
	fail "Existing service detected. Set PUPLER_DATA_DIR to its existing data directory and preserve its port and bind settings."
fi
check_data
fetch_release
mkdir -p "$UNIT_DIR"
if [[ -f $UNIT_DIR/$SERVICE_NAME.service ]]; then
	cp -p "$UNIT_DIR/$SERVICE_NAME.service" "$INSTALL_DIR/previous-service-$(date +%s).service"
fi
if [[ ! -f $INSTALL_DIR/.env ]]; then
	printf 'PUPLER_INSTALL_DIR=%q\nPUPLER_SERVICE_NAME=%q\nPUPLER_DATA_DIR=%q\nPUPLER_PORT=%q\nPUPLER_BIND_ADDRESS=%q\nPUPLER_RELEASE_REPOSITORY=%q\n' "$INSTALL_DIR" "$SERVICE_NAME" "$DATA_DIR" "$PORT" "$BIND_ADDRESS" "$REPOSITORY" > "$INSTALL_DIR/.env"
fi
cat > "$UNIT_DIR/$SERVICE_NAME.service" <<UNIT
[Unit]
Description=Pupler Flexscript service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
UMask=0077
WorkingDirectory=$DATA_DIR
Environment=DATA_PATH=$DATA_DIR
Environment=PORT=$PORT
Environment=BIND_ADDRESS=$BIND_ADDRESS
EnvironmentFile=-$INSTALL_DIR/server.env
ExecStart=$INSTALL_DIR/current/run.sh serve
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
UNIT
for action in backup update; do
	cat > "$INSTALL_DIR/$action.sh" <<WRAPPER
#!/usr/bin/env bash
set -euo pipefail
export PUPLER_INSTALL_DIR="$INSTALL_DIR"
exec bash "$INSTALL_DIR/current/service/$action.sh" "\$@"
WRAPPER
	chmod 0755 "$INSTALL_DIR/$action.sh"
done
systemctl --user daemon-reload
activate_release
if [[ $START == 1 ]]; then
	systemctl --user enable "$SERVICE_NAME"
	if ! loginctl show-user "$USER" --property=Linger --value 2>/dev/null | grep -qx yes; then
		echo "To start at boot and keep running after logout, use loginctl enable-linger $USER."
	fi
fi
echo "Update with $INSTALL_DIR/update.sh and back up with $INSTALL_DIR/backup.sh."
