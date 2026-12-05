#!/bin/sh
set -eu
. "$(dirname "$0")/lib.sh"

nl_instance
nl_compose_down
if docker image inspect "proctor-nl-agent:$PROCTOR_INSTANCE_NAME" >/dev/null 2>&1; then
	docker image rm "proctor-nl-agent:$PROCTOR_INSTANCE_NAME" >/dev/null
fi
