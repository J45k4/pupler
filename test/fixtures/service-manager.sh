#!/bin/bash
# These commands are only visible to the isolated installer test.
set -eu
case ${0##*/} in
	id) echo 1000 ;;
	loginctl) echo yes ;;
	curl) [[ "$*" == *"http://127.0.0.1:54321/health"* ]] && echo ok ;;
	systemctl)
		[[ $1 == --user ]]
		echo "$2" >> "$FIXTURE_CALLS"
		case $2 in
			is-active) [[ -f $FIXTURE_ACTIVE ]] ;;
			show) if [[ -f $FIXTURE_ACTIVE ]]; then echo active; else echo inactive; fi ;;
			stop) rm -f "$FIXTURE_ACTIVE" ;;
			start) touch "$FIXTURE_ACTIVE" ;;
			cat) cat "$XDG_CONFIG_HOME/systemd/user/$PUPLER_SERVICE_NAME.service" ;;
			daemon-reload|enable) ;;
			*) exit 12 ;;
		esac ;;
	*) exit 13 ;;
esac
