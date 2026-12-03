#!/usr/bin/env bash
# test-rollback-guard.sh — Karte 2632: assert_rollback_safe sperrt den Rueckweg nur nach einer contract-Migration
# (oder nach Unbekanntem); nach rein vertraeglichen Migrationen bleibt Zurueckschalten erlaubt.
# Die DB-Abfragen sind hier Attrappen; die SQL-Abfrage von migrationen_ohne_rueckweg wurde gegen die app-PROD-DB gelesen.
#
# Aufruf:  ./test-rollback-guard.sh [pfad-zu-tui-build-logic.sh]
set -uo pipefail
SKRIPT="${1:-$(dirname "$0")/tui-build-logic.sh}"
[ -r "$SKRIPT" ] || { echo "nicht lesbar: $SKRIPT" >&2; exit 2; }
FEHLER=0
pruefe() { if [ "$2" = "$3" ]; then printf '  ok   %s\n' "$1";
           else printf '  FEHL %s\n       erwartet: %s\n       erhalten: %s\n' "$1" "$2" "$3"; FEHLER=1; fi }
eval "$(awk '/^assert_rollback_safe\(\) \{/,/^\}/' "$SKRIPT")"
export GREEN='' YELLOW='' RED='' BLUE='' NC=''

get_migration_marker() { echo "$T_M"; }
get_db_migration_rank() { echo "$T_C"; }
migrationen_ohne_rueckweg() { echo "$T_N"; }
g() { assert_rollback_safe prod 2>/dev/null; echo $?; }

T_M=10 T_C=10 T_N=;  pruefe "keine Migration seit Marker -> erlaubt" 0 "$(g)"
T_M=10 T_C=12 T_N=0; pruefe "nur vertraegliche Migrationen -> erlaubt" 0 "$(g)"
T_M=10 T_C=12 T_N=1; pruefe "contract-Migration seit Marker -> gesperrt" 1 "$(g)"
T_M=10 T_C=12 T_N=;  pruefe "Abfrage scheitert -> gesperrt" 1 "$(g)"
T_M="" T_C=12 T_N=0; pruefe "Marker fehlt -> fail-open wie bisher" 0 "$(g)"
T_M="" T_C=12 T_N=0 MIGRATION_GUARD_STRICT=true; export MIGRATION_GUARD_STRICT; pruefe "Marker fehlt, STRICT -> gesperrt" 1 "$(g)"
unset MIGRATION_GUARD_STRICT

if [ "$FEHLER" -eq 0 ]; then echo "alle Tests gruen"; else echo "TESTS FEHLGESCHLAGEN"; exit 1; fi
