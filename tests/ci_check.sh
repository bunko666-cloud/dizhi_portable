#!/usr/bin/env bash
# Functional check for dizhi_portable on one PostgreSQL major version (used by GitHub Actions and locally).
# Installs the extension three ways (plain SQL, filesystem CREATE EXTENSION, pg_tle) and runs:
#   1) Self-contained functional + catalog + Generated Column + Expression Index suite (tests/verify_portable.sql, 171 cases)
#   2) Clean uninstall verification
set -euo pipefail
: "${PG:?set PG to the PostgreSQL major version}"
PG=$PG
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT=${1:-ci-results}
mkdir -p "$OUT"
BIN=/usr/lib/postgresql/$PG/bin
EXTDIR=$("$BIN/pg_config" --sharedir)/extension
PORT=${PGPORT:-55432}
WORK=${WORKDIR:-$(mktemp -d)}
mkdir -p "$WORK"
DATA="$WORK/pgdata_$PG"
RUNUSER=$(id -un)
SUDO=""; [ "$(id -u)" -eq 0 ] || SUDO="sudo"

cleanup() {
  "$BIN/pg_ctl" -D "$DATA" stop -m fast >/dev/null 2>&1 || true
  if [ -f "$WORK/dizhi_portable.control.saved" ]; then
    $SUDO mv "$WORK/dizhi_portable.control.saved" "$EXTDIR/dizhi_portable.control" 2>/dev/null || true
  fi
}
trap cleanup EXIT

"$BIN/initdb" -D "$DATA" -E UTF8 --locale=C.UTF-8 --auth=trust > "$OUT/initdb.log" 2>&1
"$BIN/pg_ctl" -D "$DATA" -l "$OUT/postgres.log" -w \
  -o "-p $PORT -k $WORK -c listen_addresses='' -c shared_preload_libraries=pg_tle" start >/dev/null
PSQL="$BIN/psql -X -q -h $WORK -p $PORT"
$PSQL -d postgres -Atc "SELECT version()"
$PSQL -d postgres -Atc "SELECT 1 FROM pg_roles WHERE rolname = '$RUNUSER'" | grep -q 1 || \
  $PSQL -d postgres -c "CREATE ROLE \"$RUNUSER\" SUPERUSER LOGIN"

$SUDO cp "$ROOT/dizhi_portable.control" "$ROOT"/sql/dizhi_portable--*.sql "$EXTDIR/"

fail=0
printf "pg\tmode\tinstall\tverify_rc\tuninstall\tresult\n" > "$OUT/ci_summary.tsv"
for m in plain fs tle; do
  db="ci_$m"
  $PSQL -d postgres -c "DROP DATABASE IF EXISTS $db" -c "CREATE DATABASE $db" > /dev/null
  L="$OUT/install_$m.log"
  irc=0
  case $m in
    plain)
      {
        $PSQL -d $db -v ON_ERROR_STOP=1 -c "CREATE SCHEMA dizhi_portable"
        $PSQL -d $db -v ON_ERROR_STOP=1 -c "SET search_path = dizhi_portable, public;" -f "$ROOT/sql/dizhi_portable--0.1.0.sql"
      } > "$L" 2>&1 || irc=$?
      ;;
    fs)
      $PSQL -d $db -v ON_ERROR_STOP=1 -c "CREATE SCHEMA dizhi_portable" \
        -c "CREATE EXTENSION dizhi_portable SCHEMA dizhi_portable" > "$L" 2>&1 || irc=$?
      ;;
    tle)
      $SUDO mv "$EXTDIR/dizhi_portable.control" "$WORK/dizhi_portable.control.saved"
      { $PSQL -d $db -v ON_ERROR_STOP=1 -c "CREATE EXTENSION pg_tle" \
          -f "$ROOT/sql/dizhi_portable_pgtle.sql" -c "CREATE SCHEMA dizhi_portable" \
          -c "CREATE EXTENSION dizhi_portable SCHEMA dizhi_portable"; } > "$L" 2>&1 || irc=$?
      $SUDO mv "$WORK/dizhi_portable.control.saved" "$EXTDIR/dizhi_portable.control"
      ;;
  esac

  vrc=0
  $PSQL -d $db -v schema=dizhi_portable -f "$ROOT/tests/verify_portable.sql" > "$OUT/verify_$m.log" 2>&1 || vrc=$?
  if [ "$vrc" -eq 0 ]; then
    if ! grep -Eq '^ *171 *\| *171 *\| *0 *$' "$OUT/verify_$m.log"; then
      vrc=2
    fi
  fi

  urc=0
  case $m in
    plain)
      $PSQL -d $db -v ON_ERROR_STOP=1 -c "DROP SCHEMA dizhi_portable CASCADE" > "$OUT/uninstall_$m.log" 2>&1 || urc=$?
      ;;
    fs)
      $PSQL -d $db -v ON_ERROR_STOP=1 -c "DROP EXTENSION dizhi_portable; DROP SCHEMA dizhi_portable;" > "$OUT/uninstall_$m.log" 2>&1 || urc=$?
      ;;
    tle)
      { $PSQL -d $db -v ON_ERROR_STOP=1 -c "DROP EXTENSION dizhi_portable; DROP SCHEMA dizhi_portable;" \
          -c "SELECT pgtle.uninstall_extension('dizhi_portable')"; } > "$OUT/uninstall_$m.log" 2>&1 || urc=$?
      ;;
  esac

  inst=ok; [ "$irc" -eq 0 ] || inst="FAIL(rc=$irc)"
  uninst=ok; [ "$urc" -eq 0 ] || uninst="FAIL(rc=$urc)"
  res=PASS
  if [ "$irc" -ne 0 ] || [ "$vrc" -ne 0 ] || [ "$urc" -ne 0 ]; then
    res=FAIL; fail=1
    echo "--- FAILURE LOG PG $PG mode $m ---"
    tail -n 40 "$OUT/install_$m.log" "$OUT/verify_$m.log" "$OUT/uninstall_$m.log" || true
  fi
  printf "%s\t%s\t%s\t%s\t%s\t%s\n" "$PG" "$m" "$inst" "$vrc" "$uninst" "$res" >> "$OUT/ci_summary.tsv"
  echo "PG $PG mode $m: install=$inst verify_rc=$vrc uninstall=$uninst -> $res"
done
cat "$OUT/ci_summary.tsv"
exit $fail
