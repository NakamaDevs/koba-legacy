# The migration, the backup, the restore, and the way back: K37-AC9 to K37-AC13. proof.sh starts this part.
. scripts/server/lib.sh

form='koba-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{12}[.]dump'
backups() { back 2>> "$LOG" | grep -Ex "$form"; }
newest() { backups | head -n 1; }
version() { docker inspect --format '{{.Image}}' "$(compose ps --all --quiet app)"; }
has_table() { [ "$(sql "SELECT to_regclass('public.$1') IS NOT NULL")" = t ]; }
migrate() { compose run --rm -T --no-deps migrate; }
make_backup() { compose run --rm -T --no-deps "$@" backup; }

# A command in the volume of the backups, with the rights of `postgres`.
in_backups() { compose --progress quiet run --rm -T --no-deps --entrypoint sh backup -euc "$1"; }

ended() { docker inspect --format "{{.State.$2}}" "$(compose ps --all --quiet "$1")"; }

settings
one=$(id_of one)
two=$(id_of two)

# K37-AC9
check "K37-AC9 the first deploy is good" deploy
check "K37-AC9 the tables are there" has_table computers
files=$(compose exec -T app sh -c 'ls /app/lib/koba-*/priv/repo/migrations/*.exs | wc -l' | tr -d ' ')
check "K37-AC9 each migration ran" same "$files" "$(sql 'SELECT count(*) FROM schema_migrations')"
compose stop app >> "$LOG" 2>&1
before=$(rows)
check "K37-AC9 the second run is good" migrate
check "K37-AC9 the second run changes nothing" same "$before" "$(rows)"

# K37-AC11. The app of version 1 runs when the owner deploys version 2.
sql "INSERT INTO computers (id, name, key_hash) SELECT gen_random_uuid(), 'invented-' || n, md5(n::text) FROM generate_series(1, 200) n" >> "$LOG" 2>&1
one_rows=$(rows)
compose start app >> "$LOG" 2>&1
check "K37-AC11 version 1 runs" until_true 60 is_health app healthy
old_app=$(compose ps --quiet --no-trunc app)
docker events --since "$(date +%s)" --filter "label=com.docker.compose.project=$NAME" --filter type=container \
  --filter event=die --filter event=start --format '{{.Action}} {{.Actor.ID}} {{index .Actor.Attributes "com.docker.compose.service"}}' > "$WORK/events" &
events=$!
set_to KOBA_IMAGE "$two"
check "K37-AC11 the deploy of version 2 is good" deploy
sleep 1
kill "$events"
check "K37-AC11 the old app stopped before the backup started" \
  awk -v old="$old_app" '$1 == "die" && $2 == old { stopped = 1 } $1 == "start" && $3 == "backup" { seen = 1; exit !stopped } END { if (!seen) exit 1 }' "$WORK/events"
check "K37-AC11 version 2 has its new table" has_table invented_things
first=$(newest)
check "K37-AC11 the backup is from before the migration" \
  in_backups "! pg_restore --list '$first' | grep -q invented_things && pg_restore --list '$first' | grep -q computers"
check "K37-AC11 only its user can read a backup" \
  in_backups "[ \"\$(stat -c '%a %u' '$first')\" = '600 70' ]"

# K37-AC10
compose stop app >> "$LOG" 2>&1
before=$(rows)
set_to KOBA_IMAGE "$one"
check "K37-AC10 version 1 refuses the newer database" refuses "Restore the backup of this version" migrate
check "K37-AC10 nothing changed" same "$before" "$(rows)"
check "K37-AC10 a deploy of version 1 does not start app" refuses "" deploy
check "K37-AC10 app does not run" not running app
set_to KOBA_IMAGE "$two"
check "K37-AC10 version 2 works again" deploy

# K37-AC12, by hand
compose stop app >> "$LOG" 2>&1
sql "INSERT INTO invented_things (name) VALUES ('only in version 2')" >> "$LOG" 2>&1
gone=$(sql "SELECT min(version) FROM schema_migrations")
sql "DELETE FROM schema_migrations WHERE version = $gone" >> "$LOG" 2>&1
two_rows=$(rows)
restore() { compose run --rm -T --no-deps restore "$@"; }

