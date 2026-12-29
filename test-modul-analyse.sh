#!/usr/bin/env bash
# Testharnisch für quality/modul-analyse.sh (Karte 2808). Ohne Netz: mvn ist eine Attrappe.
# Prüft: frischester Bestand ohne Update-Lock wird gewählt, autoUpdate=false, kein Token auf der
# Kommandozeile; fehlender Report und fehlender Bestand enden rot.
set -u
HIER="$(cd "$(dirname "$0")" && pwd)"
ARBEIT="$(mktemp -d)"; trap 'rm -rf "$ARBEIT"' EXIT
FEHLER=0
ok()   { echo "ok   $*"; }
fail() { echo "FAIL $*"; FEHLER=$((FEHLER + 1)); }

mkdir -p "$ARBEIT/bin" "$ARBEIT/projekt" "$ARBEIT/bestand/alt" "$ARBEIT/bestand/neu" "$ARBEIT/bestand/gesperrt"
cat > "$ARBEIT/bin/mvn" <<'ATTRAPPE'
#!/usr/bin/env bash
echo "mvn $*" >> "$MVN_LOG"
for a in "$@"; do case "$a" in -DdataDirectory=*) cat "${a#-DdataDirectory=}/herkunft" >> "$MVN_LOG";; esac; done
case "$*" in *dependency-check*) [ -n "${KEIN_REPORT:-}" ] || { mkdir -p target; echo '{}' > target/dependency-check-report.json; };; esac
ATTRAPPE
chmod +x "$ARBEIT/bin/mvn"
for d in alt neu gesperrt; do echo "herkunft=$d" > "$ARBEIT/bestand/$d/herkunft"; touch "$ARBEIT/bestand/$d/odc.mv.db"; done
touch -d '2 days ago' "$ARBEIT/bestand/alt/odc.mv.db"
touch -d '1 day ago' "$ARBEIT/bestand/neu/odc.mv.db"
touch "$ARBEIT/bestand/gesperrt/odc.mv.db" "$ARBEIT/bestand/gesperrt/odc.update.lock"

lauf() { (cd "$ARBEIT/projekt" && PATH="$ARBEIT/bin:$PATH" MVN_LOG="$ARBEIT/mvn.log" SONAR_TOKEN=geheim-123 \
  ODC_BESTAND="$ARBEIT/bestand" CI_REPO_NAME=plaintext-modul-test bash "$HIER/quality/modul-analyse.sh") > "$ARBEIT/aus.log" 2>&1; }

: > "$ARBEIT/mvn.log"; lauf; rc=$?
[ $rc -eq 0 ] && ok "Lauf grün" || { fail "Lauf rot ($rc)"; cat "$ARBEIT/aus.log"; }
grep -q 'herkunft=neu' "$ARBEIT/mvn.log" && ok "frischester Bestand ohne Lock gewählt" || fail "falscher Bestand: $(grep herkunft "$ARBEIT/mvn.log")"
grep -q -- '-DautoUpdate=false' "$ARBEIT/mvn.log" && ok "ohne NVD-Update" || fail "autoUpdate fehlt"
grep -q 'sonar:sonar.*-Dsonar.projectName=plaintext-modul-test' "$ARBEIT/mvn.log" && ok "Sonar mit Projektname" || fail "Sonar-Aufruf fehlt"
grep -q 'sonar:sonar' "$ARBEIT/mvn.log" && grep -q -- '-Dmaven.test.failure.ignore=true' "$ARBEIT/mvn.log" && ok "Testfehler brechen Sonar nicht ab" || fail "test.failure.ignore fehlt"
grep -q 'geheim-123' "$ARBEIT/mvn.log" && fail "Token auf der Kommandozeile" || ok "Token nicht auf der Kommandozeile"
grep -q -- '-DossindexAnalyzerEnabled=false' "$ARBEIT/mvn.log" && ok "OSS Index aus (Karte 3231, Schreibweise 10.0.4)" || fail "ossindexAnalyzerEnabled=false fehlt"
grep -q 'nur die NVD prueft' "$ARBEIT/aus.log" && ok "Protokollzeile «nur die NVD prueft»" || fail "Protokollzeile zu OSS Index fehlt"

KEIN_REPORT=1 lauf && fail "fehlender Report blieb grün" || ok "fehlender Report endet rot"
rm -f "$ARBEIT/projekt/target/dependency-check-report.json"
ODC_LEER="$ARBEIT/leer"; mkdir -p "$ODC_LEER"
(cd "$ARBEIT/projekt" && PATH="$ARBEIT/bin:$PATH" MVN_LOG="$ARBEIT/mvn.log" SONAR_TOKEN=x ODC_BESTAND="$ODC_LEER" \
  bash "$HIER/quality/modul-analyse.sh") > "$ARBEIT/aus.log" 2>&1 && fail "fehlender Bestand blieb grün" || ok "fehlender Bestand endet rot"

[ $FEHLER -eq 0 ] && echo "ALLE OK" || { echo "$FEHLER FEHLER"; exit 1; }
