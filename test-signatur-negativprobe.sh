#!/usr/bin/env bash
# test-signatur-negativprobe.sh — der Lader lehnt ein Modul mit manipulierter Signatur ab (Karte 2630).
#
# WORUM ES GEHT
#
# Bis Karte 2630 leistete das nur module-demo.plaintext.ch von Hand: registry-lokal mit einem Eintrag,
# dessen Version geändert und dessen Signatur behalten war (Karten 1608, 2478). module-demo ist abgebaut;
# dieser Test übernimmt die Probe dauerhaft und läuft in der CI.
#
# Er nimmt den echten Lader (ModulLader --einbetten, derselbe Weg wie modul-image-bauen) und baut eine
# lokale Registry (file:) mit einem Wegwerf-Schlüssel (Ed25519, openssl, signiert wie
# plaintext-modules/scripts/modul-index.py):
#   gruen  echte Zeile (Version 1.0.0, eigene Signatur)          -> rc 0, Modul eingebettet
#   rot    Version auf 1.0.1 geändert, Signatur von 1.0.0 behalten -> rc 1, «Signatur ungueltig»
#   rot    echte Zeile, aber anderer öffentlicher Schlüssel        -> rc 1, «Signatur ungueltig»
# Die Hülle ist ein leeres Jar mit den Manifest-Attributen einer Hülle.
#
# Aufruf:  ./test-signatur-negativprobe.sh [lader.jar]
#   ohne Argument: der Lader wird aus plaintext-root-v2 master (öffentlich) mit javac gebaut; er hat im
#   Hauptcode keine Abhängigkeiten. maven.plaintext.ch ginge auch, ist aber nur im LAN erreichbar, nicht
#   vom GitHub-Runner.
# Umgebung: JAVA_HOME (JDK >= 21, braucht java, javac und jar), ROOT_V2 (Standard das GitHub-Repo).
set -euo pipefail

BIN="${JAVA_HOME:+$JAVA_HOME/bin/}"
ROOT_V2="${ROOT_V2:-https://github.com/Plaintext-Gmbh/plaintext-root-v2.git}"
ARBEIT="$(mktemp -d)"
trap 'rm -rf "$ARBEIT"' EXIT
cd "$ARBEIT"
umask 077

FEHLER=0
pruefe() { if [ "$2" = "$3" ]; then printf '  ok   %s\n' "$1";
           else printf '  FEHL %s\n       erwartet: %s\n       erhalten: %s\n' "$1" "$2" "$3"; FEHLER=1; fi }

if [ $# -ge 1 ]; then
    cp "$1" lader.jar
    echo "Lader: $1"
else
    git clone -q --depth 1 "$ROOT_V2" rv2
    echo "Lader: plaintext-root-v2 $(git -C rv2 log -1 --format='%h %cs')"
    mkdir cls
    find rv2/plaintext-root-lader/src/main/java -name '*.java' -print0 | xargs -0 "${BIN}javac" -nowarn -d cls
    "${BIN}jar" --create --file lader.jar -C cls .
fi
LV=3.0.0   # Hülle und root-min gleich: die Kompatibilität passt, geprüft wird nur die Signatur

# Hülle: nur das Manifest, an dem huelleAusManifest() sie erkennt
printf 'Start-Class: x.Huelle\nPlaintext-Root-Version: %s\nPlaintext-Root-Kompatibel-Ab: %s\n' "$LV" "$LV" > mf
"${BIN}jar" --create --file huelle.jar --manifest mf
mkdir leer && "${BIN}jar" --create --file modul.jar -C leer .
SHA="$(sha256sum modul.jar | cut -d' ' -f1)"

openssl genpkey -algorithm ed25519 -out k.pem 2>/dev/null
openssl genpkey -algorithm ed25519 -out fremd.pem 2>/dev/null
pub() { openssl pkey -in "$1" -pubout -outform DER | base64 | tr -d '\n'; }
# Signierter Text: Byte für Byte ModulAuswahl.Zeile.nachricht() (modul-index.py nachricht())
printf 'plaintext-modul-signatur-1\nmodul\nplaintext-z-probe\n1.0.0\n%s\n%s\n\n\n' "$LV" "$SHA" > nachricht
SIG="$(openssl pkeyutl -sign -rawin -inkey k.pem -in nachricht | base64 | tr -d '\n')"

# probe <fall> <version in der Zeile> <schlüssel-pem>  -> setzt RC und AUSGABE
probe() {
    mkdir -p "$1/reg"
    cp modul.jar "$1/reg/m.jar"
    printf 'plaintext-modul-index 1\nmodul plaintext-z-probe %s root-min=%s sha256=%s datei=m.jar signatur=%s\n' \
        "$2" "$LV" "$SHA" "$SIG" > "$1/reg/index.txt"
    printf 'schluessel ed25519 %s\nregistry lokal file://%s/%s/reg/index.txt\n' "$(pub "$3")" "$ARBEIT" "$1" > "$1/quellen.txt"
    printf 'auswahl:\n  - name: plaintext-z-probe\n    version: %s\n' "$2" > "$1/auswahl.yaml"
    RC=0
    AUSGABE="$("${BIN}java" -cp huelle.jar:lader.jar ch.plaintext.lader.ModulLader --einbetten \
        "$1/auswahl.yaml" "$1/quellen.txt" "$1/ziel" 2>&1)" || RC=$?
    printf '       %s\n' "$AUSGABE"
}

probe gruen 1.0.0 k.pem
pruefe "echte Signatur: rc 0" 0 "$RC"
pruefe "echte Signatur: Modul eingebettet" ja "$([ -f gruen/ziel/index.txt ] && grep -q 'plaintext-z-probe 1.0.0' gruen/ziel/index.txt && echo ja || echo nein)"

probe manipuliert 1.0.1 k.pem
pruefe "manipulierte Version: rc 1" 1 "$RC"
pruefe "manipulierte Version: Grund Signatur" ja "$(grep -q 'Signatur ungueltig: plaintext-z-probe 1.0.1' <<<"$AUSGABE" && echo ja || echo nein)"
pruefe "manipulierte Version: nichts eingebettet" nein "$([ -e manipuliert/ziel/index.txt ] && echo ja || echo nein)"

probe fremd 1.0.0 fremd.pem
pruefe "fremder Schlüssel: rc 1" 1 "$RC"
pruefe "fremder Schlüssel: Grund Signatur" ja "$(grep -q 'Signatur ungueltig' <<<"$AUSGABE" && echo ja || echo nein)"

[ "$FEHLER" = 0 ] && echo "test-signatur-negativprobe: alles ok" || echo "test-signatur-negativprobe: FEHLER"
exit "$FEHLER"
