#!/bin/sh

nl_say() {
	printf '%s: %s\n' "${0##*/}" "$*" >&2
}

nl_fail() {
	nl_say "$*"
	exit 1
}

_nl_nl='
'
_nl_cr=$(printf '\r')

_nl_has() {
	command -v "$1" >/dev/null 2>&1 && return 0
	[ "$1" = docker ] && [ "$(uname -s 2>/dev/null)" = Darwin ] || return 1
	for _nl_dir in /Applications/Docker.app/Contents/Resources/bin /opt/homebrew/bin; do
		if [ -f "$_nl_dir/docker" ] && [ -x "$_nl_dir/docker" ]; then
			PATH=$PATH:$_nl_dir
			export PATH
			nl_say "docker isn't on PATH, so $_nl_dir is added to its end"
			return 0
		fi
	done
	return 1
}

nl_need() {
	_nl_missing=
	_nl_head=
	_nl_last=
	_nl_compose=
	for _nl_tool in "$@"; do
		if [ "$_nl_tool" = compose ]; then
			_nl_compose=1
			_nl_tool=docker
		fi
		case " $_nl_missing " in
		*" $_nl_tool "*) continue ;;
		esac
		_nl_has "$_nl_tool" && continue
		_nl_head="$_nl_head${_nl_last:+${_nl_head:+, }$_nl_last}"
		_nl_last=$_nl_tool
		_nl_missing="$_nl_missing${_nl_missing:+ }$_nl_tool"
	done
	_nl_old=
	if [ -n "$_nl_compose" ]; then
		case " $_nl_missing " in
		*" docker "*) _nl_old="Docker Compose 2.20 or later" ;;
		*)
			_nl_v=$(docker compose version --short 2>/dev/null) || _nl_v=
			_nl_v=${_nl_v#v}
			_nl_major=${_nl_v%%.*}
			_nl_minor=${_nl_v#*.}
			_nl_minor=${_nl_minor%%[!0-9]*}
			case $_nl_major.$_nl_minor in
			*[!0-9.]* | .* | *.) _nl_old="Docker Compose 2.20 or later, which docker compose version doesn't report" ;;
			*)
				if [ "$_nl_major" -lt 2 ] || { [ "$_nl_major" -eq 2 ] && [ "$_nl_minor" -lt 20 ]; }; then
					_nl_old="Docker Compose 2.20 or later, not $_nl_v"
				fi
				;;
			esac
			;;
		esac
	fi
	[ -n "$_nl_missing$_nl_old" ] || return 0
	_nl_msg=
	if [ -n "$_nl_head" ]; then
		_nl_msg="$_nl_head and $_nl_last, which aren't on PATH"
	elif [ -n "$_nl_last" ]; then
		_nl_msg="$_nl_last, which isn't on PATH"
	fi
	if [ -n "$_nl_old" ]; then
		_nl_msg="$_nl_msg${_nl_msg:+, and }$_nl_old"
	fi
	printf '%s needs %s\n' "${0##*/}" "$_nl_msg" >&2
	exit 1
}

