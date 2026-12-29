#!/usr/bin/env bash
# =============================================================================
# owasp-dependency-check.sh — CVE-Scan der Maven-Abhängigkeiten (OWASP)
# -----------------------------------------------------------------------------
# Scannt alle Dependencies eines Plaintext-Projekts gegen die NVD-CVE-Datenbank (nur NVD;
# OSS Index ist seit Karte 3231 aus, siehe unten)
# und schreibt HTML+JSON-Reports. Kein Eingriff in die pom.xml nötig — das Plugin
# wird per Koordinate aufgerufen. Läuft überall, wo Maven verfügbar ist (CI oder
# Dev-Maschine); die Linux-Box selbst hat kein lokales Maven.
#
# Nutzung:
#   quality/owasp-dependency-check.sh <projekt-verzeichnis> [fail-cvss]
#     projekt-verzeichnis : Wurzel eines Projekts (mit pom.xml oder mvnw)
#     fail-cvss           : optional; CVSS-Schwelle, ab der Exit!=0 (Default: 0 = nie failen)
#
# NVD-API-Key (dringend empfohlen, sonst Rate-Limit/langsam):
#   export NVD_API_KEY=<key>   (kostenlos: https://nvd.nist.gov/developers/request-an-api-key)
#
# Reports: <projekt>/target/dependency-check-report.{html,json}
# =============================================================================
set -euo pipefail

PROJECT_DIR="${1:?Projekt-Verzeichnis angeben}"
FAIL_CVSS="${2:-0}"
# Version des Plugins zentral pflegbar (Renovate-freundlich über diese Zeile).
DC_VERSION="${OWASP_DC_VERSION:-10.0.4}"

cd "$PROJECT_DIR"

# Maven-Runner ermitteln (Wrapper bevorzugt).
if [ -x "./mvnw" ]; then MVN="./mvnw"; elif command -v mvn >/dev/null 2>&1; then MVN="mvn"; else
  echo "FEHLER: weder ./mvnw noch mvn gefunden in $PROJECT_DIR" >&2
  exit 2
fi

EXTRA_ARGS=()
if [ -n "${NVD_API_KEY:-}" ]; then
  EXTRA_ARGS+=("-DnvdApiKey=${NVD_API_KEY}")
else
  echo "WARNUNG: kein NVD_API_KEY gesetzt — Scan ist langsam und ggf. rate-limited." >&2
fi
# Persistenter NVD-Cache (self-hosted Runner): Erst-Lauf lädt die NVD, danach inkrementell/schnell.
if [ -n "${OWASP_DATA_DIR:-}" ]; then
  mkdir -p "$OWASP_DATA_DIR"
  EXTRA_ARGS+=("-DdataDirectory=${OWASP_DATA_DIR}")
fi
# OWASP_AUTO_UPDATE=false: mit einer Kopie des Bestands arbeiten, ohne NVD-Update (Modul-Analyse, Karte 2808).
if [ -n "${OWASP_AUTO_UPDATE:-}" ]; then
  EXTRA_ARGS+=("-DautoUpdate=${OWASP_AUTO_UPDATE}")
fi
# OSS Index aus (Karte 3231, Entscheid Daniel 29.12.2026): die zweite Quelle braucht ein Token, das
# Sonatype nicht mehr ausgibt. Ohne Token antwortete sie 401, und das Plugin endete bei JEDEM Lauf mit
# BUILD FAILURE, auch ohne Fund -- ein echter Fehler fiel so nicht mehr auf. Nur die NVD prueft.
# 10.0.4 nennt den Schalter «ossindex…», ab 12 «ossIndex…»: beide, damit ein Versionssprung die
# Abfrage nicht still wieder einschaltet (Maven ignoriert unbekannte -D still).
EXTRA_ARGS+=("-DossindexAnalyzerEnabled=false" "-DossIndexAnalyzerEnabled=false")
echo "OSS Index aus, nur die NVD prueft (Karte 3231). Ein BUILD FAILURE unten ist ein Fund oder ein echter Fehler."
# Suppression-Dateien nur mitgeben, wenn gesetzt (leerer Wert wuerde DC stoeren).
# suppressionFileS (Plural, Karte 420): nimmt eine kommagetrennte Liste. Der Singular
# haette nur die ERSTE Datei gelesen und die zweite still ignoriert -- der Build waere
# rot geblieben, ohne dass auffaellt warum.
if [ -n "${OWASP_SUPPRESSION:-}" ]; then
  EXTRA_ARGS+=("-DsuppressionFiles=${OWASP_SUPPRESSION}")
fi

echo "== OWASP Dependency-Check ${DC_VERSION} für $(basename "$PROJECT_DIR") =="
"$MVN" -B org.owasp:dependency-check-maven:${DC_VERSION}:aggregate \
  -DfailBuildOnCVSS="${FAIL_CVSS}" \
  -Dformats=HTML,JSON \
  "${EXTRA_ARGS[@]}"

echo "Report: $PROJECT_DIR/target/dependency-check-report.html"
