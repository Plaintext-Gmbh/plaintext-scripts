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
# Die Hülle ist ein leeres Jar mit den Manifest-Attributen einer Hülle (Version = Lader-Version).
#
# Aufruf:  ./test-signatur-negativprobe.sh [lader.jar]
#   ohne Argument: neuester Release von ch.plaintext.v2:plaintext-root-lader aus $MAVEN
# Umgebung: JAVA_HOME (JDK >= 21, braucht java und jar), MAVEN (Standard https://maven.plaintext.ch/releases).
set -euo pipefail

BIN="${JAVA_HOME:+$JAVA_HOME/bin/}"
MAVEN="${MAVEN:-https://maven.plaintext.ch/releases}"
ARBEIT="$(mktemp -d)"
trap 'rm -rf "$ARBEIT"' EXIT
cd "$ARBEIT"
umask 077

FEHLER=0
pruefe() { if [ "$2" = "$3" ]; then printf '  ok   %s\n' "$1";
           else printf '  FEHL %s\n       erwartet: %s\n       erhalten: %s\n' "$1" "$2" "$3"; FEHLER=1; fi }

if [ $# -ge 1 ]; then
    cp "$1" lader.jar
else
    G="$MAVEN/ch/plaintext/v2/plaintext-root-lader"
    V="$(curl -fsS "$G/maven-metadata.xml" | sed -n 's:.*<release>\(.*\)</release>.*:\1:p')"
    [ -n "$V" ] || { echo "keine Release-Version in $G/maven-metadata.xml" >&2; exit 2; }
    curl -fsS -o lader.jar "$G/$V/plaintext-root-lader-$V.jar"
fi
LV="$(unzip -p lader.jar META-INF/MANIFEST.MF | sed -n 's/^Implementation-Version: *\([0-9.]*\).*/\1/p' | head -1)"
[ -n "$LV" ] || { echo "lader.jar ohne Implementation-Version im Manifest" >&2; exit 2; }
echo "Lader $LV"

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
