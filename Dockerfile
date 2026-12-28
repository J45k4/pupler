FROM debian:trixie-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git && rm -rf /var/lib/apt/lists/*
WORKDIR /build
COPY flexscript.lock ./
COPY flex/setup.sh flex/setup.sh
RUN ./flex/setup.sh --download-seed
COPY pupler.flex ./
COPY flex ./flex
RUN ./flex/build.sh build

# The SDK's WebAuthn implementation needs fido_cred_set_attobj (libfido2 1.15+).
FROM debian:trixie-slim
ARG version=dev
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    ca-certificates curl libsodium23 libssl3t64 libsqlite3-0 libfido2-1 tini tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -m 0700 -o 10001 -g 10001 /data
WORKDIR /app
COPY --from=build /build/dist/pupler-server /build/dist/pupler-import /build/dist/pupler-cli ./
COPY run.sh ./
ENV PUPLER_VERSION=$version PORT=5995 BIND_ADDRESS=0.0.0.0 DATA_PATH=/data
VOLUME ["/data"]
USER 10001:10001
EXPOSE 5995
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
    CMD curl -fsS --noproxy '*' "http://127.0.0.1:$PORT/health" || exit 1
ENTRYPOINT ["/usr/bin/tini", "--", "/app/run.sh"]
