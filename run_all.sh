#!/usr/bin/env bash
# Полный прогон проекта с чистого состояния в контейнере Greenplum.
# Использование: ./run_all.sh [имя_контейнера]
set -euo pipefail

CONTAINER="${1:-greenplum-container}"
DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="$DIR/output"
mkdir -p "$OUT"

docker exec "$CONTAINER" rm -rf /tmp/dwh_sql
docker cp "$DIR/sql" "$CONTAINER":/tmp/dwh_sql
docker exec "$CONTAINER" chown -R gpadmin /tmp/dwh_sql

run() {  # run <db> <file>
  docker exec -u gpadmin "$CONTAINER" bash -lc \
    "source /usr/local/gpdb/greenplum_path.sh && psql -X -v ON_ERROR_STOP=1 -d $1 -f /tmp/dwh_sql/$2"
}

run postgres        00_create_database.sql
run sales_marketing 01_ddl.sql
run sales_marketing 02_stg_load.sql
run sales_marketing 03_dds_load.sql
run sales_marketing 04_cdm_load.sql
run sales_marketing 05_optimization.sql > "$OUT/05_optimization.out"
run sales_marketing 06_reports.sql      > "$OUT/06_reports.out"
run sales_marketing 07_checks.sql       > "$OUT/07_checks.out"

echo "Done. Results: $OUT"
grep -E 'PASS|FAIL' "$OUT/07_checks.out"
