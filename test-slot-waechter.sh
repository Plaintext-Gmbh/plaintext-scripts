#!/usr/bin/env bash
# test-slot-waechter.sh — bewacht den Wächter vor dem Umschalten (Karte 2623).
#
# Anlass: Woodpecker 2046 (Karte 2611). Der neue Slot lief im Lader-Rueckfall, health war UP, es wurde
# umgeschaltet und der alte Slot gestoppt: 3 min 502. pruefe_slot_vor_umschalten muss das vorher abfangen.
# ssh ist ein Mock: Antworten kommen aus Dateien in $NAS (status.txt je Slot, Zeiten, Seiten).
#
# Aufruf:  ./test-slot-waechter.sh [pfad-zu-tui-build-logic.sh]
set -uo pipefail

SKRIPT="${1:-$(dirname "$0")/tui-build-logic.sh}"
[ -r "$SKRIPT" ] || { echo "nicht lesbar: $SKRIPT" >&2; exit 2; }

FEHLER=0
pruefe() { if [ "$2" = "$3" ]; then printf '  ok   %s\n' "$1";
           else printf '  FEHL %s\n       erwartet: %s\n       erhalten: %s\n' "$1" "$2" "$3"; FEHLER=1; fi }

koerper() { awk "/^$1\\(\\) \\{/,/^\\}/" "$SKRIPT"; }
[ -n "$(koerper pruefe_slot_vor_umschalten)" ] || { echo "FEHL: pruefe_slot_vor_umschalten nicht in $SKRIPT"; exit 2; }
eval "$(koerper pruefe_slot_vor_umschalten)"
eval "$(koerper rauchtest_testkonto)"

export GREEN='' YELLOW='' RED='' BLUE='' NC=''
export DEPLOY_SERVER=mock DEPLOY_PATH=/d IMAGE_NAME=plaintext-app
NAS=$(mktemp -d); export NAS
trap 'rm -rf "$NAS"' EXIT

cat > "$NAS/ssh" <<'EOS'
#!/usr/bin/env bash
shift  # DEPLOY_SERVER
c="$*"
case "$c" in
    "test -d /d/module/prod-green") [ -e "$NAS/lader" ] ;;
    "cat /d/module/prod-green/status.txt"*) cat "$NAS/neu" 2>/dev/null ;;
    "cat /d/module/prod-blue/status.txt"*)  cat "$NAS/alt" 2>/dev/null ;;
    stat*) cat "$NAS/zeiten" ;;
    *"/nosec/version"*) cat "$NAS/version" ;;
    *"localhost:8080/login.html") [ -e "$NAS/login_ok" ] ;;
    *"localhost:8080/") [ -e "$NAS/start_ok" ] ;;
    "test -s .tokens/plaintext-app-testkonto && "*printenv*) [ -e "$NAS/tk_da" ] ;;
    "{ cat .tokens/plaintext-app-testkonto; echo; cat; } | sudo docker exec -i plaintext-app-prod-green "*)
        printf '%s\n' "$c" > "$NAS/tk_befehl"; cat > "$NAS/tk_stdin"
        if [ -e "$NAS/tk_rot" ]; then echo "rot: mailbox.html"; echo "angemeldet, Menueseiten 3, rot 1"; exit 1; fi
        echo "angemeldet, Menueseiten 3, rot 0" ;;
    *) echo "unerwartet: $c" >&2; exit 99 ;;
esac
EOS
chmod +x "$NAS/ssh"
export PATH="$NAS:$PATH"

