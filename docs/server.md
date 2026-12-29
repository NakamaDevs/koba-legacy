# Run Koba on a server

This guide puts Koba on a server with Docker Compose, behind a reverse proxy with HTTPS. Then the pages are available
when your computers sleep. The rules are in [K37](specs/k37-run-on-a-server.md), and the ones of the sign-in in
[K36](specs/k36-sign-in-to-the-server.md). All names in this guide are invented.

The server reads GitHub and Linear, and it shows the state of your computers. It starts no agent and no program. For
this work, use the Koba on your computer.

## What you need

- A server with Docker 28 or later and Docker Compose 2.38 or later.
- A reverse proxy with a public certificate for the name of Koba, such as `koba.example.com`. The proxy is in a Docker
  network.
- An OpenID provider with the code flow and `RS256`.
- Two images from a registry, one of Koba and one of its database. See below.

**The images.** A person who can write to this repository publishes the images of a release with one command. It works
only for a stable release, on a computer of GitHub, and never changes a tag that exists:

```sh
gh workflow run image.yml -f tag=v0.28.0
```

It publishes `ghcr.io/nakamadevs/koba` and `ghcr.io/nakamadevs/koba-db` for `linux/arm64`. The summary of the run shows
the digest of each one. A deploy uses the digest and not the tag. Before the deploy, check that this workflow made both
images. Sign in to `ghcr.io` first, also for a public image:

```sh
gh attestation verify oci://ghcr.io/nakamadevs/koba@sha256:... --repo NakamaDevs/koba \
  --signer-workflow NakamaDevs/koba/.github/workflows/image.yml \
  --source-ref refs/heads/main --deny-self-hosted-runners
gh attestation verify oci://ghcr.io/nakamadevs/koba-db@sha256:... --repo NakamaDevs/koba \
  --signer-workflow NakamaDevs/koba/.github/workflows/image.yml \
  --source-ref refs/heads/main --deny-self-hosted-runners
```

GitHub makes a new package private. Then the server needs `docker login ghcr.io` with a token that can only read
packages, or an owner of the organization makes both packages public. A public package cannot become private again.

For your own registry, or for `linux/amd64`, build both from the [`Dockerfile`](../Dockerfile). The other examples of this
guide use such a registry:

```sh
docker buildx build --platform linux/arm64,linux/amd64 --target app --tag registry.example.com/koba:0.28.0 --push .
docker buildx build --platform linux/arm64,linux/amd64 --target db --tag registry.example.com/koba-db:0.28.0 --push .
```

Each command shows the digest of its image, `sha256:...`.

## 1. The files

Make a folder on the server, and copy [`compose.yaml`](../deploy/compose.yaml) and [`back.sh`](../deploy/back.sh) from
`deploy/` into it. In the same folder, write the settings to a file with the name `.env`. Only you can read it:

```sh
umask 077
touch .env
```

**Write each value between two `'`,** for example `KOBA_OPENID_CLIENT_SECRET='ab$cd#e'`. Without them, Compose changes a
value that has a `$` or a `#`, and shows no error: `ab$cd#e` becomes `ab#e`. Then the sign-in fails. A value itself must
have no `'`.

## 2. The settings

Each setting is necessary, except `LINEAR_API_KEY`. If one is missing or empty, Compose names it and changes nothing.

