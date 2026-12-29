# The sign-in, a live page, a connector, and a restart through the proxy: K37-AC14 to K37-AC16. proof.sh starts
# this part. K37-AC15 needs 5 minutes, so this is the longest part.
. scripts/server/lib.sh

# Koba accepts only this address: the proxy has it.
PEER=172.30.81.2
settings

# The network of the proxy has no way out in the proof, so Koba sends nothing to GitHub with the invented token.
docker network rm "$NAME-proxy" >> "$LOG" 2>&1
docker network create --internal --subnet 172.30.81.0/24 "$NAME-proxy" >> "$LOG" 2>&1

# The programs of the proof come from the first target of the Dockerfile, which has Elixir and Koba.
tool() {
  name=$1
  shift
  docker run --detach --name "$NAME-$name" "$@"
}
script() {
  name=$1
  shift
  docker cp "scripts/server/$name.exs" "$NAME-$name:/tmp/$name.exs"
}
elixir='elixir -pa "/src/_build/prod/lib/*/ebin"'

# After each new start of `app`, its network is new, so the provider starts again.
provider() {
  docker rm --force "$NAME-provider"
  docker create --name "$NAME-provider" --network "container:$(compose ps --quiet app)" "$(id_of tools)" \
    sh -c "$elixir /tmp/provider.exs invented-subject" &&
    script provider && docker start "$NAME-provider" &&
    until_true 30 sh -c "docker logs $NAME-provider | grep -q ready"
}

check "K37-AC14 the first deploy is good" deploy
check "K37-AC14 the proxy starts" tool caddy --network "$NAME-proxy" --ip 172.30.81.2 --network-alias koba.example.test \
  --network-alias id.example.test "$IMAGES:caddy"
until_true 30 docker exec "$NAME-caddy" test -f /data/caddy/pki/authorities/local/root.crt
docker cp "$NAME-caddy:/data/caddy/pki/authorities/local/root.crt" "$WORK/authority.crt" >> "$LOG" 2>&1

for name in client connector; do
  tool "$name" --network "$NAME-proxy" "$(id_of tools)" sleep 3600 >> "$LOG" 2>&1
  script "$name" >> "$LOG" 2>&1
  docker cp "$WORK/authority.crt" "$NAME-$name:/tmp/authority.crt" >> "$LOG" 2>&1
done
check "K37-AC14 the provider starts" provider
client() {
  arguments=
  for argument in "$@"; do arguments="$arguments '$argument'"; done
  docker exec "$NAME-client" sh -c "$elixir /tmp/client.exs $arguments"
}

# Invented tickets, as the server saves them after a read.
sql "INSERT INTO repository_reads (repository, read_at, tickets) VALUES ('invented-owner/app', now(), ARRAY[jsonb_build_object(
  'number', 7, 'title', 'An invented ticket', 'url', 'https://github.com/invented-owner/app/issues/7', 'aliases', '[]'::jsonb,
  'links', '[]'::jsonb, 'parts', '[]'::jsonb, 'state', 'new', 'rule', 'invented', 'missing_releases', '[]'::jsonb)])" >> "$LOG" 2>&1

# K37-AC14
check "K37-AC14 without a session, there is no data" client closed
check "K37-AC14 the owner signs in" client sign-in
client add > "$WORK/add" 2>&1 &
adding=$!
check "K37-AC15 the page gives a code" until_true 30 docker exec "$NAME-client" test -f /tmp/code
code=$(docker exec "$NAME-client" cat /tmp/code)
docker exec --detach "$NAME-connector" sh -c "umask 022; $elixir /tmp/connector.exs $code > /tmp/log 2>&1"
check "K37-AC14 the live page shows the new computer and its clone without a new load" wait "$adding"
cat "$WORK/add" >> "$LOG"
docker exec "$NAME-connector" cat /tmp/log >> "$LOG" 2>&1

# K37-AC15
connection() { docker exec "$NAME-connector" cat /tmp/connection; }
start=$(date +%s)
check "K37-AC15 the connector has its first connection" same 1 "$(connection)"
check "K37-AC14 a live page stays open for 5 minutes" client hold 300
check "K37-AC15 5 minutes are over" [ $(($(date +%s) - start)) -ge 300 ]
check "K37-AC15 the same connection is open" same 1 "$(connection)"
docker stats --no-stream --format '{{.Name}} {{.MemUsage}} {{.CPUPerc}}' $(compose ps --quiet) > "$WORK/stats"

# K37-AC16, and the connector of K37-AC15
again() {
  check "K37-AC16 $1: app is healthy without help" until_true 90 is_health app healthy
  check "K37-AC16 $1: db is healthy" until_true 60 is_health db healthy
  check "K37-AC16 $1: the session and the computer are there" until_true 30 client see invented-computer /computers
  check "K37-AC16 $1: the ticket is there" client see 'An invented ticket' /tickets
  check "K37-AC15 $1: the connector connects again by itself" until_true 60 is_after "$number"
  number=$(connection)
  check "K37-AC15 $1: the page shows it" until_true 30 client see '>Connected<' /computers
}
number=1
is_after() { now=$(connection) && [ "$now" != none ] && [ "$now" -gt "$1" ]; }
compose stop app >> "$LOG" 2>&1
compose stop db >> "$LOG" 2>&1
compose start db >> "$LOG" 2>&1
compose start app >> "$LOG" 2>&1
again "app, then db"

# As Docker starts them after a new start of the server: without an order.
app=$(compose ps --quiet app)
db=$(compose ps --quiet db)
docker stop "$db" >> "$LOG" 2>&1
docker stop "$app" >> "$LOG" 2>&1
docker start "$app" >> "$LOG" 2>&1
sleep 5
docker start "$db" >> "$LOG" 2>&1
again "db, then app"

# Only the database: app stays, and works again with the new one.
docker restart "$db" >> "$LOG" 2>&1
check "K37-AC16 only db: db is healthy" until_true 60 is_health db healthy
check "K37-AC16 only db: the session and the computer are there" until_true 30 client see invented-computer /computers

check "K37-AC14 a new sign-in works after the restarts" provider
check "K37-AC14 the owner signs in again" client sign-in

echo "The memory after 5 minutes:"
sed "s/$NAME-//" "$WORK/stats"
exit "$failed"
