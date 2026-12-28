# Two images from one file: `app` is Koba, and `db` is its PostgreSQL. deploy/compose.yaml uses both.
# See docs/specs/k37-run-on-a-server.md. Each digest is the one for linux/arm64 and linux/amd64 together.
#
#   docker build --target app .
#   docker build --target db .

FROM hexpm/erlang:28.5.0.10-alpine-3.25.1@sha256:908cb7aa1f1e326f6b05f289aca3cdca53c4669a0a5dd6a21efb8124f5e66f23 AS build

RUN apk add --no-cache git=2.56.1-r0

ADD --checksum=sha256:ca481510feb6dabc875bba43e44b25c7abafa53bd7a103639851b7aeace8a022 \
    https://github.com/elixir-lang/elixir/releases/download/v1.19.5/elixir-otp-28.zip /tmp/elixir.zip
RUN mkdir /opt/elixir && unzip -q /tmp/elixir.zip -d /opt/elixir && rm /tmp/elixir.zip

# `+JMsingle` lets Erlang also work in the emulator that builds for the other platform.
ENV PATH=/opt/elixir/bin:$PATH LANG=C.UTF-8 MIX_ENV=prod MIX_OS_DEPS_COMPILE_PARTITION_COUNT=4 \
    ERL_FLAGS="+JMsingle true"
RUN mix local.hex 2.5.1 --force && mix local.rebar --force

WORKDIR /src
COPY mix.exs mix.lock ./
COPY config/config.exs config/prod.exs config/
RUN mix deps.get --only prod --check-locked
RUN mix deps.compile
RUN mix assets.setup

# Koba reads priv/work when it compiles, and app.js needs the hooks that the compiler writes.
COPY lib lib
COPY priv priv
RUN mix compile --warnings-as-errors
COPY assets assets
RUN mix assets.deploy
COPY config/runtime.exs config/
# The server starts no program, so the scripts of the work and the tools of Erlang stay out. The rights of a
# file do not come from the computer that builds.
RUN mix release --path /release \
    && cd /release/lib/koba-*/priv && rm -r work run.pl repo/seeds.exs \
    && rm /release/bin/*.bat /release/releases/*/*.bat /release/releases/*/iex \
    && chmod -R u=rwX,go=rX /release \
    && cd /release/erts-*/bin \
    && rm -f ct_run dialyzer erl_call erlc escript start start_erl.src start.src typer


FROM postgres:18.7-alpine3.25@sha256:8b91ad9fee480dd9c050dd82285299bd6922db2a7cf19afb00fdb936ec561ce5 AS db

# The corrected packages. `db` starts as `postgres`, so it does not need gosu.
RUN apk add --no-cache busybox=1.38.0-r13 busybox-binsh=1.38.0-r13 ssl_client=1.38.0-r13 krb5-libs=1.22.5-r0 \
    && rm /usr/local/bin/gosu
USER postgres


FROM alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS app

RUN apk add --no-cache busybox=1.38.0-r13 busybox-binsh=1.38.0-r13 ssl_client=1.38.0-r13 \
        libstdc++=15.2.0-r9 libncursesw=6.6_p20261114-r0 \
    && adduser -D -H -u 10001 -h /tmp koba

COPY --from=build /release /app

# Koba writes only to /tmp. The distribution of Erlang is off, and a dump of a crash would have the secrets.
ENV LANG=C.UTF-8 HOME=/tmp PHX_SERVER=true PORT=4000 \
    RELEASE_TMP=/tmp RELEASE_DISTRIBUTION=none ERL_CRASH_DUMP_BYTES=0

USER 10001:10001
WORKDIR /tmp
EXPOSE 4000
HEALTHCHECK --interval=10s --timeout=5s --start-period=60s --start-interval=2s --retries=3 \
    CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:4000/health"]
CMD ["/app/bin/koba", "start"]