gut() {
    rm -f "$NAS"/*_ok "$NAS/lader" "$NAS"/tk_*
    touch "$NAS/lader" "$NAS/login_ok" "$NAS/start_ok"
    printf 'zeit=x\nergebnis=OK\ngrund=\ngeladen=a:1,b:1,c:1\n' > "$NAS/neu"
    printf 'zeit=x\nergebnis=OK\ngrund=\ngeladen=a:1,b:1,c:1\n' > "$NAS/alt"
    printf '200\n100\n' > "$NAS/zeiten"
    echo 2.1.0 > "$NAS/version"
}
w() { pruefe_slot_vor_umschalten prod green blue plaintext-app-prod-green 2.1.0 >"$NAS/out" 2>&1; echo $?; }

gut; pruefe "alles gut -> rc 0" 0 "$(w)"
pruefe "Logzeile Modulzahl" ja "$(grep -q 'Modulzahl: neu 3, aktiv 3' "$NAS/out" && echo ja || echo nein)"

gut; printf "zeit=x\nergebnis=RUECKFALL-MODULE-YAML\ngrund='plaintext-app-basis' 2.1.0 steht in keiner Registry\ngeladen=\n" > "$NAS/neu"
pruefe "RUECKFALL (Woodpecker 2046) -> rc 1" 1 "$(w)"
pruefe "Meldung nennt den Grund" ja "$(grep -q 'steht in keiner Registry' "$NAS/out" && echo ja || echo nein)"
pruefe "Meldung: alter Slot bleibt" ja "$(grep -q 'blue bleibt aktiv' "$NAS/out" && echo ja || echo nein)"

gut; printf '50\n100\n' > "$NAS/zeiten"
pruefe "status.txt aelter als der Start -> rc 1" 1 "$(w)"

gut; rm "$NAS/neu"
pruefe "status.txt fehlt (Lader-Ordner da) -> rc 1" 1 "$(w)"

gut; printf 'ergebnis=OK\ngeladen=a:1,b:1\n' > "$NAS/neu"
pruefe "weniger Module -> rc 1" 1 "$(w)"
export WAECHTER_WENIGER_MODULE_OK=true
pruefe "weniger Module mit WAECHTER_WENIGER_MODULE_OK=true -> rc 0" 0 "$(w)"
unset WAECHTER_WENIGER_MODULE_OK

gut; printf 'ergebnis=RUECKFALL-MODULE-YAML\ngeladen=\n' > "$NAS/alt"
pruefe "aktiver Slot im Rueckfall: kein Vergleich -> rc 0" 0 "$(w)"

gut; rm "$NAS/lader"
pruefe "ohne Lader-Ordner: Lader-Teil uebersprungen -> rc 0" 0 "$(w)"
pruefe "  ... aber laut gewarnt" ja "$(grep -q 'UEBERSPRUNGEN' "$NAS/out" && echo ja || echo nein)"

gut; echo 2.0.9 > "$NAS/version"
pruefe "falsche Version -> rc 1" 1 "$(w)"

gut; rm "$NAS/login_ok"
pruefe "login.html nicht 200 -> rc 1" 1 "$(w)"

gut; rm "$NAS/start_ok"
pruefe "Startseite / nicht 200 -> rc 1" 1 "$(w)"

echo "eingeloggter Rauchtest mit Testkonto (Karte 2622):"
gut
pruefe "ohne Testkonto/Schluessel -> rc 0" 0 "$(w)"
pruefe "  ... aber laut gewarnt" ja "$(grep -q 'eingeloggter Rauchtest UEBERSPRUNGEN' "$NAS/out" && echo ja || echo nein)"
gut; touch "$NAS/tk_da"
pruefe "Testkonto, alle Seiten gut -> rc 0" 0 "$(w)"
pruefe "  ... Logzeile" ja "$(grep -q 'Menueseiten 3, rot 0' "$NAS/out" && echo ja || echo nein)"
pruefe "  ... Schluessel nur per Datei auf dem NAS, Skript ueber stdin" ja "$(grep -q 'umask 077' "$NAS/tk_stdin" && ! grep -q 'Bearer [^%]' "$NAS/tk_befehl" && echo ja || echo nein)"
gut; touch "$NAS/tk_da" "$NAS/tk_rot"
pruefe "Testkonto, eine Menueseite rot -> rc 1" 1 "$(w)"
pruefe "  ... nennt die Seite, alter Slot bleibt" ja "$(grep -q 'rot: mailbox.html' "$NAS/out" && grep -q 'blue bleibt aktiv' "$NAS/out" && echo ja || echo nein)"

echo "Menueseiten mit .html und .htm (Karte 3041), das echte Skript gegen einen wget-Mock:"
mkdir "$NAS/seiten"
cat > "$NAS/seiten/wget" <<'EOS'
#!/bin/sh
# letzte Adresse = URL, Ziel aus -O; $FEHLER500 = Seite, die 500 liefert
ziel=-; for a; do [ "$v" = -O ] && ziel=$a; [ "$v" = --save-cookies ] && : > "$a"; v=$a; url=$a; done
case "$url" in
    */nosec/testkonto/link) echo '/nosec/testkonto/anmelden?t=x' ;;
    */"$FEHLER500") exit 8 ;;
    */index.html) [ -z "${UMLEITUNG:-}" ] || { echo "  Location: http://localhost:8080/$UMLEITUNG" >&2; exit 8; }
        echo '<a href="gut.html">a</a><a href="liste.htm">b</a><a href="stil.css">c</a>' > "$ziel" ;;
    */home.html) echo '<a href="gut.html">a</a>' > "$ziel" ;;
    *) echo gut > "$ziel" ;;
