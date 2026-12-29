# The open advisories: K37-AC3. proof.sh starts this part. It asks the lists of today, so its result can change
# without a change of Koba. The ages of the images are in evidence/k37/NOTES.md.
. scripts/server/lib.sh

# K37-AC3. All levels count, also the ones without a correction.
[ "$(docker image inspect --format '{{.Architecture}}' "$IMAGES:one")" = arm64 ] && other=linux/amd64 || other=linux/arm64
for target in app db; do
  docker build --platform "$other" --target "$target" --tag "$IMAGES:scan-$target" . >> "$LOG" 2>&1
done
for tag in one db scan-app scan-db; do
  docker save --output "$WORK/$tag.tar" "$IMAGES:$tag"
  check "K37-AC3 trivy finds no open advisory in $tag" \
    trivy image --quiet --scanners vuln,secret --exit-code 1 --input "$WORK/$tag.tar"
  rm -f "$WORK/$tag.tar"
done
# No advisory is permitted. The issue #80 updated ash, ash_json_api and mint.
permitted=''
packages() {
  mix hex.audit > "$WORK/audit" 2>&1 && return 0
  cat "$WORK/audit"
  # Another problem, such as no network or a retired package, has another last line or a line with "etired".
  [ "$(tail -n 1 "$WORK/audit")" = "Found packages with security advisories" ] || return 1
  ! grep -q etired "$WORK/audit" || return 1
  found=$(sed -n 's/^  \([a-z0-9_]* [^ ]*\) - \([^ ]*\) .*/\1 \2/p' "$WORK/audit")
  # Each advisory has one address, so a line in a new form is also a failure.
  [ "$(echo "$found" | grep -c .)" -eq "$(grep -c 'https://osv.dev/vulnerability/' "$WORK/audit")" ] || return 1
  ! echo "$found" | grep -vFx "$permitted"
}
check "K37-AC3 the packages of Koba have no open advisory that the owner did not permit" packages
check "K37-AC3 trivy finds no open advisory in mix.lock" \
  trivy fs --quiet --scanners vuln --exit-code 1 mix.lock

exit "$failed"