| Setting | What it has |
|---|---|
| `KOBA_IMAGE` | The image of Koba with its digest: `ghcr.io/nakamadevs/koba@sha256:...` |
| `KOBA_DB_IMAGE` | The image of the database with its digest: `ghcr.io/nakamadevs/koba-db@sha256:...` |
| `KOBA_PRIVATE_SITE_PEERS` | The exact IP address of the proxy on its network, such as `172.20.0.2`. Put a comma between two addresses. Koba refuses each other client. Set it before the update |
| `KOBA_PROXY_NETWORK` | The Docker network of your proxy. It must exist. `docker network ls` shows it |
| `KOBA_DB_PASSWORD` | The password of the database, only with letters and digits: `openssl rand -hex 32` |
| `SECRET_KEY_BASE` | A random text of at least 64 bytes: `openssl rand -hex 64` |
| `PHX_HOST` | The name of Koba, such as `koba.example.com`, without `https://`, a port, or a path |
| `KOBA_OPENID_ISSUER` | The address of your provider, exactly as its `issuer`: `https://id.example.com/realms/example` |
| `KOBA_OPENID_SUBJECT` | Your fixed subject ID (`sub`) at the provider. Not a name or an email address |
| `KOBA_OPENID_CLIENT_ID` | The client of Koba at the provider |
| `KOBA_OPENID_CLIENT_SECRET` | The secret of this client |
| `GITHUB_TOKEN` | A token that can only read. See below |
| `KOBA_CONFIG_JSON` | The projects: the text of `koba.json`. See below |
| `LINEAR_API_KEY` | Optional. A key of Linear that can only read |

**The token of GitHub.** Make a fine-grained token for your account. Select your repositories, and give it only
"Read-only" for Contents, Issues, Metadata, and Pull requests. Koba cannot see which rights a token has, so look at
them before you use it.

With this token, Koba cannot read two things of a private repository. A fine-grained token cannot read checks, so its
pull requests say "checks not known". These rights do not include the project board, so the cycle of its tickets is
"not known", and all its open tickets stay on the page.

**The client of the provider.** Make a client with the code flow, a secret, and `RS256`. Its only address for the
return is `https://koba.example.com/sign-in/callback`. The client must accept its secret with `client_secret_basic`.
With only `client_secret_post`, each sign-in fails.

**The projects.** Use the text of the `koba.json` on your computer, or start with this one. As each value of
`.env`, it is between two `'`.

```sh
KOBA_CONFIG_JSON='{
  "schema_version": 1,
  "github_owners": ["example"],
  "repositories": [{"repository": "example/app"}]
}'
```

The server reads only the accounts in `github_owners`. The page Repositories shows the entries of `repositories`. When
the text has an error, the page says what to correct, and the last good projects stay. After a change, deploy again.

## 3. The proxy

Koba has the name `koba` and the port 4000 on the network of the proxy. It opens no port of the server. The proxy must:

- send `https://koba.example.com` to `http://koba:4000`, with the same `Host`;
- set `X-Forwarded-Proto` to `https`;
- pass WebSocket connections.

Use the name `koba` there, and not `app`. Compose also gives Koba the name `app` on this network, because its service has
this name. If another project on the same network looks for its own `app`, its requests can go to Koba. Koba shows them no
data, but that project can fail. Then give its service another name.

With Caddy, this is all of it:

```text
koba.example.com {
	reverse_proxy koba:4000
}
```

With Traefik, write the labels in a second file, `compose.override.yaml`, next to the first one. The names of the
entry point and of the certificate resolver are the ones of your Traefik:

```yaml
services:
  app:
    labels:
      traefik.enable: "true"
      traefik.docker.network: ${KOBA_PROXY_NETWORK}
      traefik.http.routers.koba.rule: Host(`${PHX_HOST}`)
      traefik.http.routers.koba.entrypoints: websecure
      traefik.http.routers.koba.tls.certresolver: example
      traefik.http.services.koba.loadbalancer.server.port: "4000"
```

Compose and `back.sh` read this second file by themselves.

## 4. The first deploy

```sh
docker compose up --detach --wait
```

This starts the database, makes a backup, makes the tables, and starts Koba. The command ends when Koba is healthy.
Open `https://koba.example.com`, press "Sign in", and use your account of the provider.

When something is wrong, these commands show why:

```sh
docker compose ps --all
docker compose logs app migrate backup
```

## 5. A new version

1. Read the changes of the version in [CHANGELOG.md](../CHANGELOG.md).
2. Change `KOBA_IMAGE` to the digest of the new version, and only this setting. Write the old one down.
3. Deploy:

   ```sh
   docker compose up --detach --wait
   ```

