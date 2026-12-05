#!/bin/sh
set -eu
. "$(dirname "$0")/lib.sh"

nl_instance
nl_need docker compose openssl

prepared=${PROCTOR_SHARED_DIR:?}/prepared.env
[ -f "$prepared" ] || nl_fail "$prepared is missing: prepare.sh didn't run"
. "$prepared"

db_port=$(nl_port 0)
web_port=$(nl_port 1)
llm_port=$(nl_port 2)
mail_port=$(nl_port 3)
subnet=$(nl_fake_subnet)
web_ip=$(nl_fake_subnet 1)
mail_ip=$(nl_fake_subnet 2)
llm_ip=$(nl_fake_subnet 3)

env_dir=$(nl_instance_dir env)
tls_dir=$(nl_instance_dir env/db-tls)
sim_ca_dir=$(nl_instance_dir sim-ca)
agent_ca_dir=$(nl_instance_dir agent-ca)
job_outputs=$(nl_instance_dir job-outputs)
log_dir=$(nl_instance_dir logs)
chmod 755 "$tls_dir" "$agent_ca_dir"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj /CN=db \
	-addext subjectAltName=DNS:db,IP:127.0.0.1 \
	-keyout "$tls_dir/server.key" -out "$tls_dir/server.crt" 2>"$log_dir/openssl.log" ||
	nl_fail "openssl couldn't make the database's certificate; see $log_dir/openssl.log"
chmod 600 "$tls_dir/server.key"
chmod 644 "$tls_dir/server.crt"

postgres_password=$(nl_random 24)
agent_db_password=$(nl_random 24)
smtp_password=$(nl_random 16)
claude_token=sim-claude-$(nl_random 24)
youtube_key=sim-youtube-key-$(nl_random 16)
youtube_client_id=sim-$(nl_random 8).apps.googleusercontent.test
youtube_client_secret=sim-client-secret-$(nl_random 16)
youtube_refresh_token=sim-refresh-$(nl_random 24)
database_url="postgresql://newsletter_agent:$agent_db_password@db:5432/newsletter_agent?sslrootcert=/run/db-tls/server.crt"

nl_write "$env_dir/db.env" <<EOF
POSTGRES_PASSWORD=$postgres_password
AGENT_DB_PASSWORD=$agent_db_password
EOF
nl_write "$env_dir/agent.env" <<EOF
DATABASE_URL=$database_url
SMTP_USERNAME=owner@newsletter.test
SMTP_APP_PASSWORD=$smtp_password
CLAUDE_CODE_OAUTH_TOKEN=$claude_token
YOUTUBE_API_KEY=$youtube_key
YOUTUBE_OAUTH_CLIENT_ID=$youtube_client_id
YOUTUBE_OAUTH_CLIENT_SECRET=$youtube_client_secret
YOUTUBE_OAUTH_REFRESH_TOKEN=$youtube_refresh_token
DIGEST_TO_DIG_READER=reader@newsletter.test
DIGEST_TO_FAIL_READER=reader@newsletter.test
DIGEST_TO_RATE_READER=reader@newsletter.test
EOF
spy_secrets=$env_dir/spy-secrets.env
nl_write "$spy_secrets" <<EOF
DATABASE_URL=$database_url
AGENT_DB_PASSWORD=$agent_db_password
SMTP_APP_PASSWORD=$smtp_password
YOUTUBE_API_KEY=$youtube_key
YOUTUBE_OAUTH_CLIENT_SECRET=$youtube_client_secret
YOUTUBE_OAUTH_REFRESH_TOKEN=$youtube_refresh_token
EOF
chmod 644 "$spy_secrets"

nl_env NL_SMTP_APP_PASSWORD "$smtp_password"
nl_env NL_AGENT_DB_PASSWORD "$agent_db_password"
nl_env NL_CLAUDE_TOKEN "$claude_token"
nl_env NL_YOUTUBE_KEY "$youtube_key"
nl_env NL_YOUTUBE_CLIENT_SECRET "$youtube_client_secret"
nl_env NL_YOUTUBE_REFRESH_TOKEN "$youtube_refresh_token"

image=${NL_IMAGE:-}
if [ -z "$image" ]; then
	image=proctor-nl-agent:$PROCTOR_INSTANCE_NAME
	docker build --quiet --build-arg "REVISION=${NL_REVISION:?}" --tag "$image" "${PROCTOR_CHECKOUT:?}" >"$log_dir/build.log" 2>&1 ||
		nl_fail "docker build failed; see $log_dir/build.log"
fi
image_id=$(docker image inspect --format '{{.Id}}' "$image") || nl_fail "there is no image $image"
if [ -n "${NL_BUILT_DIGEST:-}" ] && [ "$image_id" != "$NL_BUILT_DIGEST" ]; then
	nl_fail "the image $image is $image_id, not the build's $NL_BUILT_DIGEST"
fi

