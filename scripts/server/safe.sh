# The rights, the health, the settings, and the networks: K37-AC4 to K37-AC8. proof.sh starts this part.
. scripts/server/lib.sh

settings

# A database of another project, with the name `db`, on the network of the proxy. It is there before Koba.
docker run --detach --name "$NAME-other" --network "$NAME-proxy" --network-alias db \
  -e POSTGRES_USER=koba -e POSTGRES_DB=koba -e POSTGRES_PASSWORD=inventedDbPassword1 "$(id_of db)" >> "$LOG" 2>&1

check "K37-AC5 the first deploy is good" deploy
check "K37-AC5 app is healthy when /health answers" is_health app healthy
app=$(compose ps --quiet app)
db=$(compose ps --quiet db)
inside() { docker exec "$app" sh -c "$1"; }

# K37-AC4. The process with the number 1 is the small `init` of Docker, and Koba is its child.
beam=$(inside 'for p in /proc/[0-9]*; do [ "$(cat $p/comm 2> /dev/null)" = beam.smp ] && echo ${p#/proc/}; done')
check "K37-AC4 the user is not root" same "10001 10001" "$(inside 'echo $(id -u) $(id -g)')"
check "K37-AC4 the program has this user" inside "grep -Eq '^Uid:.10001.10001.10001.10001' /proc/$beam/status"
check "K37-AC4 it has no capability, and cannot get one" inside \
  "[ \$(grep -E '^Cap(Inh|Prm|Eff|Bnd|Amb):.0000000000000000' /proc/$beam/status | wc -l) = 5 ] && grep -Eq '^NoNewPrivs:.1' /proc/$beam/status"
check "K37-AC4 it can write to /tmp" inside 'echo a > /tmp/proof && rm /tmp/proof'
check "K37-AC4 it cannot write to another place" inside \
  'for d in / /app /app/lib /app/releases /etc /home /opt /run /srv /usr /var /var/tmp /var/log; do
     if touch $d/proof 2> /dev/null; then echo $d; exit 1; fi; done'
# Docker itself has a server for names on 127.0.0.11, in each container.
ports=$(inside "cat /proc/net/tcp /proc/net/tcp6 | awk '\$4 == \"0A\" && \$2 !~ /^0B00007F:/ { split(\$2, a, \":\"); print a[2] }' | sort -u")
check "K37-AC4 it opens only the port 4000" same 0FA0 "$ports"
no_setting() {
  for value in inventedDbPassword inventedKeyBase invented-client-secret invented-github-token invented-subject; do
    if compose logs --no-color | grep -qF "$value"; then
      echo "the log has $value"
      return 1
    fi
  done
}
check "K37-AC4 its log has no setting" no_setting

# K37-AC6, in the real containers
rights() {
  for id in $(compose ps --all --quiet); do
    docker inspect --format '{{.Name}} {{.HostConfig.Privileged}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{len .HostConfig.PortBindings}} {{.HostConfig.Memory}} {{.HostConfig.NanoCpus}} {{range .Mounts}}{{.Type}}{{end}}' "$id"
  done
}
rights >> "$LOG"
check "K37-AC6 no container has a port, a folder, or more rights" \
  same 0 "$(rights | grep -vcE '^[^ ]+ false true \[ALL\] 0 [1-9][0-9]+ 1000000000 (volume)?$')"

# K37-AC8
tables="SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'"
check "K37-AC8 the database of Koba has its tables" not same 0 "$(sql "$tables")"
check "K37-AC8 the other db has none" same 0 \
  "$(docker exec "$NAME-other" psql -qXAt -U koba -d koba -c "$tables")"
address=$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$db")
from_proxy() { docker exec "$NAME-other" pg_isready -t 3 -h "$1"; }
check "K37-AC8 a neighbour on the network of the proxy sees its own db" from_proxy db
check "K37-AC8 it does not find koba-db" not from_proxy koba-db
check "K37-AC8 the database is only on the internal network" same "$NAME""_database true" \
  "$(docker inspect --format '{{range $name, $one := .NetworkSettings.Networks}}{{$name}}{{end}}' "$db") $(docker network inspect --format '{{.Internal}}' "$NAME""_database")"

# Docker on Linux separates its networks. OrbStack does not, also without Koba, so there this check has no result.
docker network create --internal "$NAME-alone" >> "$LOG" 2>&1
docker run --detach --name "$NAME-alone" --network "$NAME-alone" -e POSTGRES_PASSWORD=invented "$(id_of db)" >> "$LOG" 2>&1
until_true 60 docker exec "$NAME-alone" pg_isready -q -h 127.0.0.1
alone=$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$NAME-alone")
if from_proxy "$alone" >> "$LOG" 2>&1; then
  echo "SKIP  K37-AC8 it does not reach the address of the database: this Docker does not separate two networks"
else
  check "K37-AC8 it does not reach the address of the database" not from_proxy "$address"
fi
check "K37-AC8 without the password, it gets no data" not \
  docker exec -e PGPASSWORD=wrong "$NAME-other" psql -h "$address" -U koba -d koba -c 'SELECT 1'
check "K37-AC8 the database has no way out" \
  not compose exec -T db sh -c 'ip route | grep -q default'

# K37-AC7. All containers, with their start.
state() { docker ps --all --no-trunc --filter "label=com.docker.compose.project=$NAME" --quiet | sort | xargs docker inspect --format '{{.Id}} {{.State.StartedAt}} {{.State.Status}}'; }
before=$(state)
cp "$WORK/deploy/.env" "$WORK/good"
each_setting() {
  names=$(sed -n 's/^\([A-Z_]*\)=.*/\1/p' "$WORK/good" | grep -v COMPOSE_PROJECT_NAME)
  [ "$(echo "$names" | wc -l)" -eq 12 ] || return 1
  for name in $names; do
    for way in missing empty; do
      # The projects are the last setting, and they have more than one line.
      if [ "$name" = KOBA_CONFIG_JSON ]; then sed "/^$name=/,\$d" "$WORK/good"; else sed "/^$name=/d" "$WORK/good"; fi > "$WORK/deploy/.env"
      [ "$way" = missing ] || echo "$name=" >> "$WORK/deploy/.env"
      refuses "$name is missing" deploy || { echo "$name, $way"; return 1; }
      if grep -E 'inventedDb|inventedKey|invented-' "$WORK/refused"; then return 1; fi
    done
  done
}
check "K37-AC7 each missing or empty setting is named, without another value" each_setting
cp "$WORK/good" "$WORK/deploy/.env"
check "K37-AC7 no container changed" same "$before" "$(state)"

# K37-AC5. The program sleeps, so it does not answer.
inside "kill -STOP $beam"
check "K37-AC5 app is unhealthy when /health does not answer" until_true 90 is_health app unhealthy
inside "kill -CONT $beam"
check "K37-AC5 app is healthy again" until_true 60 is_health app healthy

exit "$failed"
