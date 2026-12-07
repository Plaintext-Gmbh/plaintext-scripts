#!/usr/bin/env bash
# =============================================================================
# modul-analyse.sh — SonarQube und OWASP-CVE-Scan für ein Modul-Repo (Karte 2808)
# -----------------------------------------------------------------------------
# Aufruf aus .woodpecker/analyse.yml der Modul-Repos (Vorlage: plaintext-modul-vorlage).
# Die Logik steht nur hier; eine Änderung wirkt in allen Modul-Repos ohne Änderung dort.
#
#   quality/modul-analyse.sh [projekt-verzeichnis]
#
# Umgebung:
#   SONAR_TOKEN     Pflicht (Woodpecker-Secret sonar_token, Analyse-Token). Der Scanner liest es
#                   selbst aus der Umgebung; es steht nie auf der Kommandozeile.
#   SONAR_HOST_URL  Default https://sonarqube.plaintext.ch
#   ODC_BESTAND     NVD-Bestand (Volume github-runners_odc-cache, nur lesend eingehängt),
#                   Default /root/.cache/owasp-dc-data. Gepflegt von der Wochenanalyse der app.
#
# Sonar-Projektschlüssel = groupId:artifactId der Wurzel-pom (ch.plaintext:plaintext-modul-<x>-parent).
# Exit != 0, wenn Sonar scheitert oder der CVE-Scan keinen Report schreibt: ein grüner Lauf
# ohne Messung wäre schlimmer als ein roter (Karten 896/925). CVE-Funde selbst brechen nicht ab.
# =============================================================================
set -euo pipefail

cd "${1:-$PWD}"
HIER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${CI_REPO_NAME:-$(basename "$PWD")}"
export SONAR_HOST_URL="${SONAR_HOST_URL:-https://sonarqube.plaintext.ch}"
: "${SONAR_TOKEN:?SONAR_TOKEN fehlt (Woodpecker-Secret sonar_token)}"
BESTAND="${ODC_BESTAND:-/root/.cache/owasp-dc-data}"

echo "== 1. SonarQube für $REPO =="
# Bau mit Tests, damit JaCoCo (root-Parent) Abdeckung liefert; scm.provider=git für «new code».
# Testfehler brechen die Analyse nicht ab: grüne Tests prüft der PR-Bau (amd64); auf dem Mac (arm64)
# fehlen z.B. embedded-Postgres-Binaries (mailbox, 07.12.2026).
mvn -B -Dmaven.build.cache.enabled=false -Dmaven.test.failure.ignore=true clean verify sonar:sonar \
  -Dsonar.projectName="$REPO" -Dsonar.scm.provider=git

echo "== 2. OWASP-CVE für $REPO =="
# Frischesten Bestand ohne Update-Lock suchen und in den Container kopieren: kein Bestand je Repo
# auf dem Volume (Mac-Platte), keine gleichzeitigen Schreiber auf derselben H2-Datei.
QUELLE=""
for KAND in "$BESTAND"/*/; do
  KAND="${KAND%/}"
  [ -f "$KAND/odc.mv.db" ] || continue
  if [ -e "$KAND/odc.update.lock" ]; then echo "Übersprungen (Update-Lock): $KAND"; continue; fi
  if [ -z "$QUELLE" ] || [ "$KAND/odc.mv.db" -nt "$QUELLE/odc.mv.db" ]; then QUELLE="$KAND"; fi
done
if [ -z "$QUELLE" ]; then
  echo "FEHLER: kein NVD-Bestand unter $BESTAND (Volume eingehängt? trusted.volumes im Repo?)." >&2
  exit 1
fi
ARBEIT="$(mktemp -d)"
cp -a "$QUELLE/." "$ARBEIT/"
stat -c "NVD-Bestand: %n  %s Bytes  Stand %y" "$QUELLE/odc.mv.db"
# ponytail: ohne NVD-Update ist der Bestand so alt wie die letzte app-Wochenanalyse (≤ 7 Tage);
# braucht es frischere CVE-Daten, Secret nvd_api_key setzen und OWASP_AUTO_UPDATE weglassen.
find . -path "*/target/dependency-check-report.*" -delete
OWASP_DATA_DIR="$ARBEIT" OWASP_AUTO_UPDATE=false \
  OWASP_SUPPRESSION="$HIER/owasp-suppressions-zentral.xml${OWASP_SUPPRESSION:+,$OWASP_SUPPRESSION}" \
  bash "$HIER/owasp-dependency-check.sh" "$PWD" 0 \
  || echo "dependency-check endete mit Fehlercode; ob gemessen wurde, entscheidet der Report."
rm -rf "$ARBEIT"
REPORT="$(find . -path "*/target/dependency-check-report.json" | head -1)"
if [ -z "$REPORT" ]; then
  echo "FEHLER: OWASP-Dependency-Check hat keinen Report geschrieben, CVE-Prüfung NICHT gelaufen." >&2
  exit 1
fi
echo "CVE-Report: $REPORT"
