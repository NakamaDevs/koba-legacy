#!/bin/sh
# The commands of .github/workflows/image.yml, which publishes the images of a release. A person does not
# start this file. See docs/specs/k37-run-on-a-server.md.
#
#   image.sh check      TAG is a stable release, and its commit is on main
#   image.sh build      builds both images from the files in this folder
#   image.sh start      starts both with deploy/compose.yaml, and asks GET /health
#   image.sh publish    pushes both, and never to a tag that exists
#   image.sh verify     checks the origin of both, and writes their digests to the summary
#
# TAG, COMMIT, and the token come from the environment.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
registry=ghcr.io
owner=nakamadevs

stop() { echo "$1" >&2; exit 2; }

# `grep` looks at each line, so a second line needs its own check.
is() {
  case "$1" in *"
"*) return 1 ;; esac
  printf %s "$1" | grep -Eqx "$2"
}

number='(0|[1-9][0-9]*)'
is "${TAG:-}" "v${number}[.]${number}[.]${number}" ||
  stop "The tag must be the one of a stable release, such as v0.28.0. Nothing was built."

check() {
  # The attestation names the workflow and its branch.
  [ "$GITHUB_REF" = refs/heads/main ] || stop "This workflow works only on main. Nothing was built."
  release=$(gh api "repos/$GITHUB_REPOSITORY/releases/tags/$TAG" --jq '"\(.tag_name) \(.draft) \(.prerelease)"') ||
    stop "GitHub gives no release $TAG. Nothing was built."
  [ "$release" = "$TAG false false" ] || stop "$TAG is not a stable release. Nothing was built."
  commit=$(git rev-parse --verify --quiet "refs/tags/$TAG^{commit}") || stop "There is no tag $TAG. Nothing was built."
  git merge-base --is-ancestor "$commit" refs/remotes/origin/main ||
    stop "The commit of $TAG is not on main. Nothing was built."
  echo "commit=$commit" >> "$GITHUB_OUTPUT"
}

build() {
  for image in app:one db:db; do
    docker build --platform linux/arm64 --provenance=false --target "${image%:*}" --tag "koba-image:${image#*:}" \
      --label "org.opencontainers.image.source=https://github.com/NakamaDevs/koba" \
      --label "org.opencontainers.image.revision=$COMMIT" --label "org.opencontainers.image.version=$TAG" .
  done
}

# With the settings of the proof. All of them are invented, and the network has no way out.
start() {
  NAME=koba-image
  IMAGES=koba-image
  WORK=$(mktemp -d)
  . "$here/lib.sh"
  settings
  clean() {
    status=$?
    trap - EXIT
    if [ "$status" != 0 ]; then
      compose ps --all
      compose logs --tail 50
    fi
    compose down --volumes
    docker network rm "$NAME-proxy"
    rm -rf "$WORK"
    exit "$status"
  }
  docker network create --internal "$NAME-proxy"
  trap clean EXIT
  deploy
  # As the health check of the container asks it. Another container gets 403.
  answer=$(compose exec -T app wget -q -O - http://127.0.0.1:4000/health)
  [ "$answer" = ok ] || stop "GET /health did not give ok."
  echo "Both images start, and GET /health gives ok."
}

# The digest of the tag in the registry, or nothing when it does not exist. Each other answer is an error, so
# a tag that exists cannot look like a new one. The token can also push, because without this right the
# registry does not say if an image exists. Tokens go to curl through its input, and not as an argument.
digest_of() {
  token=$(printf 'user = "%s:%s"\n' "$GITHUB_ACTOR" "$GH_TOKEN" |
    curl --silent --show-error --fail --config - \
      "https://$registry/token?service=$registry&scope=repository:$owner/$1:pull,push" | jq --raw-output .token)
  is "$token" '[A-Za-z0-9._~=/+-]+' && [ "$token" != null ] || stop "The registry gave no token for $1."
  headers=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
    curl --silent --show-error --head --config - \
      --header 'Accept: application/vnd.oci.image.index.v1+json' \
      --header 'Accept: application/vnd.oci.image.manifest.v1+json' \
      --header 'Accept: application/vnd.docker.distribution.manifest.list.v2+json' \
      --header 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
      "https://$registry/v2/$owner/$1/manifests/$TAG" | tr -d '\r')
  status=$(echo "$headers" | awk 'NR == 1 { print $2 }')
  case "$status" in
    404) ;;
    200)
      digest=$(echo "$headers" | awk 'tolower($1) == "docker-content-digest:" { print $2 }')
      is "$digest" 'sha256:[0-9a-f]{64}' || stop "The registry gave no digest for $1:$TAG."
      echo "$digest"
      ;;
    *) stop "The registry gave the status '$status' for $1:$TAG." ;;
  esac
}

publish() {
  # Both first, so a tag that exists stops the run before the first push.
  for name in koba koba-db; do
    there=$(digest_of "$name")
    [ -z "$there" ] || stop "$name:$TAG exists already, with $there. Nothing was pushed."
  done
  printf %s "$GH_TOKEN" | docker login "$registry" --username "$GITHUB_ACTOR" --password-stdin
  for image in koba:one koba-db:db; do
    name=${image%:*}
    remote=$registry/$owner/$name
    docker tag "koba-image:${image#*:}" "$remote:$TAG"
    docker push "$remote:$TAG"
    digest=$(digest_of "$name")
    # The one that this run pushed, and not the one of another program.
    docker image inspect --format '{{join .RepoDigests "\n"}}' "$remote:$TAG" | grep -Fqx "$remote@$digest" ||
      stop "The digest of $name:$TAG in the registry is not the one of this run."
    echo "$name=$digest" >> "$GITHUB_OUTPUT"
  done
}

verify() {
  for image in "koba@$KOBA" "koba-db@$KOBA_DB"; do
    gh attestation verify "oci://$registry/$owner/$image" --repo "$GITHUB_REPOSITORY" \
      --signer-workflow "$GITHUB_REPOSITORY/.github/workflows/image.yml" --source-ref refs/heads/main \
      --deny-self-hosted-runners
  done
  cat >> "$GITHUB_STEP_SUMMARY" <<END
The images of $TAG, from the commit $COMMIT, for \`linux/arm64\`:

| Setting | Image |
|---|---|
| \`KOBA_IMAGE\` | \`$registry/$owner/koba@$KOBA\` |
| \`KOBA_DB_IMAGE\` | \`$registry/$owner/koba-db@$KOBA_DB\` |
END
}

case "${1:-}" in
  check | build | start | publish | verify) "$1" ;;
  *) stop "Use: image.sh check, build, start, publish, or verify." ;;
esac
