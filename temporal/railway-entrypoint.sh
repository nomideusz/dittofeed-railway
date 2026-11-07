#!/bin/bash
# Moves deploys made before Temporal 1.29 onto the postgres12 driver, then
# hands over to the stock auto-setup entrypoint.
#
# Until November 2026 this template ran Temporal 1.22 with DB=postgresql: the
# "postgres" plugin with standard visibility. Temporal removed standard
# visibility in 1.24, and the 1.29 auto-setup refuses DB=postgresql. The main
# store's schema is the same under both plugins, so auto-setup upgrades it in
# place. The visibility database is not: standard visibility's
# executions_visibility table has no search_attributes column, and the v12
# migrations can't run on top of it. So, once:
#   - the main store is copied to ${DBNAME}_v122, a rollback point
#     (skipped above 1 GB to spare the volume);
#   - the old visibility database is renamed to ${VISIBILITY_DBNAME}_v122;
#   - auto-setup then creates a fresh advanced-visibility database.
# Running workflows keep running: their state is in the main store. Dittofeed
# never lists or searches workflows, so the new visibility database starting
# empty changes nothing it does. Drop the two _v122 databases once you are
# happy with the upgrade.
set -eu -o pipefail

case "${DB:-}" in
  postgresql | postgres)
    echo "railway-entrypoint: DB=${DB} is the pre-1.24 driver; using postgres12"
    export DB=postgres12
    ;;
esac

if [[ "${DB:-}" == postgres12 || "${DB:-}" == postgres12_pgx ]]; then
  : "${DBNAME:=temporal}"
  : "${VISIBILITY_DBNAME:=temporal_visibility}"
  export PGHOST="${POSTGRES_SEEDS}" PGPORT="${DB_PORT:-5432}" PGUSER="${POSTGRES_USER}" \
         PGPASSWORD="${POSTGRES_PWD}" PGDATABASE=postgres PGCONNECT_TIMEOUT=10

  q() { psql -XtAq -v ON_ERROR_STOP=1 "$@"; }
  lit() { printf "'%s'" "${1//\'/\'\'}"; }
  db_exists() { [[ "$(q -c "select 1 from pg_database where datname = $(lit "$1")")" == 1 ]]; }
  others() { q -c "select count(*) from pg_stat_activity where datname in ($(lit "$DBNAME"), $(lit "$VISIBILITY_DBNAME")) and pid <> pg_backend_pid()"; }

  for _ in $(seq 1 60); do pg_isready -q && break; sleep 2; done

  if db_exists "$VISIBILITY_DBNAME" && [[ "$(q -d "$VISIBILITY_DBNAME" -c "
        select count(*) from information_schema.columns
        where table_schema = 'public' and table_name = 'executions_visibility'")" != 0 ]] \
      && [[ "$(q -d "$VISIBILITY_DBNAME" -c "
        select count(*) from information_schema.columns
        where table_schema = 'public' and table_name = 'executions_visibility'
          and column_name = 'search_attributes'")" == 0 ]]; then
    echo "railway-entrypoint: ${VISIBILITY_DBNAME} uses standard visibility; migrating"

    # The previous deployment (Temporal 1.22) may still hold connections
    # while Railway swaps it out. Give it two minutes, then close them.
    for _ in $(seq 1 60); do [[ "$(others)" == 0 ]] && break; sleep 2; done
    # Both statements need the database to themselves; an old server that
    # reconnects between the kick and the statement just costs a retry.
    exclusive() {
      local i
      for i in $(seq 1 10); do
        q -c "select pg_terminate_backend(pid) from pg_stat_activity
              where datname in ($(lit "$DBNAME"), $(lit "$VISIBILITY_DBNAME")) and pid <> pg_backend_pid()" >/dev/null
        q -c "$1" && return 0
        sleep 1
      done
      return 1
    }

    suffix=_v122
    if db_exists "${DBNAME}${suffix}" || db_exists "${VISIBILITY_DBNAME}${suffix}"; then
      suffix="_v122_$(date +%s)"
    fi

    size=$(q -c "select pg_database_size($(lit "$DBNAME"))")
    if (( size < 1024 * 1024 * 1024 )); then
      echo "railway-entrypoint: copying ${DBNAME} ($(( size / 1024 / 1024 )) MB) to ${DBNAME}${suffix}"
      exclusive "create database \"${DBNAME}${suffix}\" template \"${DBNAME}\""
    else
      echo "railway-entrypoint: ${DBNAME} is $(( size / 1024 / 1024 )) MB; not copying it"
    fi
    exclusive "alter database \"${VISIBILITY_DBNAME}\" rename to \"${VISIBILITY_DBNAME}${suffix}\""
    echo "railway-entrypoint: old visibility kept as ${VISIBILITY_DBNAME}${suffix}; auto-setup creates a new one"
  fi
fi

exec /etc/temporal/entrypoint.sh "$@"
