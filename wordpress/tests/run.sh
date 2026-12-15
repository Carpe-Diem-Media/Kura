#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# No ports, external network, host database, persistent data or vgnova access.
db=$(docker run --rm -d --network none --tmpfs /var/lib/mysql -e MARIADB_ALLOW_EMPTY_ROOT_PASSWORD=1 -e MARIADB_DATABASE=kura_fixture mariadb:10.11)
cleanup() {
  docker stop -t 2 "$db" >/dev/null
  for attempt in {1..50}; do
    if ! docker container inspect "$db" >/dev/null 2>&1; then return 0; fi
    sleep 0.1
  done
  echo "Fixture database cleanup failed" >&2
  exit 1
}
trap cleanup EXIT
for attempt in {1..60}; do
  if docker exec "$db" healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1; then break; fi
  sleep 1
done
if [[ ${1:-} == woo ]]; then
  test -f "${KURA_WOO_DIR:?Set KURA_WOO_DIR to the extracted WooCommerce 11.3.1 directory}/woocommerce.php"
  docker run --rm -i -e KURA_BRIDGE --network "container:$db" -v "$PWD:/proof:ro" -w /usr/src/wordpress \
    -v "$KURA_WOO_DIR:/usr/src/wordpress/wp-content/plugins/woocommerce:ro" \
    wordpress:7.2-php8.5-apache bash -ec '
      php /proof/tests/covers.php >&2
      php /proof/tests/woo.php install
      for mode in disabled invalid enabled; do
        php /proof/tests/development.php "$mode"
      done
      php /proof/tests/woo.php test'
  exit
fi
docker run --rm -i --network "container:$db" -v "$PWD:/proof:ro" -w /usr/src/wordpress \
  wordpress:6.8.3-php8.2-apache php /proof/tests/proof.php
