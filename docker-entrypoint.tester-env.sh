#!/usr/bin/env bash
# Runtime entrypoint for tester-env-axelor.
#
# Derives from axelor-docker aos-ce/8/docker-entrypoint.sh, but only does what
# this deployment needs: rewrite the packaged axelor-config.properties from env,
# wait for PostgreSQL, create the unaccent extension, then exec Tomcat.
set -euo pipefail

PGHOST="${PGHOST:-db}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-axelor}"
PGPASSWORD="${PGPASSWORD:-axelor}"
PGDATABASE="${PGDATABASE:-axelor}"

APP_MODE="${APP_MODE:-dev}"
APP_LANGUAGE="${APP_LANGUAGE:-en}"
APP_DEMO_DATA="${APP_DEMO_DATA:-true}"
APP_LOAD_APPS="${APP_LOAD_APPS:-all}"
LOG_LEVEL="${LOG_LEVEL:-INFO}"

if [ -n "${JAVA_XMS:-}" ]; then
  CATALINA_OPTS="${CATALINA_OPTS:-} -Xms${JAVA_XMS}"
fi
if [ -n "${JAVA_XMX:-}" ]; then
  CATALINA_OPTS="${CATALINA_OPTS:-} -Xmx${JAVA_XMX}"
fi
export CATALINA_OPTS

PROP_FILE="${CATALINA_HOME}/webapps/ROOT/WEB-INF/classes/axelor-config.properties"

find_and_replace() {
  local prop="$1" value="$2"
  if [ ! -f "$PROP_FILE" ]; then
    return
  fi
  if grep -q "^${prop}" "$PROP_FILE"; then
    # Escape the replacement for sed's s||| delimiter.
    local escaped
    escaped=$(printf '%s' "$value" | sed -e 's/[&|\\]/\\&/g')
    sed -i "s|^${prop}.*|${prop} = ${escaped}|" "$PROP_FILE"
  else
    printf '\n%s = %s\n' "$prop" "$value" >> "$PROP_FILE"
  fi
}

update_properties() {
  echo "==> configuring app:properties"
  find_and_replace "db.default.driver" "org.postgresql.Driver"
  find_and_replace "db.default.ddl" "update"
  find_and_replace "db.default.url" "jdbc:postgresql://${PGHOST}:${PGPORT}/${PGDATABASE}"
  find_and_replace "db.default.user" "${PGUSER}"
  find_and_replace "db.default.password" "${PGPASSWORD}"
  find_and_replace "hibernate.hikari.maximumPoolSize" "50"
  find_and_replace "hibernate.hikari.idleTimeout" "600000"
  find_and_replace "hibernate.search.backend.directory.type" "none"
  find_and_replace "logging.level.com.axelor" "${LOG_LEVEL}"
  find_and_replace "application.mode" "${APP_MODE}"
  find_and_replace "application.locale" "${APP_LANGUAGE}"
  find_and_replace "data.import.demo-data" "${APP_DEMO_DATA}"
  # AppServerStartListener only installs apps (and their apps/demo-data CSVs)
  # when studio.apps.install is set; "all" installs every inactive app.
  find_and_replace "studio.apps.install" "${APP_LOAD_APPS}"
  find_and_replace "data.upload.dir" "${APP_DATA_BASE_DIR}/attachments"
  find_and_replace "data.upload.temp-dir" "${APP_DATA_BASE_DIR}/temps"
  find_and_replace "data.export.dir" "${APP_DATA_BASE_DIR}/exports"
  find_and_replace "reports.design-dir" "/opt/axelor/reports"
  find_and_replace "quartz.enable" "false"
}

wait_for_postgres() {
  local retries="${1:-60}"
  until pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; do
    retries=$((retries - 1))
    if [ "$retries" -le 0 ]; then
      echo "==> ERROR: PostgreSQL at ${PGHOST}:${PGPORT} is not reachable" >&2
      exit 1
    fi
    echo "==> waiting for postgres (${retries} attempts left)"
    sleep 2
  done
  echo "==> postgres ready"
}

init_postgres() {
  if [ -z "$(PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
        -tAc "SELECT extname FROM pg_extension WHERE extname = 'unaccent'")" ]; then
    echo "==> creating unaccent extension"
    PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
      -v ON_ERROR_STOP=1 -c "CREATE EXTENSION IF NOT EXISTS unaccent" >/dev/null
  fi
}

update_properties
wait_for_postgres
init_postgres

echo "==> starting Tomcat"
exec "$@"