in_backups "size=\$(stat -c %s '$first'); cp '$first' part
  printf XXXXXXXX | dd of=part bs=1 seek=\$((size / 2)) conv=notrunc 2> /dev/null
  mv part 'koba-20200101T000000Z-000000000001.dump'
  head -c \$((size / 2)) '$first' > part; mv part koba-20200102T000000Z-\$(sha256sum part | cut -c1-12).dump" >> "$LOG" 2>&1
half=$(backups | grep 20200102)
check "K37-AC12 a damaged backup is refused" refuses "is damaged" restore koba-20200101T000000Z-000000000001.dump
check "K37-AC12 an unknown backup is refused" refuses "There is no backup with this name" restore koba-20200103T000000Z-000000000001.dump
check "K37-AC12 a half backup with a good checksum is refused" not restore "$half"
check "K37-AC12 nothing changed" same "$two_rows" "$(rows)"
in_backups "rm -f koba-2020*.dump" >> "$LOG" 2>&1

# The first backup has what version 1 had, with the rows that the running app wrote later.
make_backup >> "$LOG" 2>&1
of_two=$(newest)
sql "DROP TABLE invented_things" >> "$LOG" 2>&1
sql "CREATE TABLE came_later (id int)" >> "$LOG" 2>&1
check "K37-AC12 the restore is good" restore "$of_two"
check "K37-AC12 each table has the rows of the backup, and the later table is gone" same "$two_rows" "$(rows)"
databases=$(sql "SELECT string_agg(datname, ' ' ORDER BY datname) FROM pg_database WHERE NOT datistemplate")
check "K37-AC12 no other database stays" same "koba postgres" "$databases"

# K37-AC13. Without the deleted row, `migrate` fails and app does not start. Then the next checks prove nothing.
sql "INSERT INTO schema_migrations (version, inserted_at) VALUES ($gone, now())" >> "$LOG" 2>&1
compose start app >> "$LOG" 2>&1
check "K37-AC13 version 2 runs before the way back" until_true 60 is_health app healthy
now=$(ended app StartedAt)
check "K37-AC13 an image without a digest is refused" refuses "Nothing changed" back koba:latest "$first"
check "K37-AC13 a missing argument is refused" refuses "Nothing changed" back "$one"
check "K37-AC13 an unknown backup is refused" refuses "Nothing changed" back "$one" koba-20200103T000000Z-000000000001.dump
check "K37-AC13 app did not stop" same "$now healthy" "$(ended app StartedAt) $(health app)"
sql "INSERT INTO invented_things (name) VALUES ('the last one')" >> "$LOG" 2>&1
# `signal NAME WHEN BACKUP` starts the way back to version 1, and sends the signal to all its programs when WHEN is
# true. A terminal does the same for a lost connection (HUP) and for Ctrl-C (INT). Nobody can read the output.
# `dash` is the `sh` of many servers.
signal() {
  shell=$(command -v dash || command -v sh)
  perl -e 'setpgrp; $SIG{$_} = "DEFAULT" for qw(HUP INT); exec @ARGV or die' \
    "$shell" "$WORK/deploy/back.sh" "$one" "$3" > /dev/null 2>&- &
  signaled=$!
  if ! wait_for "$2"; then
    echo "the moment did not come"
    status=unknown
    kill -TERM -- "-$signaled"
    return 1
  fi
  kill "-$1" -- "-$signaled"
  echo "sent $1"
  wait "$signaled"
  status=$?
  echo "the way back ended with $status"
}
# Without a pause, because the restore is short.
wait_for() {
  end=$(($(date +%s) + 90))
  until "$1"; do [ "$(date +%s)" -lt "$end" ] || return 1; done
}
one_offs() {
  docker ps --all --quiet --filter "label=com.docker.compose.project=$NAME" \
    --filter label=com.docker.compose.oneoff=True "$@"
}
works() { [ -n "$(one_offs --filter status=running --filter "label=com.docker.compose.service=$1")" ]; }
stops() {
  docker events --since "$began" --until "$(date +%s)" --filter "container=$running_app" --filter event=kill \
    --format stopped | grep -q stopped
}
restores() {
  works restore && docker exec "$database" psql -qXAt -U koba -d postgres -c 'SELECT datname FROM pg_database' |
    grep -qx koba_restore
}
migrates() { works migrate; }
database=$(compose ps --quiet db)

