#!/usr/bin/env bash
# Update a native Compose stack only after a verified cold backup.
set -euo pipefail
cd "${PUPLER_INSTALL_DIR:-$(dirname "$0")}"
docker compose run --rm --no-deps -T --entrypoint /usr/bin/test pupler -x /app/pupler-import
./backup.sh
if [[ ${PUPLER_PULL:-1} == 1 ]]; then docker compose pull pupler; fi
docker compose run --rm --no-deps -T --entrypoint /usr/bin/test pupler -x /app/pupler-import
docker compose up -d --wait --wait-timeout 90 pupler
echo "Pupler is healthy."
