# The common part of the proof scripts. proof.sh sets NAME (the name of all things of this part), WORK (its
# folder), and IMAGES (the name of the images). All values are invented.
set -u

failed=0
LOG="$WORK/log"

# check TEXT COMMAND... : one line for each result. The output of the command goes to the log.
check() {
  text=$1
  shift
  echo "== $text" >> "$LOG"
  if "$@" >> "$LOG" 2>&1; then
    echo "ok    $text"
  else
    echo "FAIL  $text"
    failed=1
  fi
}

# The command must fail, and its output must have the text.
refuses() {
  wanted=$1
  shift
  if "$@" > "$WORK/refused" 2>&1; then
    cat "$WORK/refused"
    return 1
  fi
  cat "$WORK/refused"
  grep -qF -- "$wanted" "$WORK/refused"
}

same() { [ "$1" = "$2" ] || { echo "not the same: $1 | $2"; return 1; }; }
not() { ! "$@"; }
id_of() { docker image inspect --format '{{.Id}}' "$IMAGES:$1"; }

# The settings, as the guide writes them: a file .env next to compose.yaml.
settings() {
  mkdir -p "$WORK/deploy"
  cp deploy/compose.yaml deploy/back.sh "$WORK/deploy/"
  cat > "$WORK/deploy/.env" <<END
COMPOSE_PROJECT_NAME=$NAME
KOBA_IMAGE=$(id_of one)
KOBA_DB_IMAGE=$(id_of db)
KOBA_PROXY_NETWORK=$NAME-proxy
KOBA_DB_PASSWORD=inventedDbPassword1
SECRET_KEY_BASE=inventedKeyBase0123456789inventedKeyBase0123456789inventedKeyBase0123456789
PHX_HOST=koba.example.test
KOBA_PRIVATE_SITE_PEERS=${PEER:-127.0.0.1}
KOBA_OPENID_ISSUER=http://127.0.0.1:9100
KOBA_OPENID_SUBJECT=invented-subject
KOBA_OPENID_CLIENT_ID=invented-client
KOBA_OPENID_CLIENT_SECRET=invented-client-secret
GITHUB_TOKEN=invented-github-token
KOBA_CONFIG_JSON='{
  "schema_version": 1,
  "github_owners": ["invented-owner"],
  "repositories": [{"repository": "invented-owner/app"}]
}'
END
}

# set_to NAME VALUE : changes one setting of one line.
set_to() {
  sed "s|^$1=.*|$1=$2|" "$WORK/deploy/.env" > "$WORK/env" && cp "$WORK/env" "$WORK/deploy/.env"
}

compose() { docker compose -f "$WORK/deploy/compose.yaml" "$@"; }

# The command of the guide for each deploy.
deploy() { compose up --detach --wait; }
back() { sh "$WORK/deploy/back.sh" "$@"; }

sql() { compose exec -T db psql -qXAt -v ON_ERROR_STOP=1 -U koba -d koba -c "$1"; }

# One line for each table: its name and a sum of all its rows.
rows() {
  for table in $(sql "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public' ORDER BY 1"); do
    echo "$table $(sql "SELECT count(*), md5(coalesce(string_agg(t::text, '|' ORDER BY t::text), '')) FROM \"$table\" t")"
  done
}

health() { docker inspect --format '{{.State.Health.Status}}' "$(compose ps --all --quiet "$1")"; }
running() { [ -n "$(compose ps --quiet --status running "$1")" ]; }

# until_true SECONDS COMMAND...
until_true() {
  seconds=$1
  shift
  end=$(($(date +%s) + seconds))
  until "$@"; do
    [ "$(date +%s)" -lt "$end" ] || return 1
    sleep 1
  done
}

is_health() { [ "$(health "$1")" = "$2" ]; }