Compose stops the old Koba, makes a backup, and runs the new migrations. The new version starts only when both were
good. For some seconds, the pages do not answer. If the backup or the migration fails, no Koba runs. Then look at the
log, correct the cause, and deploy again, or go back.

## 6. The backups

Each deploy makes a backup before the migration, and Koba keeps the newest 10. The name has the time in UTC and the
start of the SHA-256 of the file. To show them, and to make one now:

```sh
sh back.sh
docker compose run --rm --no-deps backup
```

The backups are on the disk of the server, so a lost disk loses them too. Copy the newest one to another computer,
and keep it private, because it has the data of Koba:

```sh
docker compose run --rm -T --no-deps --entrypoint cat backup koba-20270102T030405Z-0123456789ab.dump > koba-20270102T030405Z-0123456789ab.dump
```

## 7. The way back

`back.sh` goes back to an image and to a backup. Use the image of the old version, and the backup that the deploy of
the new version made. This is the newest one directly after the deploy:

```sh
sh back.sh
sh back.sh registry.example.com/koba@sha256:... koba-20270102T030405Z-0123456789ab.dump
```

- It checks both arguments, stops Koba, makes a backup of the present state, restores, and starts the image.
- A backup that is damaged or not complete changes nothing. Then the Koba of before starts again.
- What Koba stored after the backup is not there any more. Maybe you must sign in or add a computer again.
- **Change `KOBA_IMAGE` in `.env` to the old image after it.** The next deploy uses the settings.

If the connection to the server ends, or you press Ctrl-C, the moment decides:

- Before the restore starts, the Koba of before starts again.
- After it started, `back.sh` goes on to its end without your terminal: it restores, runs the migrations, and starts the
  image.

Sign in to the server again, wait some minutes, and look with `docker compose ps`. If the server itself stopped, or
something ended `back.sh` with force, it cannot go on. Then no `app` runs. Use the same command of `back.sh` again.

To restore only the data, use the present image and a backup.

## 8. Add a computer

1. Open Computers on the server, press "Add a computer", and write a name.
2. On the computer, write `https://koba.example.com` as the `server` in `~/.koba/connector.json`.
3. Use the code with the commands of [README.md](../README.md#show-another-computer).

## Dokploy

Make a service of the type Compose with the text of `compose.yaml`, and write the settings in Environment.

- `KOBA_PROXY_NETWORK` is `dokploy-network`. Write the labels of Traefik in the text of the service.
- Dokploy writes the text and the settings to its own folder on the server, as `docker-compose.yml` and `.env`.
  `docker compose ls` shows the name of the project and this file.
- **Copy [`back.sh`](../deploy/back.sh) into this folder.** It works only next to these two files. Do not copy
  `compose.yaml` there, because Compose then uses it and not the file of Dokploy.
- **Each deploy of Dokploy removes `back.sh`,** because it makes the folder new. So copy it again after each deploy, and
  go to the folder again.
- Dokploy gives its own name to the project. Before you use `back.sh` or a command of this guide on the server, go to
  the folder, and write this name in the environment: `export COMPOSE_PROJECT_NAME=example-koba-a1b2c3`.
- **After the way back, also change `KOBA_IMAGE` in the Environment of Dokploy.** The next deploy of Dokploy writes its
  own settings, and starts the newer version again.

## More

- **A new password of the database.** A new `KOBA_DB_PASSWORD` does not change the database that exists, and the next
  deploy then stops at the backup. Change the database first, and then the setting. The command asks for the password:

  ```sh
  docker compose exec db psql -U koba -d koba -c '\password'
  ```

- **End all sessions.** Change `SECRET_KEY_BASE`, and deploy.
- `GET /health` gives `ok` when the pages answer. It does not check the database.
- A person who can use Docker on the server can read the settings.
- The image does not change by itself. Look for new versions, because they also have the corrections of its packages.
- `docker compose down` stops all and keeps the data. **`docker compose down --volumes` deletes the database and all
  backups.**