nl_instance() {
	[ -n "${PROCTOR_INSTANCE:-}" ] && [ -n "${PROCTOR_INSTANCE_NAME:-}" ] && [ -n "${PROCTOR_INSTANCE_DIR:-}" ] ||
		nl_fail "PROCTOR_INSTANCE, PROCTOR_INSTANCE_NAME and PROCTOR_INSTANCE_DIR must all be set: run it from proctor run or proctor env up"
	case $PROCTOR_INSTANCE in
	'' | *[!0-9]* | 0*) nl_fail "PROCTOR_INSTANCE must be a whole number from 1, not '$PROCTOR_INSTANCE'" ;;
	esac
	case $PROCTOR_INSTANCE_NAME in
	'' | *[!a-z0-9_-]* | [!a-z0-9]*) nl_fail "PROCTOR_INSTANCE_NAME must be lower-case letters, digits, _ and -, starting with a letter or digit, not '$PROCTOR_INSTANCE_NAME'" ;;
	esac
	case $PROCTOR_INSTANCE_DIR in
	/*) ;;
	*) nl_fail "PROCTOR_INSTANCE_DIR must be an absolute path, not '$PROCTOR_INSTANCE_DIR'" ;;
	esac
	[ -d "$PROCTOR_INSTANCE_DIR" ] && [ ! -L "$PROCTOR_INSTANCE_DIR" ] ||
		nl_fail "PROCTOR_INSTANCE_DIR $PROCTOR_INSTANCE_DIR isn't a folder"
	_nl_compose_record=$PROCTOR_INSTANCE_DIR/compose-projects
}

nl_instance_dir() {
	(umask 077 && mkdir -p "$PROCTOR_INSTANCE_DIR/$1") || nl_fail "couldn't make $PROCTOR_INSTANCE_DIR/$1"
	printf '%s\n' "$PROCTOR_INSTANCE_DIR/$1"
}

nl_fake_subnet() {
	_nl_base=$(((PROCTOR_INSTANCE - 1) * 16))
	[ "$PROCTOR_INSTANCE" -le 16 ] ||
		nl_fail "the fakes' subnets cut 192.88.99.0/24 into 16 /28 slices, one per instance, so instance $PROCTOR_INSTANCE has none; run at most 16 instances"
	if [ $# -eq 0 ]; then
		printf '192.88.99.%s/28\n' "$_nl_base"
	else
		printf '192.88.99.%s\n' $((_nl_base + 1 + $1))
	fi
}

_nl_tcp_open() {
	if command -v bash >/dev/null 2>&1; then
		bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"' nl-port "$1" >/dev/null 2>&1
	elif command -v nc >/dev/null 2>&1; then
		nc -z -w 2 127.0.0.1 "$1" >/dev/null 2>&1
	elif command -v python3 >/dev/null 2>&1; then
		python3 -I -c 'import socket, sys; socket.create_connection(("127.0.0.1", int(sys.argv[1])), 2).close()' "$1" >/dev/null 2>&1
	else
		nl_fail "checking a TCP port needs bash, nc or python3 on PATH"
	fi
}

nl_port() {
	_nl_port=$((20000 + (PROCTOR_INSTANCE - 1) * 100 + $1))
	[ "$_nl_port" -le 65535 ] ||
		nl_fail "port $_nl_port, instance $PROCTOR_INSTANCE's offset $1 from 20000, isn't between 1024 and 65535"
	if _nl_tcp_open "$_nl_port"; then
		_nl_end=$(($(date +%s) + 30))
		nl_say "port $_nl_port (instance $PROCTOR_INSTANCE, offset $1) is taken on 127.0.0.1; waiting up to 30s for it to be released, as after the last environment's down"
		while _nl_tcp_open "$_nl_port"; do
			[ "$(date +%s)" -lt "$_nl_end" ] ||
				nl_fail "port $_nl_port (instance $PROCTOR_INSTANCE, offset $1) is still taken on 127.0.0.1 after 30s; stop what listens there"
			sleep 0.5 2>/dev/null || sleep 1
		done
	fi
	printf '%s\n' "$_nl_port"
}

nl_random() {
	od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'
	printf '\n'
}

_nl_one_line() {
	case $2 in
	*"$_nl_nl"* | *"$_nl_cr"*) nl_fail "$1 holds a line break; the value isn't written, and isn't shown" ;;
	esac
}

nl_env() {
	_nl_one_line "the value of $1" "$2"
	[ -n "${PROCTOR_ENV_FILE:-}" ] || nl_fail "PROCTOR_ENV_FILE isn't set: run it from proctor run or proctor env up"
	case $PROCTOR_ENV_FILE in
	/*) ;;
	*) nl_fail "PROCTOR_ENV_FILE must be an absolute path, not '$PROCTOR_ENV_FILE'" ;;
	esac
	[ ! -L "$PROCTOR_ENV_FILE" ] || nl_fail "PROCTOR_ENV_FILE $PROCTOR_ENV_FILE is a symbolic link"
	if [ ! -e "$PROCTOR_ENV_FILE" ]; then
		(umask 077 && : >"$PROCTOR_ENV_FILE") || nl_fail "couldn't make $PROCTOR_ENV_FILE"
	fi
	[ -f "$PROCTOR_ENV_FILE" ] || nl_fail "PROCTOR_ENV_FILE $PROCTOR_ENV_FILE isn't a regular file"
	chmod 600 "$PROCTOR_ENV_FILE" || nl_fail "couldn't make $PROCTOR_ENV_FILE private (mode 0600)"
	if grep -q "^$1=" "$PROCTOR_ENV_FILE"; then
		nl_fail "$1 is already in PROCTOR_ENV_FILE; Proctor refuses a name set twice"
	fi
	printf '%s=%s\n' "$1" "$2" >>"$PROCTOR_ENV_FILE" || nl_fail "couldn't write $1 to $PROCTOR_ENV_FILE"
}

nl_yaml() {
	_nl_one_line "a YAML value" "$1"
	case $(printf '%s' "$1" | tr -d '\t') in
	*[[:cntrl:]]*) nl_fail "a YAML value holds a control character, which a YAML line can't hold; it isn't written, and isn't shown" ;;
	esac
	_nl_rest=$1
	_nl_out=
	while :; do
		case $_nl_rest in
		*\'*)
			_nl_out="$_nl_out${_nl_rest%%\'*}''"
			_nl_rest=${_nl_rest#*\'}
			;;
		*)
			_nl_out="$_nl_out$_nl_rest"
			break
			;;
		esac
	done
	printf "'%s'\n" "$_nl_out"
}

nl_write() {
	[ ! -L "$1" ] || nl_fail "$1 is a symbolic link; only a new file or a regular one is written"
	[ ! -e "$1" ] || [ -f "$1" ] || nl_fail "$1 isn't a regular file"
	_nl_wdir=$(dirname "$1")
	[ -d "$_nl_wdir" ] || nl_fail "the folder of $1 doesn't exist"
	_nl_tmp=$(umask 077 && mktemp "$_nl_wdir/.nl-write.XXXXXX") || nl_fail "couldn't make a file in $_nl_wdir"
	if ! cat >"$_nl_tmp" || ! chmod 600 "$_nl_tmp" || ! mv -f "$_nl_tmp" "$1"; then
		rm -f "$_nl_tmp"
		nl_fail "couldn't write $1"
	fi
}

nl_compose() {
	docker compose --project-name "$PROCTOR_INSTANCE_NAME" "$@"
}

nl_compose_up() {
	docker info >/dev/null 2>&1 || nl_fail "Docker isn't running, or this user can't reach it"
	if [ ! -f "$_nl_compose_record" ] || ! grep -qx "$PROCTOR_INSTANCE_NAME" "$_nl_compose_record"; then
		printf '%s\n' "$PROCTOR_INSTANCE_NAME" >>"$_nl_compose_record"
	fi
	_nl_n=$#
	while [ "$_nl_n" -gt 0 ]; do
		[ -f "$1" ] || nl_fail "the Compose file $1 doesn't exist"
		set -- "$@" -f "$1"
		shift
		_nl_n=$((_nl_n - 1))
	done
	_nl_log=$(nl_instance_dir logs)/compose-$PROCTOR_INSTANCE_NAME.log
	if ! nl_compose "$@" up --detach --wait --wait-timeout 120 >>"$_nl_log" 2>&1; then
		nl_compose "$@" logs --no-color --tail 50 >>"$_nl_log" 2>&1 || :
		nl_fail "the Compose project $PROCTOR_INSTANCE_NAME didn't start, or a service wasn't healthy within 120s; its output and logs are in $_nl_log"
	fi
	nl_say "started the Compose project $PROCTOR_INSTANCE_NAME"
}

nl_compose_down() {
	[ -f "$_nl_compose_record" ] || return 0
	nl_need docker
	_nl_log=$(nl_instance_dir logs)/compose-down.log
	_nl_failed=0
	_nl_projects=$(sed -n '1!G;h;$p' "$_nl_compose_record")
	while read -r _nl_project; do
		[ -n "$_nl_project" ] || continue
		if docker compose --project-name "$_nl_project" down --volumes --remove-orphans --timeout 10 >>"$_nl_log" 2>&1; then
			nl_say "stopped the Compose project $_nl_project"
		else
			nl_say "couldn't stop the Compose project $_nl_project; see $_nl_log"
			_nl_failed=1
		fi
	done <<EOF
$_nl_projects
EOF
	[ "$_nl_failed" -eq 0 ] || return 1
	rm -f "$_nl_compose_record"
}

nl_wait_file() {
	_nl_end=$(($(date +%s) + $2))
	while :; do
		[ ! -L "$1" ] || nl_fail "$1 is a symbolic link, not the regular file waited for"
		if [ -e "$1" ]; then
			[ -f "$1" ] || nl_fail "$1 isn't a regular file"
			[ ! -s "$1" ] || break
			_nl_last="it is empty"
		else
			_nl_last="it doesn't exist"
		fi
		if [ "$(date +%s)" -ge "$_nl_end" ]; then
			nl_fail "gave up after ${2}s waiting for $1 to be a file with something in it: $_nl_last"
		fi
		sleep 0.2 2>/dev/null || sleep 1
	done
	nl_say "$1 is written"
}

nl_pg_reader() {
	_nl_dsn=$1
	_nl_role=$2
	shift 2
	_nl_tables=
	for _nl_t in "$@"; do
		_nl_tables="$_nl_tables${_nl_tables:+, }'$_nl_t'"
	done
	_nl_pw=$(nl_random 24) || exit 1
	_nl_err=$(umask 077 && mktemp "${TMPDIR:-/tmp}/nl-pg-reader.XXXXXX") || nl_fail "couldn't make a temporary file"
	if ! _nl_out=$(nl_compose exec -T db psql -X -q -At -v ON_ERROR_STOP=1 -d "$_nl_dsn" 2>"$_nl_err" <<SQL
DO \$nl\$ BEGIN
	IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '$_nl_role') THEN
		CREATE ROLE "$_nl_role";
	END IF;
END \$nl\$;
ALTER ROLE "$_nl_role" WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '$_nl_pw';
DO \$nl\$ DECLARE t text; s text; BEGIN
	FOR s IN SELECT g.rolname FROM pg_auth_members m JOIN pg_roles g ON g.oid = m.roleid
		WHERE m.member = (SELECT oid FROM pg_roles WHERE rolname = '$_nl_role') LOOP
		EXECUTE format('REVOKE %I FROM %I', s, '$_nl_role');
	END LOOP;
	FOR s IN SELECT nspname FROM pg_namespace WHERE nspname NOT IN ('pg_catalog', 'information_schema')
		AND nspname NOT LIKE 'pg\_toast%' AND nspname NOT LIKE 'pg\_temp%' LOOP
		EXECUTE format('REVOKE ALL ON ALL TABLES IN SCHEMA %I FROM %I', s, '$_nl_role');
		EXECUTE format('REVOKE ALL ON ALL SEQUENCES IN SCHEMA %I FROM %I', s, '$_nl_role');
		EXECUTE format('REVOKE ALL ON SCHEMA %I FROM %I', s, '$_nl_role');
	END LOOP;
	EXECUTE format('GRANT CONNECT ON DATABASE %I TO %I', current_database(), '$_nl_role');
	FOREACH t IN ARRAY ARRAY[$_nl_tables] LOOP
		SELECT n.nspname INTO s FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
			WHERE c.oid = to_regclass(t) AND c.relkind IN ('r', 'p', 'v', 'm', 'f');
		IF s IS NULL THEN
			RAISE EXCEPTION '% is not a table or view in database %', t, current_database();
		END IF;
		EXECUTE format('GRANT USAGE ON SCHEMA %I TO %I', s, '$_nl_role');
		EXECUTE format('GRANT SELECT ON %s TO %I', to_regclass(t)::text, '$_nl_role');
	END LOOP;
END \$nl\$;
WITH me AS (SELECT oid, rolname FROM pg_roles WHERE rolname = '$_nl_role'),
listed AS (SELECT to_regclass(t) AS oid FROM unnest(ARRAY[$_nl_tables]) AS t),
rel AS (
	SELECT c.oid, n.nspname || '.' || c.relname AS name FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
	WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') AND n.nspname NOT IN ('pg_catalog', 'information_schema')
		AND n.nspname NOT LIKE 'pg\_toast%' AND n.nspname NOT LIKE 'pg\_temp%'
),
privs AS (SELECT p FROM unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) AS p
	UNION ALL SELECT 'MAINTAIN' WHERE current_setting('server_version_num')::int >= 170000)
SELECT 'has SUPERUSER, CREATEROLE, CREATEDB, REPLICATION or BYPASSRLS' FROM pg_roles r, me
	WHERE r.oid = me.oid AND (r.rolsuper OR r.rolcreaterole OR r.rolcreatedb OR r.rolreplication OR r.rolbypassrls)
UNION ALL SELECT 'is a member of role ' || g.rolname FROM pg_auth_members m JOIN pg_roles g ON g.oid = m.roleid, me WHERE m.member = me.oid
UNION ALL SELECT 'owns ' || n.nspname || '.' || c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace, me WHERE c.relowner = me.oid
UNION ALL SELECT 'owns schema ' || ns.nspname FROM pg_namespace ns, me WHERE ns.nspowner = me.oid
UNION ALL SELECT 'can CREATE in schema ' || ns.nspname FROM pg_namespace ns, me
	WHERE ns.nspname NOT IN ('pg_catalog', 'information_schema') AND ns.nspname NOT LIKE 'pg\_toast%' AND ns.nspname NOT LIKE 'pg\_temp%'
		AND has_schema_privilege(me.oid, ns.oid, 'CREATE')
UNION ALL SELECT 'holds ' || p || ' on ' || rel.name FROM rel, privs, me
	WHERE CASE WHEN p IN ('INSERT', 'UPDATE', 'REFERENCES') THEN has_any_column_privilege(me.oid, rel.oid, p) ELSE has_table_privilege(me.oid, rel.oid, p) END
UNION ALL SELECT 'can read ' || rel.name || ', which it isn''t meant to' FROM rel, me
	WHERE has_any_column_privilege(me.oid, rel.oid, 'SELECT') AND rel.oid NOT IN (SELECT oid FROM listed)
UNION ALL SELECT 'holds USAGE or UPDATE on sequence ' || n.nspname || '.' || c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace, me
	WHERE c.relkind = 'S' AND n.nspname NOT IN ('pg_catalog', 'information_schema')
		AND (has_sequence_privilege(me.oid, c.oid, 'USAGE') OR has_sequence_privilege(me.oid, c.oid, 'UPDATE'))
ORDER BY 1;
SQL
	); then
		nl_say "couldn't set up the role $_nl_role; psql said:"
		grep -v "$_nl_pw" "$_nl_err" | sed 's/^/  /' >&2
		rm -f "$_nl_err"
		exit 1
	fi
	rm -f "$_nl_err"
	if [ -n "$_nl_out" ]; then
		nl_say "the role $_nl_role can do more than read its tables, so the postgres driver would refuse it (DB-04):"
		printf '%s\n' "$_nl_out" | sed 's/^/  /' >&2
		exit 1
	fi
	nl_say "the role $_nl_role can log in and only read $*"
	printf '%s\n' "$_nl_pw"
}
