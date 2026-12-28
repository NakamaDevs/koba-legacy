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
check "K37-AC3 the packages of Koba have no open advisory" mix hex.audit
check "K37-AC3 trivy finds no open advisory in mix.lock" \
  trivy fs --quiet --scanners vuln --exit-code 1 mix.lock

exit "$failed"
