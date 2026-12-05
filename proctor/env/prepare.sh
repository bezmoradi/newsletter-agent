#!/bin/sh
set -eu
. "$(dirname "$0")/lib.sh"

nl_need docker git
shared=${PROCTOR_SHARED_DIR:?}
checkout=${PROCTOR_CHECKOUT:-$PWD}

revision=$(git -C "$checkout" rev-parse HEAD)
image=${NL_IMAGE:-}
if [ -z "$image" ]; then
	image=proctor-nl-agent:prepare
	docker build --quiet --build-arg "REVISION=$revision" --tag "$image" "$checkout" >/dev/null ||
		nl_fail "docker build of $checkout failed"
fi
image_id=$(docker image inspect --format '{{.Id}}' "$image") || nl_fail "there is no image $image"

arch=$(docker version --format '{{.Server.Arch}}')
source_bin=${PROCTOR_LINUX_BIN:-}
if [ -z "$source_bin" ]; then
	case $(uname -s)/$(uname -m) in
	Linux/x86_64) host_arch=amd64 ;;
	Linux/aarch64 | Linux/arm64) host_arch=arm64 ;;
	*) host_arch= ;;
	esac
	sim=$(command -v proctor-sim || :)
	if [ -n "$sim" ] && [ "$host_arch" = "$arch" ]; then
		source_bin=$(dirname "$sim")
	else
		nl_fail "the containers need the linux/$arch proctor-sim and proctor-spy: set PROCTOR_LINUX_BIN to a folder holding them, from the release's linux-$arch archive"
	fi
fi
bin=$shared/bin-$arch
mkdir -p "$bin"
for program in proctor-sim proctor-spy; do
	[ -f "$source_bin/$program" ] && [ -x "$source_bin/$program" ] || nl_fail "$source_bin/$program isn't an executable file"
	cp "$source_bin/$program" "$bin/.$program.new"
	mv -f "$bin/.$program.new" "$bin/$program"
done

claude_dir=$shared/claude-$(printf '%s' "$image_id" | sed 's/^sha256://' | cut -c1-16)
if [ ! -x "$claude_dir/claude" ]; then
	mkdir -p "$claude_dir"
	container=$(docker create "$image")
	docker cp "$container:/app/.venv/lib/python3.12/site-packages/claude_agent_sdk/_bundled/claude" "$claude_dir/.claude.new" >/dev/null ||
		{ docker rm "$container" >/dev/null; nl_fail "couldn't copy Claude Code out of $image"; }
	docker rm "$container" >/dev/null
	chmod 755 "$claude_dir/.claude.new"
	mv -f "$claude_dir/.claude.new" "$claude_dir/claude"
fi
chmod 755 "$claude_dir"

nl_write "$shared/prepared.env" <<PREPARED
NL_REVISION='$revision'
NL_BIN_DIR='$bin'
NL_CLAUDE_DIR='$claude_dir'
PREPARED
