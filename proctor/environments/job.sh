#!/bin/sh
set -eu

fail() {
	printf 'job.sh: %s\n' "$*" >&2
	exit 125
}

mode=one
case ${1-} in
--extra-tool)
	PROCTOR_SPY_REAL_DIR=/opt/proctor-extra-tool
	export PROCTOR_SPY_REAL_DIR
	shift
	;;
--pair)
	mode=pair
	shift
	;;
esac
[ $# -ge 3 ] || fail "usage: job.sh [--extra-tool | --pair] CONFIG_SET LABEL COMMAND [ARGS...]"
config_set=$1
label=$2
shift 2
case $config_set in
'' | *[!a-z0-9-]*) fail "the configuration set must be lower-case letters, digits and -, not '$config_set'" ;;
esac
[ -d "/proctor-config/$config_set/newsletters" ] || fail "there is no configuration set $config_set"
case $label in
'' | *[!A-Za-z0-9._-]* | .*) fail "the label must be letters, digits, ., _ and -, not '$label'" ;;
esac
NEWSLETTER_AGENT_CONFIG_DIR=/proctor-config/$config_set
export NEWSLETTER_AGENT_CONFIG_DIR

if [ "$mode" = one ]; then
	PROCTOR_SPY_FILE=/spy/$label/records.jsonl
	export PROCTOR_SPY_FILE
	exec newsletter-agent "$@"
fi

PROCTOR_SPY_FILE=/spy/$label-1/records.jsonl newsletter-agent "$@" >&2 &
first=$!
tries=0
until [ -s "/spy/$label-1/records.jsonl" ]; do
	kill -0 "$first" 2>/dev/null || fail "the first run exited before it started Claude Code"
	[ "$tries" -lt 600 ] || fail "the first run didn't start Claude Code within 120 s"
	tries=$((tries + 1))
	sleep 0.2
done
second_code=0
PROCTOR_SPY_FILE=/spy/$label-2/records.jsonl newsletter-agent "$@" >&2 || second_code=$?
overlapped=false
if kill -0 "$first" 2>/dev/null; then
	overlapped=true
fi
first_code=0
wait "$first" || first_code=$?
printf '{"first_exit_code":%d,"second_exit_code":%d,"second_ended_while_first_ran":%s}\n' "$first_code" "$second_code" "$overlapped"