esac
EOS
chmod +x "$NAS/seiten/wget"
tk() { PATH="$NAS/seiten:$PATH" FEHLER500="$1" K=x sh "$NAS/tk_stdin" 2>&1; echo "rc $?"; }
gut; touch "$NAS/tk_da"; w >/dev/null
pruefe "alle Seiten gut, .htm zaehlt mit, .css nicht" "angemeldet, Menueseiten 2, rot 0 rc 0" "$(tk keine | xargs)"
pruefe "Positivkontrolle: .htm mit 500 -> rot" "rot: liste.htm angemeldet, Menueseiten 2, rot 1 rc 1" "$(tk liste.htm | xargs)"
pruefe ".html mit 500 bleibt rot" "rot: gut.html angemeldet, Menueseiten 2, rot 1 rc 1" "$(tk gut.html | xargs)"
export UMLEITUNG='home.html;jsessionid=X?a=b'
pruefe "Startseite statt Dashboard (Karte 3087)" "Startseite home.html statt index.html angemeldet, Menueseiten 1, rot 0 rc 0" "$(tk keine | xargs)"
pruefe "  ... Startseite mit 500 -> rot" "Anmeldung: index.html nicht 200, keine Startseite rc 1" "$(tk home.html | xargs)"
export UMLEITUNG=login.html
pruefe "  ... Umleitung zur Anmeldung -> rot" "Anmeldung: index.html nicht 200, keine Startseite rc 1" "$(tk keine | xargs)"
unset UMLEITUNG

echo "Umgebaute Seite: alter Link x.xhtml leitet auf x.html (Karte 3449):"
cat > "$NAS/seiten/wget" <<'EOS'
#!/bin/sh
# alt.xhtml leitet auf $NACH; $FEHLER500 = Seite, die 500 liefert
ziel=-; for a; do [ "$v" = -O ] && ziel=$a; [ "$v" = --save-cookies ] && : > "$a"; v=$a; url=$a; done
case "$url" in
    */nosec/testkonto/link) echo '/nosec/testkonto/anmelden?t=x' ;;
    */"$FEHLER500") exit 8 ;;
    */index.html) echo '<a href="alt.xhtml">a</a>' > "$ziel" ;;
    */alt.xhtml) printf '  HTTP/1.1 302 \r\n  Location: http://localhost:8080/%s\r\n' "$NACH" >&2; exit 8 ;;
    *) echo gut > "$ziel" ;;
esac
EOS
pruefe "gleichnamiges Ziel gut -> nicht rot" "angemeldet, Menueseiten 1, rot 0 rc 0" "$(NACH=alt.html tk keine | xargs)"
pruefe "gleichnamiges Ziel mit 500 -> rot" "rot: alt.xhtml angemeldet, Menueseiten 1, rot 1 rc 1" "$(NACH=alt.html tk alt.html | xargs)"
for NACH in login.html access-denied.html index.html nichtalt.html; do
    pruefe "Umleitung auf $NACH -> rot" "rot: alt.xhtml angemeldet, Menueseiten 1, rot 1 rc 1" "$(NACH=$NACH tk keine | xargs)"
done

