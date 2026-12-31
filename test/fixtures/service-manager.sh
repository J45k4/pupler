#!/bin/bash
# These commands are only visible to the isolated installer test.
set -eu
case ${0##*/} in
	id) echo 1000 ;;
	loginctl) echo yes ;;
	curl)
		case "${!#}" in
			"http://127.0.0.1:$PUPLER_PORT/health") echo ok ;;
			https://github.com/J45k4/pupler/releases/latest)
				[[ -s $FIXTURE_LATEST ]]
				echo "https://github.com/J45k4/pupler/releases/tag/$(cat "$FIXTURE_LATEST")" ;;
			*/pupler-linux-x64.tar.gz|*/pupler-linux-x64.tar.gz.sha256)
				file=${!#}
				[[ "$*" == *"https://github.com/J45k4/pupler/releases/download/$(cat "$FIXTURE_LATEST")/${file##*/} -o $file" ]]
				cp "$FIXTURE_ASSETS/${file##*/}" "$file" ;;
			*) exit 14 ;;
		esac ;;
	systemd-run)
		[[ "$*" == "--user --quiet --collect --service-type=exec --setenv=PUPLER_INSTALL_DIR=$PUPLER_INSTALL_DIR /usr/bin/bash $PUPLER_INSTALL_DIR/current/service/update.sh --web-apply $(cat "$FIXTURE_LATEST")" ]]
		[[ ! -e $FIXTURE_ASSETS/deny-start ]]
		echo "${!#}" > "$FIXTURE_ASSETS/started" ;;
	systemctl)
		[[ $1 == --user ]]
		echo "$2" >> "$FIXTURE_CALLS"
		case $2 in
			is-active) [[ -f $FIXTURE_ACTIVE ]] ;;
			show)
				if [[ $3 == --property=MainPID ]]; then cat "$FIXTURE_ASSETS/main-pid"
				elif [[ -f $FIXTURE_ACTIVE ]]; then echo active
				else echo inactive
				fi ;;
			stop) rm -f "$FIXTURE_ACTIVE" ;;
			start) touch "$FIXTURE_ACTIVE" ;;
			cat) cat "$XDG_CONFIG_HOME/systemd/user/$PUPLER_SERVICE_NAME.service" ;;
			daemon-reload|enable) ;;
			*) exit 12 ;;
		esac ;;
	*) exit 13 ;;
esac
