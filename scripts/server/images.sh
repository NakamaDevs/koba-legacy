# The two images: K37-AC1 and K37-AC2. proof.sh starts this part. The first build for linux/amd64 takes many
# minutes, because it runs in an emulator.
. scripts/server/lib.sh

# K37-AC2. A copy of the files of the build, with invented private files in it.
copy=$WORK/copy
mkdir "$copy"
cp -R Dockerfile .dockerignore mix.exs mix.lock config lib priv assets "$copy/"
secret=InventedPrivateText
for file in koba.json .env mise.local.toml config/.env config/dev.local.exs lib/.env priv/.env.private assets/.env; do
  echo "$secret" > "$copy/$file"
done
private() {
  docker build --target build --tag "$IMAGES:private" "$copy" &&
    docker run --rm --network none "$IMAGES:private" sh -c \
      "ls -A /src && [ ! -e /src/koba.json ] && [ ! -e /src/.env ] && [ ! -e /src/mise.local.toml ] &&
       ! grep -rlF $secret /src/config /src/lib /src/priv /src/assets"
}
check "K37-AC2 a private file does not get into the build" private

docker create --name "$NAME-files" "$(id_of one)" >> "$LOG" 2>&1
docker export "$NAME-files" | tar -tf - | sort > "$WORK/files"
no_program() {
  ! grep -E '(^|/)(git|gh|rex|claude|codex|perl|curl|gcc|cc|clang|make|mix|erlc|iex|python3?|node|docker)$' "$WORK/files"
}
check "K37-AC2 app has no program of decision 2" no_program
check "K37-AC2 app has no source of Koba, and no private file" \
  not grep -E '^app/.*(\.(ex|pl|heex)$|/(koba\.json|\.env.*|mise.*\.toml|\.git|\.koba|docs|test|evidence)(/|$))' "$WORK/files"
check "K45-AC7 app has no file of Jido Studio" not grep -i 'jido_studio' "$WORK/files"
check "K37-AC2 app has no value of a setting" \
  not sh -c "docker inspect --format '{{json .Config.Env}}' '$(id_of one)' | grep -E 'SECRET|TOKEN|DATABASE_URL|OPENID|PASSWORD'"

# K37-AC1
migrates() {
  platform=$1
  image=$2
  database=$NAME-db-$3
  # Erlang starts in an emulator only with this flag. A real computer of this platform does not need it.
  flags=
  [ "$3" = here ] || flags='+JMsingle true'
  # Markdown needs a library that is made for the platform.
  work='Koba.Release.migrate(); {:safe, "<p><strong>" <> _} = KobaWeb.Markdown.html("**good**")'
  # Each platform has its own database, so both make all tables.
  docker network create --internal "$database" &&
    docker run --detach --name "$database" --network "$database" -e POSTGRES_USER=koba -e POSTGRES_DB=koba \
      -e POSTGRES_PASSWORD=inventedDbPassword1 "$(id_of db)" &&
    until_true 60 docker exec "$database" pg_isready -q -h 127.0.0.1 -U koba -d koba &&
    docker run --rm --platform "$platform" --network "$database" --read-only --tmpfs /tmp --cap-drop ALL \
      -e ERL_FLAGS="$flags" -e DATABASE_URL="ecto://koba:inventedDbPassword1@$database/koba" \
      -e SECRET_KEY_BASE=inventedKeyBase0123456789inventedKeyBase0123456789inventedKeyBase0123456789 \
      "$image" /app/bin/koba eval "$work" &&
    [ "$(docker exec "$database" psql -qXAt -U koba -d koba -c "SELECT to_regclass('public.computers') IS NOT NULL")" = t ]
}
platform_of() { docker image inspect --format '{{.Os}}/{{.Architecture}}' "$IMAGES:$1"; }
here=$(platform_of one)
[ "$here" = linux/arm64 ] && other=linux/amd64 || other=linux/arm64
check "K37-AC1 the image for $here runs the migration and reads Markdown" migrates "$here" "$(id_of one)" here
for target in app db; do
  check "K37-AC1 $target builds for $other" \
    docker build --platform "$other" --target "$target" --tag "$IMAGES:other-$target" .
  check "K37-AC1 $target is for $other" same "$other" "$(platform_of "other-$target")"
done
check "K37-AC1 the image for $other runs the migration and reads Markdown" migrates "$other" "$IMAGES:other-app" other

echo "The size of app is $(docker image inspect --format '{{.Size}}' "$IMAGES:one") bytes"
exit "$failed"