echo "deploy_blue_green (Umschalten nur nach bestandenem Waechter):"
eval "$(koerper deploy_blue_green)"
# Alles ausser dem Waechter ist Attrappe; ssh-Aufrufe von deploy_blue_green selbst beantwortet das Mock
# (Service-Name, Recreate), protokolliert wird, ob umgeschaltet bzw. der neue Slot gestoppt wurde.
get_active_slot() { echo blue; }
get_inactive_slot() { echo green; }
preflight_secrets() { return 0; }
nginx_reload_after_recreate() { return 0; }
konfig_ausrollen() { return 0; }
check_container_health() { return 0; }
switch_active() { echo "switch $*" >> "$NAS/log"; }
stoppe_gescheiterten_slot() { echo "stop $*" >> "$NAS/log"; }
export IMAGE_NAME=plaintext-app COMPOSE_FILE=c.yaml JAR_VOLUME_DEPLOY=false
cp "$NAS/ssh" "$NAS/ssh.waechter"
cat > "$NAS/ssh" <<'EOS'
#!/usr/bin/env bash
case "$2" in
    "cd /d && "*grep*) echo plaintext-app-prod-green ;;
    "cd /d && "*|"sudo docker ps"*) : ;;
    *) exec "$NAS/ssh.waechter" "$@" ;;
esac
EOS
chmod +x "$NAS/ssh"
bg() { rm -f "$NAS/log"; deploy_blue_green prod 2.1.0 >"$NAS/out" 2>&1; echo $?; }

gut; printf 'ergebnis=RUECKFALL-MODULE-YAML\ngeladen=\n' > "$NAS/neu"
pruefe "kaputter Slot -> rc 1" 1 "$(bg)"
pruefe "  ... kein Umschalten, neuer Slot gestoppt" "stop plaintext-app-prod-green" "$(cat "$NAS/log")"

gut
pruefe "guter Slot -> rc 0" 0 "$(bg)"
pruefe "  ... umgeschaltet, nichts gestoppt" "switch prod green" "$(cat "$NAS/log")"

echo "stop_slot (Karte 2624: Redeploy gleicher Version stoppt den alten Slot):"
eval "$(koerper stop_slot)"
eval "$(koerper genau_ein_slot_laeuft)"
export BG_NGINX_CONF_DIR=/d/nginx/conf.d
cat > "$NAS/ssh" <<'EOS'
#!/usr/bin/env bash
case "$2" in
    *"/nosec/version"*) echo 1.715.0 ;;
    *upstream.conf*) cat "$NAS/nginx" ;;
    *"docker compose stop"*) echo "compose-stop" >> "$NAS/log" ;;
    *"docker ps --format"*) cat "$NAS/ps" ;;
    "cd /d && "*) echo plaintext-app-prod-blue ;;
esac
EOS
get_active_slot() { echo green; }
sl() { rm -f "$NAS/log"; stop_slot prod blue 1.715.0 >"$NAS/out" 2>&1; echo "$?:$(cat "$NAS/log" 2>/dev/null)"; }
printf '    default plaintext-app-prod-green:8080;\n' > "$NAS/nginx"
pruefe "gleiche Version, nginx zeigt nicht auf ihn -> gestoppt" "0:compose-stop" "$(sl)"
printf '    default plaintext-app-prod-blue:8080;\n' > "$NAS/nginx"
pruefe "gleiche Version, nginx zeigt auf ihn -> verweigert" "1:" "$(sl)"

printf 'x\nplaintext-app-prod-green\nplaintext-app-db-prod\n' > "$NAS/ps"
genau_ein_slot_laeuft prod >/dev/null; pruefe "ein Slot laeuft -> rc 0" 0 "$?"
printf 'plaintext-app-prod-green\nplaintext-app-prod-blue\n' > "$NAS/ps"
genau_ein_slot_laeuft prod >/dev/null; pruefe "zwei Slots laufen -> rc 1" 1 "$?"
: > "$NAS/ps"
genau_ein_slot_laeuft prod >/dev/null; pruefe "kein Slot laeuft -> rc 1" 1 "$?"

[ "$FEHLER" -eq 0 ] && echo "alle Tests gruen" || echo "TESTS ROT"
exit "$FEHLER"
