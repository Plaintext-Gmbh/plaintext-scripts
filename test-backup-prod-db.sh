#!/bin/bash
# shellcheck disable=SC2034  # Farben, DEPLOY_SERVER, IMAGE_NAME, DB_NAME liest die per eval geladene backup_prod_db()
# Testaufbau fuer backup_prod_db() aus tui-build-logic.sh (Karte 955).
# Aufruf: ./test-backup-prod-db.sh tui-build-logic.sh
# ssh und docker sind Attrappen; das ssh-Kommando wird lokal in einer Shell ausgefuehrt, damit
# Umleitung, && und Quoting genau so wirken wie auf dem NAS. Prueft die vier Faelle, die den
# Fehler von Karte 955 ausmachen: echter Dump, fehlender Container, leere Ausgabe trotz rc=0,
# und die Aufbewahrung.
# damit Umleitung, && und Quoting genau so wirken wie auf dem NAS.
BLUE=''; GREEN=''; RED=''; YELLOW=''; NC=''
TESTDIR=$(mktemp -d)
DEPLOY_PATH="$TESTDIR/deploy"; DEPLOY_SERVER=attrappe
IMAGE_NAME=plaintext-app; DB_NAME=plaintext

ssh() { shift; bash -c "$*"; }          # $1 = Server, Rest = Kommando
sudo() { "$@"; }
export -f sudo 2>/dev/null

# docker-Attrappe: Verhalten wird ueber DOCKER_MODUS gesteuert
docker() {
    case "$DOCKER_MODUS" in
        ok)     printf '\x1f\x8b\x08\x00'; head -c 5000 /dev/zero | tr '\0' 'x' ;;  # >1024 Byte
        fehlt)  echo "Error response from daemon: No such container" >&2; return 1 ;;
        leer)   return 0 ;;                                                          # rc=0, nichts
        restore) case " $* " in *" -i "*) cat > "$TESTDIR/eingelesen" ;; esac ;;    # Karte 2784: psql-Eingabe mitschneiden
    esac
}
export -f ssh docker 2>/dev/null

# die zu testende Funktion aus der echten Datei holen
eval "$(sed -n '/^backup_prod_db() {/,/^}/p' "$1")"
eval "$(sed -n '/^restore_prod_db() {/,/^}/p' "$1")"
FEHLER=0

lauf() {
    local name=$1 modus=$2 erwartet_rc=$3
    export DOCKER_MODUS=$modus
    ( backup_prod_db ) >/dev/null 2>&1; local rc=$?   # Subshell wie das fruehere $(...): die Funktion darf den Test nicht veraendern
    local n; n=$(ls -1 "$DEPLOY_PATH"/backups/backup-*.sql.* 2>/dev/null | wc -l)
    local urteil="FEHLER"
    if [ "$rc" = "$erwartet_rc" ]; then urteil="ok"; else FEHLER=1; fi
    printf "  %-34s rc=%s (erwartet %s) -> %-6s Dateien im Ordner: %s\n" "$name" "$rc" "$erwartet_rc" "$urteil" "$n"
}

echo "=== Fall A: alles gut ==="
lauf "echter Dump" ok 0
echo "=== Fall B: Container fehlt (der heutige Fehler) ==="
lauf "docker exec schlaegt fehl" fehlt 1
echo "=== Fall C: rc=0, aber nichts geschrieben ==="
lauf "leere Ausgabe trotz Erfolg" leer 1
echo "=== Fall D: Aufbewahrung (BACKUP_KEEP_DEPLOY=5) ==="
# neun Vorgaenger mit echten, verschiedenen Namen und aufsteigendem Alter anlegen
mkdir -p "$DEPLOY_PATH/backups"
for i in $(seq 9 -1 1); do
    f="$DEPLOY_PATH/backups/backup-26-08-22_09-$(printf '%02d' $i).sql.gz"
    head -c 2000 /dev/zero | tr '\0' 'x' > "$f"
    touch -d "-$i hours" "$f"
done
echo "  vorher im Ordner: $(ls -1 "$DEPLOY_PATH"/backups/backup-*.sql.* | wc -l) (alte .gz)"
export DOCKER_MODUS=ok; backup_prod_db >/dev/null 2>&1
n=$(ls -1 "$DEPLOY_PATH"/backups/backup-*.sql.* | wc -l)
z=$(ls -1 "$DEPLOY_PATH"/backups/backup-*.sql.zst | wc -l)
echo "  nachher im Ordner: $n (erwartet 5), davon .zst: $z (erwartet 1)"
[ "$n" -eq 5 ] && [ "$z" -eq 1 ] || FEHLER=1   # -eq: wc auf dem Mac rueckt ein
echo "  verbliebene (juengste zuerst):"
ls -1t "$DEPLOY_PATH"/backups/backup-*.sql.* | sed 's|.*/|    |'
echo "=== Fall E: Restore entpackt nach Endung (Karte 2784) ==="
export TESTDIR DOCKER_MODUS=restore
for endung in zst gz; do
    f="$TESTDIR/probe.sql.$endung"; rm -f "$TESTDIR/eingelesen"
    if [ "$endung" = zst ]; then echo "SELECT 2784;" | zstd -q > "$f"; else echo "SELECT 2784;" | gzip > "$f"; fi
    restore_prod_db "$f" >/dev/null 2>&1; rc=$?
    inhalt=$(cat "$TESTDIR/eingelesen" 2>/dev/null)
    if [ "$rc" = 0 ] && [ "$inhalt" = "SELECT 2784;" ]; then urteil=ok; else urteil=FEHLER; FEHLER=1; fi
    printf "  %-34s rc=%s -> %s\n" ".sql.$endung" "$rc" "$urteil"
done
rm -rf "$TESTDIR"
[ "$FEHLER" = 0 ] && echo "ALLE FAELLE OK" || { echo "FEHLER"; exit 1; }