NL_IMAGE=$image_id
NL_BIN_DIR=${NL_BIN_DIR:?}
NL_CLAUDE_DIR=${NL_CLAUDE_DIR:?}
NL_SIM_USER="$(id -u):$(id -g)"
NL_DB_PORT=$db_port
NL_WEB_PORT=$web_port
NL_LLM_PORT=$llm_port
NL_MAIL_PORT=$mail_port
NL_FAKE_SUBNET=$subnet
NL_WEB_SIM_IP=$web_ip
NL_MAIL_SIM_IP=$mail_ip
NL_LLM_SIM_IP=$llm_ip
NL_CA_BUNDLE=$agent_ca_dir/bundle.pem
NL_SIM_CA_DIR=$sim_ca_dir
NL_SPY_SECRETS=$spy_secrets
NL_SMTP_APP_PASSWORD=$smtp_password
NEWSLETTER_AGENT_ENV_DIR=$env_dir
COMPOSE_FILE="$PWD/compose.yaml:$PWD/proctor/environments/compose.yaml"
export NL_IMAGE NL_BIN_DIR NL_CLAUDE_DIR NL_SIM_USER NL_DB_PORT NL_WEB_PORT NL_LLM_PORT NL_MAIL_PORT \
	NL_FAKE_SUBNET NL_WEB_SIM_IP NL_MAIL_SIM_IP NL_LLM_SIM_IP NL_CA_BUNDLE NL_SIM_CA_DIR \
	NL_SPY_SECRETS NL_SMTP_APP_PASSWORD NEWSLETTER_AGENT_ENV_DIR COMPOSE_FILE

: >"$NL_CA_BUNDLE"
chmod 644 "$NL_CA_BUNDLE"
: >"$log_dir/app.log"
nl_compose_up "$PWD/compose.yaml" "$PWD/proctor/environments/compose.yaml"
nl_wait_file "$sim_ca_dir/web-ca.pem" 30
nl_wait_file "$sim_ca_dir/mail-ca.pem" 30
cat "$sim_ca_dir/web-ca.pem" "$sim_ca_dir/mail-ca.pem" >"$NL_CA_BUNDLE"

nl_compose run --rm -T setup >"$log_dir/setup.log" 2>&1 ||
	nl_fail "couldn't fill the configuration sets' volume; see $log_dir/setup.log"
nl_compose run --rm -T agent cmd migrate migrate >"$log_dir/migrate.log" 2>&1 ||
	nl_fail "the agent's migrate command failed; see $log_dir/migrate.log"

reader_password=$(nl_pg_reader "postgresql://postgres@/newsletter_agent?host=/var/run/postgresql" proctor_reader \
	runs sources items item_content assessments digests digest_items feedback profile_suggestions)
nl_env NL_DB_READER_DSN "postgres://proctor_reader:$reader_password@127.0.0.1:$db_port/newsletter_agent?sslmode=verify-full&sslrootcert=$tls_dir/server.crt"

nl_write "$PROCTOR_INSTANCE_DIR/binding.yaml" <<YAML
environment: $PROCTOR_INSTANCE_NAME
app_logs: { file: $(nl_yaml "$log_dir/app.log") }
images:
  agent: { built_digest: $(nl_yaml "$image_id") }
secrets:
  smtp_password: { env: NL_SMTP_APP_PASSWORD }
  database_password: { env: NL_AGENT_DB_PASSWORD }
  claude_token: { env: NL_CLAUDE_TOKEN }
  youtube_key: { env: NL_YOUTUBE_KEY }
  youtube_client_secret: { env: NL_YOUTUBE_CLIENT_SECRET }
  youtube_refresh_token: { env: NL_YOUTUBE_REFRESH_TOKEN }
drivers:
  jobs:
    project: $(nl_yaml "$PROCTOR_INSTANCE_NAME")
    files: [$(nl_yaml "$PWD/compose.yaml"), $(nl_yaml "$PWD/proctor/environments/compose.yaml")]
    outputs_dir: $(nl_yaml "$job_outputs")
    values:
      NEWSLETTER_AGENT_ENV_DIR: $(nl_yaml "$env_dir")
      NL_IMAGE: $(nl_yaml "$image_id")
      NL_BIN_DIR: $(nl_yaml "$NL_BIN_DIR")
      NL_CLAUDE_DIR: $(nl_yaml "$NL_CLAUDE_DIR")
      NL_SIM_USER: $(nl_yaml "$NL_SIM_USER")
      NL_DB_PORT: "$db_port"
      NL_WEB_PORT: "$web_port"
      NL_LLM_PORT: "$llm_port"
      NL_MAIL_PORT: "$mail_port"
      NL_FAKE_SUBNET: $(nl_yaml "$subnet")
      NL_WEB_SIM_IP: $(nl_yaml "$web_ip")
      NL_MAIL_SIM_IP: $(nl_yaml "$mail_ip")
      NL_LLM_SIM_IP: $(nl_yaml "$llm_ip")
      NL_CA_BUNDLE: $(nl_yaml "$NL_CA_BUNDLE")
      NL_SIM_CA_DIR: $(nl_yaml "$sim_ca_dir")
      NL_SPY_SECRETS: $(nl_yaml "$spy_secrets")
  db: { app_dsn_env: NL_DB_READER_DSN }
  web: { endpoint: "https://127.0.0.1:$web_port", ca_bundle: $(nl_yaml "$sim_ca_dir/web-ca.pem") }
  llm: { endpoint: "http://127.0.0.1:$llm_port" }
  mail: { endpoint: "http://127.0.0.1:$mail_port" }
  spy: { folder: $(nl_yaml "$job_outputs") }
YAML