early() {
  running_app=$(compose ps --quiet --no-trunc app)
  began=$(date +%s)
  signal "$1" stops "$first" && [ "$status" != 0 ]
}
late() { signal "$1" "$2" "$large" && [ "$status" = 0 ]; }
for name in HUP INT; do
  check "K37-AC13 $name before the restore stops the way back" early "$name"
  check "K37-AC13 $name before the restore: version 2 runs again" until_true 60 is_health app healthy
  check "K37-AC13 $name before the restore: it is still version 2 with its data" \
    same "$two t" "$(version) $(has_table invented_things && echo t)"
done

check "K37-AC13 the way back is good" back "$one" "$first"
check "K37-AC13 version 1 runs" same "$one" "$(version)"
check "K37-AC13 version 1 is healthy" is_health app healthy
check "K37-AC13 the table of version 2 is gone" not has_table invented_things
steady() { echo "$1" | grep -E '^(computers|sign_ins|sign_in_sessions) '; }
check "K37-AC13 the data of version 1 is there" same "$(steady "$one_rows")" "$(steady "$(rows)")"
check "K37-AC13 the state of version 2 is in a backup" \
  in_backups "pg_restore --data-only --table=invented_things --file=- '$(newest)' | grep -q 'the last one'"

# A longer restore, so that the signal comes in the middle of it.
sql "CREATE TABLE much AS SELECT n, md5(n::text) FROM generate_series(1, 3000000) n" >> "$LOG" 2>&1
make_backup >> "$LOG" 2>&1
large=$(newest)
for name in HUP INT; do
  for moment in restores migrates; do
    sql "DROP TABLE much" >> "$LOG" 2>&1
    set_to KOBA_IMAGE "$two"
    check "K37-AC13 version 2 runs before $name" deploy
    check "K37-AC13 $name when it $moment does not stop the way back" late "$name" "$moment"
    check "K37-AC13 $name when it $moment: version 1 is healthy" same "$one healthy" "$(version) $(health app)"
    check "K37-AC13 $name when it $moment: the data is the one of the backup" same 3000000 "$(sql 'SELECT count(*) FROM much')"
    check "K37-AC13 $name when it $moment: the table of version 2 is gone" not has_table invented_things
    check "K37-AC13 $name when it $moment: no container of the way back stays" \
      same "" "$(one_offs)"
  done
done
sql "DROP TABLE much" >> "$LOG" 2>&1
set_to KOBA_IMAGE "$one"

# K37-AC11, the number of the backups
in_backups 'for n in 0 1 2 3 4 5 6 7 8; do echo "$n" > part; mv part koba-2021010${n}T000000Z-00000000000$n.dump; done' >> "$LOG" 2>&1
oldest=$(backups | tail -n 1)
make_backup -e KOBA_KEEP="$oldest" >> "$LOG" 2>&1
check "K37-AC11 the backup that the way back needs stays" in_backups "[ -f '$oldest' ]"
check "K37-AC11 one more deploy is good" deploy
check "K37-AC11 the newest 10 stay" same 10 "$(backups | wc -l | tr -d ' ')"
check "K37-AC11 the oldest is gone" in_backups "! [ -e '$oldest' ]"

# K37-AC11, a backup that fails. The database has another password than the settings.
before=$(backups)
set_to KOBA_DB_PASSWORD anotherInventedPassword
set_to KOBA_IMAGE "$two"
check "K37-AC11 a failed backup stops the deploy" refuses "" deploy
check "K37-AC11 no app runs" not running app
check "K37-AC11 no migration ran" not has_table invented_things
check "K37-AC11 no new file has the name of a backup" same "$before" "$(backups)"
check "K37-AC11 no part of a backup stays" in_backups '! [ -e koba.part ]'
set_to KOBA_DB_PASSWORD inventedDbPassword1

# K37-AC9, an error in a migration
set_to KOBA_IMAGE "$(id_of broken)"
check "K37-AC9 a migration with an error stops the deploy" refuses "" deploy
check "K37-AC9 its status is not 0" not same 0 "$(ended migrate ExitCode)"
check "K37-AC9 the new app does not run" not running app
no_secret() { ! compose logs --no-color migrate backup | grep -E 'inventedDbPassword|inventedKeyBase'; }
check "K37-AC9 the error shows no setting" no_secret
set_to KOBA_IMAGE "$one"
check "K37-AC9 version 1 starts again after it" deploy

exit "$failed"
