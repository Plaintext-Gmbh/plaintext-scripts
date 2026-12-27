#!/usr/bin/env bash
# Testharnisch fuer wochenpatch/ (Karte 1340).
#
# Prueft ohne Netz und ohne echten Maven-Lauf (mvn wird durch eine Attrappe ersetzt):
#   1. Syntax aller wochenpatch-Skripte (bash -n).
#   2. owasp-tote-suppressionen.sh entfernt GENAU die exakt gepinnten Eintraege, deren Version
#      nicht auf dem Klassenpfad liegt — und laesst Eintraege mit vorhandener Version sowie
#      offene regex-Bereiche stehen (Positiv- und Negativkontrolle, Fall vom 28.09.2026).
#   3. maven-patch.sh meldet eine von der Attrappe geaenderte Version als "alt -> neu". Patch und Minor
#      werden genommen, Major, Datums- und Kalenderversionen zurueckgenommen (Entscheid 29.09.2026),
#      ebenso eigene Versionen (root-Parent, plaintext-*, Karte 3010: Sache des bump-agent).
#   4. freigabe.sh: ein manueller Lauf ohne Variable tut nichts, cron heisst "ausrollen".
#   5. deploy_laeuft_nicht erkennt einen laufenden master-Lauf (Positivkontrolle) und meldet
#      "nicht pruefbar" ohne Token.
#   6. lauf.sh im Modus "trocken" gegen lokale Repos (gh/curl-Attrappen): Bericht je Repo, KEIN
#      Push, KEIN PR, KEIN Merge — Gegenprobe: derselbe Aufbau im Modus "pr" pusht und eroeffnet.
#   7. warte_auf_pipeline: nur der Lauf des eigenen Commits zaehlt.
#   8. Voller Lauf "ausrollen" (Karte 3010): vier Merges in Reihenfolge, Release je Repo belegt, guild
#      ohne Release, kein Blick auf /nosec/version. Gegenproben: roter push-Lauf, fehlender Release.
#   9. Vorpruefung: ein fremder PR sperrt nur sein Repo, PRs des bump-agent sperren nicht und bleiben
#      offen, nicht Pruefbares bricht vor jeder Aenderung ab; Pushover-Beleg (Karte 1419).
#
# Aufruf:  ./test-wochenpatch.sh
set -u
HIER="$(cd "$(dirname "$0")" && pwd)"
ARBEIT="$(mktemp -d)"; trap '[ -n "${BEHALTEN:-}" ] || rm -rf "$ARBEIT"' EXIT
FEHLER=0
ok()   { echo "ok   $*"; }
fail() { echo "FAIL $*"; FEHLER=$((FEHLER + 1)); }

# 1. Syntax
for s in "$HIER"/wochenpatch/*.sh; do
    bash -n "$s" && ok "bash -n $(basename "$s")" || fail "bash -n $(basename "$s")"
done

# mvn-Attrappe: dependency:list schreibt eine feste Liste, versions:* hebt joda-time an.
mkdir -p "$ARBEIT/bin"
cat > "$ARBEIT/bin/mvn" <<'MOCK'
#!/usr/bin/env bash
for a in "$@"; do
  case "$a" in
    -DoutputFile=*) f="${a#-DoutputFile=}"
       printf '   io.micrometer:micrometer-registry-prometheus:jar:1.17.1\n   org.eclipse.angus:angus-activation:jar:2.0.3\n' >> "$f" ;;
    -DallowM*|--fail-never) echo "$a" >> "${MVN_ARGS_LOG:-/dev/null}" ;;
    *use-latest-releases) { [ "${MOCK_PLUGIN_FEHLER:-0}" = 1 ] || { [ "${MOCK_PLUGIN_FEHLER:-0}" = einmal ] && [[ " $* " != *" -pl "* ]]; }; } && echo "[ERROR] Failed to execute goal org.codehaus.mojo:versions-maven-plugin:2.21.0:use-latest-releases (default-cli) on project plaintext-z-wiki: Execution default-cli failed: java.lang.ArrayIndexOutOfBoundsException: Index 1 out of bounds for length 0" ;;
    *update-properties) sed -i -e 's|<joda-time.version>2.14.3<|<joda-time.version>2.14.4<|' \
        -e 's|<minor.version>1.2.0<|<minor.version>1.3.0<|' -e 's|<major.version>3.1.0<|<major.version>4.0.0<|' \
        -e 's|<plaintext-modul-fotos.version>3.0.1<|<plaintext-modul-fotos.version>3.0.2<|' -e 's|<datum.version>20240101<|<datum.version>20250101<|' -e 's|<kalender.version>2024.1.0<|<kalender.version>2024.2.0<|' pom.xml ;;
    *:update-parent) [ "${MOCK_PARENT_FEHLER:-0}" = 1 ] && exit 1
       neu=4.1.4; [[ " $* " == *" -DallowMinorUpdates=false "* ]] || neu=4.2.1
       sed -i "s|<version>4.1.2<|<version>$neu<|" pom.xml ;;
    *:display-parent-updates) printf '[INFO] The parent project has a newer version:\n[INFO]   org.springframework.boot:spring-boot-starter-parent  4.1.4 -> 4.2.1\n' ;;
  esac
done
exit 0
MOCK
chmod +x "$ARBEIT/bin/mvn"
export PATH="$ARBEIT/bin:$PATH"

# 2. OWASP
R="$ARBEIT/repo"; mkdir -p "$R/quality"
cat > "$R/quality/owasp-suppressions.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<suppressions xmlns="https://jeremylong.github.io/DependencyCheck/dependency-suppression.1.3.xsd">
    <suppress>
        <packageUrl regex="true">^pkg:maven/io\.github\.x-stream/mxparser@.*$</packageUrl>
        <cpe>cpe:/a:xstream_project:xstream</cpe>
    </suppress>
    <suppress>
        <packageUrl>pkg:maven/org.eclipse.angus/angus-activation@2.0.3</packageUrl>
        <cve>CVE-2025-7962</cve>
    </suppress>
    <suppress>
        <packageUrl>pkg:maven/io.micrometer/micrometer-registry-prometheus@1.17.0</packageUrl>
        <cve>CVE-2026-42154</cve>
    </suppress>
</suppressions>
XML
aus="$("$HIER/wochenpatch/owasp-tote-suppressionen.sh" "$R" 2>/dev/null)"
D="$R/quality/owasp-suppressions.xml"
[ "$aus" = "io.micrometer:micrometer-registry-prometheus:1.17.0" ] && ok "owasp meldet den toten Eintrag" || fail "owasp Ausgabe: '$aus'"
grep -q 'micrometer-registry-prometheus@1.17.0</packageUrl>' "$D" && fail "owasp: toter Eintrag steht noch" || ok "owasp: toter Eintrag entfernt"
grep -q 'angus-activation@2.0.3' "$D" && ok "owasp: Eintrag mit vorhandener Version bleibt" || fail "owasp: angus entfernt"
grep -q 'mxparser@' "$D" && ok "owasp: regex-Bereich bleibt" || fail "owasp: mxparser entfernt"
grep -q 'ENTFERNT' "$D" && ok "owasp: Vermerk geschrieben" || fail "owasp: kein Vermerk"

# 3. maven-patch
M="$ARBEIT/mrepo"; mkdir -p "$M"
cat > "$M/pom.xml" <<'XML'
<project>
    <parent>
        <groupId>ch.plaintext</groupId>
        <artifactId>plaintext-root-parent</artifactId>
        <version>1.725.0</version>
    </parent>
    <properties>
        <plaintext-root.version>1.725.0</plaintext-root.version>
        <plaintext-modul-fotos.version>3.0.1</plaintext-modul-fotos.version>
        <joda-time.version>2.14.3</joda-time.version>
        <minor.version>1.2.0</minor.version>
        <major.version>3.1.0</major.version>
        <datum.version>20240101</datum.version>
        <kalender.version>2024.1.0</kalender.version>
    </properties>
</project>
XML
( cd "$M" && git init -q && git add pom.xml && git -c user.name=t -c user.email=t@t commit -q -m init )
export MVN_ARGS_LOG="$ARBEIT/mvn-args.log"
aus="$("$HIER/wochenpatch/maven-patch.sh" "$M" 2>/dev/null)"
unset MVN_ARGS_LOG
grep -q 'joda-time.version 2.14.3 -> 2.14.4' <<<"$aus" && ok "maven-patch meldet joda-time" || fail "maven-patch Ausgabe: '$aus'"
grep -q '<version>1.725.0</version>' "$M/pom.xml" && grep -q '<plaintext-root.version>1.725.0<' "$M/pom.xml" && ok "maven-patch: root-Parent unberuehrt" || fail "maven-patch: root-Parent geaendert"
grep -q '<plaintext-modul-fotos.version>3.0.1<' "$M/pom.xml" && ! grep -q 'plaintext-modul' <<<"$aus" && ok "maven-patch: eigene Modul-Version zurueckgenommen" || fail "maven-patch: eigene Modul-Version gehoben ('$aus')"
grep -qx -- '-DallowMinorUpdates=true' "$ARBEIT/mvn-args.log" && grep -qx -- '-DallowMajorUpdates=false' "$ARBEIT/mvn-args.log" \
    && ! grep -q -- '-DallowMinorUpdates=false' "$ARBEIT/mvn-args.log" \
    && ok "maven-patch: Plugin mit Minor ja, Major nein" || fail "maven-patch Plugin-Schalter: $(sort -u "$ARBEIT/mvn-args.log" | tr '\n' ' ')"
grep -q '<minor.version>1.3.0<' "$M/pom.xml" && grep -q 'minor.version 1.2.0 -> 1.3.0' <<<"$aus" \
    && ok "maven-patch: Minor-Sprung genommen" || fail "maven-patch: Minor fehlt ('$aus')"
grep -q '<major.version>3.1.0<' "$M/pom.xml" && ! grep -q 'major.version' <<<"$aus" \
    && ok "maven-patch: Major-Sprung zurueckgenommen" || fail "maven-patch: Major durchgelassen"
grep -qx -- '--fail-never' "$ARBEIT/mvn-args.log" && ok "maven-patch: Plugin mit --fail-never" || fail "maven-patch: ohne --fail-never"
M2="$ARBEIT/mrepo2"; cp -r "$M" "$M2"; ( cd "$M2" && git checkout -q . )
aus2="$(MOCK_PLUGIN_FEHLER=1 "$HIER/wochenpatch/maven-patch.sh" "$M2" 2>/dev/null)"; rc2=$?
[ "$rc2" = 0 ] && grep -q '^UEBERSPRUNGEN use-latest-releases plaintext-z-wiki: .*ArrayIndexOutOfBounds' <<<"$aus2" \
    && grep -q 'joda-time.version 2.14.3 -> 2.14.4' <<<"$aus2" \
    && ok "maven-patch: Plugin-Fehler in einem Modul gemeldet, Rest gepatcht" || fail "maven-patch Plugin-Fehler: rc=$rc2 '$aus2'"
M3="$ARBEIT/mrepo3"; cp -r "$M" "$M3"; ( cd "$M3" && git checkout -q . )
aus3="$(MOCK_PLUGIN_FEHLER=einmal "$HIER/wochenpatch/maven-patch.sh" "$M3" 2>/dev/null)"
! grep -q UEBERSPRUNGEN <<<"$aus3" && grep -q 'joda-time.version' <<<"$aus3" \
    && ok "maven-patch: voruebergehender Plugin-Fehler per Einzelversuch behoben" || fail "maven-patch Einzelversuch: '$aus3'"
grep -q '<datum.version>20240101<' "$M/pom.xml" && ok "maven-patch: Datumsversion zurueckgenommen" || fail "maven-patch: Datumsversion durchgelassen"
grep -q '<kalender.version>2024.1.0<' "$M/pom.xml" && ok "maven-patch: Kalenderversion zurueckgenommen" || fail "maven-patch: Kalenderversion durchgelassen"

# 3b. Fremder Maven-Parent (Karte 3367): Patch automatisch, Minor nur als Hinweis; der eigene bleibt (oben geprueft).
M4="$ARBEIT/mrepo4"; mkdir -p "$M4"
printf '<project>\n    <parent>\n        <groupId>org.springframework.boot</groupId>\n        <artifactId>spring-boot-starter-parent</artifactId>\n        <version>4.1.2</version>\n    </parent>\n</project>\n' > "$M4/pom.xml"
( cd "$M4" && git init -q && git add pom.xml && git -c user.name=t -c user.email=t@t commit -q -m init )
M5="$ARBEIT/mrepo5"; cp -r "$M4" "$M5"
aus4="$("$HIER/wochenpatch/maven-patch.sh" "$M4" 2>/dev/null)"
grep -q '<version>4.1.4<' "$M4/pom.xml" && grep -q '^spring-boot-starter-parent 4.1.2 -> 4.1.4$' <<<"$aus4" \
    && ok "parent: Patch genommen" || fail "parent: Patch fehlt ('$aus4')"
grep -q '^HINWEIS Parent .*spring-boot-starter-parent 4.1.4 -> 4.2.1' <<<"$aus4" \
    && ok "parent: Minor nur als Hinweis" || fail "parent: Hinweis fehlt ('$aus4')"
grep -q 'HINWEIS' <<<"$aus" && fail "parent: Hinweis beim eigenen Parent" || ok "parent: kein Hinweis beim eigenen Parent"
aus5="$(MOCK_PARENT_FEHLER=1 "$HIER/wochenpatch/maven-patch.sh" "$M5" 2>/dev/null)"; rc5=$?
[ "$rc5" = 0 ] && grep -q '^UEBERSPRUNGEN update-parent' <<<"$aus5" \
    && ok "parent: Plugin-Fehler gemeldet, Lauf geht weiter" || fail "parent: Plugin-Fehler still (rc=$rc5 '$aus5')"

# 4. freigabe.sh
f() { env -i PATH="$PATH" "$@" sh -c '. "$0"; echo "MODUS=$WOCHENPATCH_MODUS"' "$HIER/wochenpatch/freigabe.sh" 2>&1 | tail -1; }
[ "$(f CI_PIPELINE_EVENT=manual)" != "MODUS=" ] && [ "$(f CI_PIPELINE_EVENT=manual | grep -c MODUS=)" = 0 ] \
    && ok "freigabe: manual ohne Variable steigt aus" || fail "freigabe: manual ohne Variable: '$(f CI_PIPELINE_EVENT=manual)'"
[ "$(f CI_PIPELINE_EVENT=manual wochenpatch=trocken)" = "MODUS=trocken" ] && ok "freigabe: manual trocken" || fail "freigabe: manual trocken"
[ "$(f CI_PIPELINE_EVENT=manual wochenpatch=egal | grep -c MODUS=)" = 0 ] && ok "freigabe: unbekannter Wert steigt aus" || fail "freigabe: unbekannter Wert"
[ "$(f CI_PIPELINE_EVENT=cron)" = "MODUS=ausrollen" ] && ok "freigabe: cron = ausrollen" || fail "freigabe: cron"
[ "$(f CI_PIPELINE_EVENT=pull_request | grep -c MODUS=)" = 0 ] && ok "freigabe: pull_request steigt aus" || fail "freigabe: pull_request"

# gh- und curl-Attrappen: gh protokolliert jeden Aufruf, curl spielt Woodpecker-API und /nosec/version.
cat > "$ARBEIT/bin/gh" <<'MOCK'
#!/usr/bin/env bash
echo "gh $*" >> "$GH_LOG"
repo=""; vor=""; for a in "$@"; do [ "$vor" = -R ] && repo="${a#*/}"; vor="$a"; done
case "$1 $2" in
  # offene PRs je Repo aus $MOCK_PRS/<repo>, Zeilen "<nr> <zweig> [true=Draft]" (wie lauf.sh sie per --jq liest)
  "pr list") [ "${MOCK_GH_FEHLER:-0}" = 1 ] && exit 1
             if [ -n "${MOCK_PRS:-}" ] && [ -f "$MOCK_PRS/$repo" ]; then cat "$MOCK_PRS/$repo"; fi ;;
  "pr create") echo "https://github.com/x/y/pull/7" ;;
  "pr merge") # Squash-Merge und (ausser guild) das Release-Tag des push-Laufs, wie root ohne Release-Commit
      g="${MOCK_GIT:-}/$repo.git"; [ -d "$g" ] || exit 0
      c() { git -C "$g" update-ref refs/heads/master "$(git -C "$g" -c user.name=t -c user.email=t@t commit-tree 'master^{tree}' -p master -m "$1")"; }
      c "chore(deps): Wochenpatch"
      case " plaintext-guild ${MOCK_OHNE_RELEASE:-} " in *" $repo "*) ;; *) git -C "$g" tag 1.3.0 master ;; esac ;;
  "pr view") echo abc ;;
  "pr checks") printf 'ci/woodpecker/pr/build\tpass\t1m\thttps://ci.example/1\n' ;;
esac
exit 0
MOCK
cat > "$ARBEIT/bin/curl" <<'MOCK'
#!/usr/bin/env bash
url="${*: -1}"
case "$url" in
  */api/repos/lookup/*) echo '{"id":1}' ;;
  */pipelines*) if [ "${MOCK_LAEUFT:-0}" = 1 ]; then echo '[{"number":5,"branch":"master","event":"push","status":"running"}]'
                else echo "[{\"number\":4,\"branch\":\"master\",\"event\":\"push\",\"commit\":\"${MOCK_PIPE_COMMIT:-abc}\",\"status\":\"${MOCK_PIPE_STATUS:-success}\"}]"; fi ;;
  */nosec/version) echo "$url" >> "$GH_LOG"; echo 3.173.0 ;;
  *) exit 22 ;;
esac
MOCK
chmod +x "$ARBEIT/bin/gh" "$ARBEIT/bin/curl"
export GH_LOG="$ARBEIT/gh.log"

# 5. deploy_laeuft_nicht
d() { ( set -euo pipefail; . "$HIER/wochenpatch/lib.sh"; rc=0; deploy_laeuft_nicht plaintext-app 2>/dev/null || rc=$?; echo "$rc" ); }
[ "$(WOODPECKER_TOKEN=x d)" = 0 ] && ok "deploy: Ruhe erkannt" || fail "deploy: Ruhe"
[ "$(WOODPECKER_TOKEN=x MOCK_LAEUFT=1 d)" = 1 ] && ok "deploy: laufender master-Lauf erkannt" || fail "deploy: laufender Lauf nicht erkannt"
[ "$(WOODPECKER_TOKEN='' d)" = 3 ] && ok "deploy: ohne Token nicht pruefbar" || fail "deploy: ohne Token"

# 6. lauf.sh trocken gegen lokale Repos
QUELLE="$ARBEIT/quelle"; mkdir -p "$QUELLE"
for r in plaintext-root plaintext-app plaintext-guild plaintext-schuetu; do
    w="$ARBEIT/w-$r"; mkdir -p "$w"
    printf '<project>\n  <properties>\n    <joda-time.version>2.14.3</joda-time.version>\n  </properties>\n</project>\n' > "$w/pom.xml"
    ( cd "$w" && git init -q -b master && git add pom.xml \
      && git -c user.name=t -c user.email=t@t commit -q -m init && git tag 1.2.0 && git tag v2-9.9.9 \
      && git clone -q --bare . "$QUELLE/$r.git" )
done
lauf() {   # $1 Modus
    : > "$GH_LOG"
    WOCHENPATCH_MODUS="$1" WOCHENPATCH_TEIL=maven WP_GIT_BASIS="$QUELLE" WOODPECKER_TOKEN=x \
    WP_BERICHT="$ARBEIT/bericht-$1.txt" WP_DATUM=2026-10-04 WOCHENPATCH_ARBEIT="$ARBEIT/klon-$1" \
    GH_TOKEN='' CI='' "$HIER/wochenpatch/lauf.sh" >/dev/null 2>"$ARBEIT/lauf-$1.err"
}
lauf trocken && ok "trocken: Lauf endet mit 0" || fail "trocken: Lauf rot ($(tail -3 "$ARBEIT/lauf-trocken.err"))"
B="$ARBEIT/bericht-trocken.txt"
[ "$(grep -c 'wuerde PR' "$B")" = 4 ] && ok "trocken: Bericht fuer alle vier Repos" || fail "trocken: $(grep -c 'wuerde PR' "$B") statt 4 Repos im Bericht"
grep -q 'joda-time.version 2.14.3 -> 2.14.4' "$B" && ok "trocken: Aenderung im Bericht" || fail "trocken: Aenderung fehlt"
grep -q 'wuerde PR "[^"]*\[skip ci\]' "$B" && fail "trocken: [skip ci] im PR-Titel (verhindert die PR-CI)" || ok "trocken: PR-Titel ohne [skip ci]"
grep -A3 'plaintext-guild: wuerde' "$B" | grep -q 'kein Release' && ok "trocken: guild ohne Release" || fail "trocken: guild"
[ "$(grep -c 'Release nach 1.2.0 abwarten' "$B")" = 3 ] && ok "trocken: letztes Release aus dem Tag (root ohne Release-Commit)" || fail "trocken: Release-Tag nicht erkannt"
grep -q -E 'gh pr (create|merge)|gh workflow' "$GH_LOG" && fail "trocken: gh schreibt ($(grep -E 'create|merge|workflow' "$GH_LOG" | head -1))" || ok "trocken: kein PR, kein Merge"
[ -z "$(git -C "$QUELLE/plaintext-app.git" branch --list 'wochenpatch/*')" ] && ok "trocken: nichts gepusht" || fail "trocken: Zweig gepusht"
# Gegenprobe: im Modus pr sehen dieselben Attrappen den PR und den Push
lauf pr && grep -q 'gh pr create' "$GH_LOG" && ok "Gegenprobe pr: PR eroeffnet" || fail "Gegenprobe pr: kein PR ($(tail -3 "$ARBEIT/lauf-pr.err"))"
[ -n "$(git -C "$QUELLE/plaintext-app.git" branch --list 'wochenpatch/*')" ] && ok "Gegenprobe pr: Zweig gepusht" || fail "Gegenprobe pr: nichts gepusht"
grep -q 'gh pr merge' "$GH_LOG" && fail "Gegenprobe pr: Modus pr merged" || ok "Gegenprobe pr: kein Merge"

# 7. Release erst fertig mit gruenem Lauf (warte_auf_pipeline) — Lauf 10/#7 vom 29.09.2026
export WP_TAKT=0
p() { ( set -euo pipefail; . "$HIER/wochenpatch/lib.sh"; WP_BERICHT=/dev/null; rc=0; warte_auf_pipeline plaintext-root abc "$1" 2>/dev/null || rc=$?; echo "$rc" ); }
[ "$(WOODPECKER_TOKEN=x p 1)" = 0 ] && ok "pipeline: success erkannt" || fail "pipeline: success"
[ "$(WOODPECKER_TOKEN=x MOCK_PIPE_STATUS=failure p 1)" = 1 ] && ok "pipeline: failure bricht ab" || fail "pipeline: failure"
[ "$(WOODPECKER_TOKEN=x MOCK_PIPE_STATUS=killed p 1)" = 1 ] && ok "pipeline: killed bricht ab" || fail "pipeline: killed"
[ "$(WOODPECKER_TOKEN=x MOCK_PIPE_STATUS=running p 0)" = 2 ] && ok "pipeline: laufend -> Zeitlimit" || fail "pipeline: laufend"
[ "$(WOODPECKER_TOKEN=x MOCK_PIPE_COMMIT=anders p 0)" = 2 ] && ok "pipeline: fremder Commit zaehlt nicht" || fail "pipeline: fremder Commit"
[ "$(WOODPECKER_TOKEN='' p 0)" = 3 ] && ok "pipeline: ohne Token nicht pruefbar" || fail "pipeline: ohne Token"

# Pushover-Attrappe: schreibt Titel und Text in eine Datei, Rueckgabe aus MOCK_PUSHOVER_RC.
cat > "$ARBEIT/bin/pushover-attrappe" <<'MOCK'
#!/usr/bin/env bash
t=""; while getopts ":t:u:U:" o; do [ "$o" = t ] && t="$OPTARG"; done; shift $((OPTIND - 1))
printf 'TITEL %s\n%s\n' "$t" "$*" > "$PUSHOVER_LOG"
exit "${MOCK_PUSHOVER_RC:-0}"
MOCK
chmod +x "$ARBEIT/bin/pushover-attrappe"
export PUSHOVER_LOG="$ARBEIT/pushover.log"
neue_quelle() {   # $1 Verzeichnis: frische Bare-Repos aus den Arbeitskopien von Abschnitt 6
    mkdir -p "$1"; for r in plaintext-root plaintext-app plaintext-guild plaintext-schuetu; do
        git clone -q --bare "$ARBEIT/w-$r" "$1/$r.git"; done
}
PRS="$ARBEIT/prs"; mkdir -p "$PRS"
lauf3() {   # $1 Kennung, $2 Modus, Rest: Umgebung
    local k="$1" m="$2"; shift 2
    : > "$GH_LOG"; : > "$PUSHOVER_LOG"; neue_quelle "$ARBEIT/q-$k"
    env WOCHENPATCH_MODUS="$m" WOCHENPATCH_TEIL=maven WP_GIT_BASIS="$ARBEIT/q-$k" WOODPECKER_TOKEN=x \
        WP_BERICHT="$ARBEIT/bericht-$k.txt" WP_DATUM=2026-10-04 WOCHENPATCH_ARBEIT="$ARBEIT/klon-$k" \
        WP_PUSHOVER_SKRIPT="$ARBEIT/bin/pushover-attrappe" PUSHOVER_APP_TOKEN=a PUSHOVER_USER_KEY=u \
        MOCK_PRS="$PRS" MOCK_GIT="$ARBEIT/q-$k" GH_TOKEN='' CI='' "$@" "$HIER/wochenpatch/lauf.sh" >/dev/null 2>"$ARBEIT/lauf-$k.err"
}
merges() { sed -n 's/^gh pr merge .* -R Plaintext-Gmbh\/\(plaintext-[a-z]*\) .*/\1/p' "$GH_LOG" | tr '\n' ' '; }

# 8. Voller Lauf
lauf3 voll ausrollen && ok "ausrollen: Lauf endet mit 0" || fail "ausrollen: rot ($(tail -3 "$ARBEIT/lauf-voll.err"))"
B="$ARBEIT/bericht-voll.txt"
[ "$(merges)" = "plaintext-root plaintext-app plaintext-guild plaintext-schuetu " ] && ok "ausrollen: vier Merges in Reihenfolge" || fail "ausrollen: Merges '$(merges)'"
[ "$(grep -c ': Release 1.2.0 -> 1.3.0$' "$B")" = 3 ] && ok "ausrollen: Release in root, app, schuetu belegt" || fail "ausrollen: Releases $(grep -c 'Release 1.2.0 ->' "$B")"
grep -q 'plaintext-guild: gemergt, push-Lauf gruen (kein Release)' "$B" && ok "ausrollen: guild ohne Release" || fail "ausrollen: guild"
grep -q '/nosec/version' "$GH_LOG" && fail "ausrollen: wartet noch auf /nosec/version" || ok "ausrollen: kein Warten auf /nosec/version (reine Huelle)"
lauf3 rot ausrollen MOCK_PIPE_STATUS=failure && fail "ausrollen: roter push-Lauf nicht erkannt" \
    || { grep -q 'ABBRUCH: plaintext-root: PR #7 gemergt, aber der push-Lauf' "$ARBEIT/bericht-rot.txt" && [ "$(merges)" = "plaintext-root " ] \
         && ok "ausrollen: roter push-Lauf -> Abbruch, nichts danach gemergt" || fail "ausrollen rot: $(tail -2 "$ARBEIT/bericht-rot.txt")"; }
lauf3 ohne ausrollen MOCK_OHNE_RELEASE=plaintext-app && fail "ausrollen: fehlender Release nicht erkannt" \
    || { grep -q 'ABBRUCH: plaintext-app: push-Lauf gruen, aber kein neues Release-Tag' "$ARBEIT/bericht-ohne.txt" \
         && grep -q '^Liegengeblieben: plaintext-app plaintext-guild plaintext-schuetu$' "$ARBEIT/bericht-ohne.txt" \
         && ok "ausrollen: fehlender Release -> Abbruch nennt den Rest" || fail "ausrollen ohne: $(tail -2 "$ARBEIT/bericht-ohne.txt")"; }

# 9. Vorpruefung
echo "77 feature/karte-1412" > "$PRS/plaintext-app"
printf '%s\n' "408 chore/root-autobump" "409 chore/modul-bump-plaintext-modul-files-1.5.0" "410 chore/root-bump-3.1.0" > "$PRS/plaintext-guild"
printf '%s\n' "12 renovate/joda-time" "13 dependabot/npm_and_yarn/x" "1229 feature/2162-deck true" > "$PRS/plaintext-schuetu"
# 9a. trocken: nur berichtet
lauf3 v-trocken trocken && ok "vorpruefung trocken: Lauf endet mit 0" || fail "vorpruefung trocken: rot ($(tail -2 "$ARBEIT/lauf-v-trocken.err"))"
B="$ARBEIT/bericht-v-trocken.txt"
grep -q 'Vorpruefung: plaintext-app: fremde PRs offen: #77 feature/karte-1412$' "$B" && ok "vorpruefung trocken: fremder PR mit Nummer berichtet" || fail "vorpruefung trocken: fremder PR fehlt im Bericht"
[ "$(grep -c 'ausrollen: UEBERSPRUNGEN' "$B")" = 1 ] && ok "vorpruefung trocken: nur app wuerde uebersprungen" || fail "vorpruefung trocken: Sperren falsch"
grep -q -E '(guild|schuetu): fremde PRs offen' "$B" && fail "vorpruefung: bump-agent, Renovate, Dependabot oder Draft als fremd gezaehlt" || ok "vorpruefung: bump-agent, Renovate, Dependabot, Draft nicht fremd"
# 9b. ausrollen: das gesperrte Repo bleibt unberuehrt, die anderen laufen
lauf3 v-block ausrollen && ok "vorpruefung ausrollen: Lauf endet mit 0" || fail "vorpruefung ausrollen: rot ($(tail -2 "$ARBEIT/lauf-v-block.err"))"
[ "$(merges)" = "plaintext-root plaintext-guild plaintext-schuetu " ] && ok "vorpruefung ausrollen: nur app ausgelassen" || fail "vorpruefung ausrollen: Merges '$(merges)'"
[ -z "$(git -C "$ARBEIT/q-v-block/plaintext-app.git" branch --list 'wochenpatch/*')" ] && ok "vorpruefung ausrollen: app nicht gepusht" || fail "vorpruefung ausrollen: app gepusht"
grep -q 'gh pr close' "$GH_LOG" && fail "vorpruefung ausrollen: PR des bump-agent geschlossen" || ok "vorpruefung ausrollen: PRs des bump-agent bleiben offen"
# Pushover meldet nur der letzte Teil (projectmind) oder ein Abbruch; hier zaehlt der Bericht.
grep -q '^Uebersprungen: plaintext-app, fremde PRs offen$' "$ARBEIT/bericht-v-block.txt" && ok "vorpruefung ausrollen: Uebersprungenes steht im Bericht" || fail "vorpruefung ausrollen: Bericht ohne Uebersprungen"
# 9c. nicht pruefbar (gh oder Woodpecker): Abbruch vor jeder Aenderung
lauf3 v-gh ausrollen MOCK_GH_FEHLER=1 && fail "vorpruefung: gh-Fehler durchgelassen" \
    || { grep -q 'ABBRUCH: Vorpruefung: plaintext-root: offene PRs nicht lesbar' "$ARBEIT/bericht-v-gh.txt" && ! grep -q 'gh pr create' "$GH_LOG" \
         && ok "vorpruefung: gh-Fehler -> Abbruch ohne Aenderung" || fail "vorpruefung gh: $(grep ABBRUCH "$ARBEIT/bericht-v-gh.txt")"; }
lauf3 v-wp ausrollen WOODPECKER_TOKEN= && fail "vorpruefung: fehlendes Woodpecker-Token durchgelassen" \
    || { grep -q 'ABBRUCH: Vorpruefung: plaintext-root: Woodpecker-Laeufe nicht lesbar' "$ARBEIT/bericht-v-wp.txt" && ! grep -q 'gh pr create' "$GH_LOG" \
         && ok "vorpruefung: Woodpecker nicht lesbar -> Abbruch ohne Aenderung" || fail "vorpruefung wp: $(grep ABBRUCH "$ARBEIT/bericht-v-wp.txt")"; }
sed -n 1p "$PUSHOVER_LOG" | grep -q 'TITEL Wochenpatch 2026-10-04: ABGEBROCHEN' && sed -n 2p "$PUSHOVER_LOG" | grep -q '^ABBRUCH: Vorpruefung' \
    && ok "pushover: Abbruchgrund in der ersten Zeile" || fail "pushover: $(head -2 "$PUSHOVER_LOG")"
grep -q 'Pushover gesendet (ABGEBROCHEN' "$ARBEIT/lauf-v-wp.err" && ok "pushover: Versand im Log belegt" || fail "pushover: kein Beleg im Log"

# 9e. Pushover-Beleg: ohne Token bzw. bei Versandfehler kein stilles Ueberspringen
lauf3 p-token ausrollen MOCK_PIPE_STATUS=failure PUSHOVER_APP_TOKEN=; :
grep -q 'FEHLER Pushover: PUSHOVER_APP_TOKEN oder PUSHOVER_USER_KEY fehlt' "$ARBEIT/lauf-p-token.err" && ok "pushover: fehlendes Token als FEHLER im Log" || fail "pushover: fehlendes Token still"
lauf3 p-rc ausrollen MOCK_PIPE_STATUS=failure MOCK_PUSHOVER_RC=3; :
grep -q 'FEHLER Pushover: rc=3' "$ARBEIT/lauf-p-rc.err" && ok "pushover: Versandfehler mit rc im Log" || fail "pushover: Versandfehler still"
# lange Berichte: Abbruchgrund bleibt vorn, Text unter 1024 Zeichen
for i in $(seq 1 60); do echo "$((900 + i)) feature/lang-$i"; done > "$PRS/plaintext-guild"
lauf3 p-lang ausrollen MOCK_PIPE_STATUS=failure; :
[ "$(tail -n +2 "$PUSHOVER_LOG" | wc -m)" -le 1024 ] && sed -n 2p "$PUSHOVER_LOG" | grep -q '^ABBRUCH:' && grep -q 'gekuerzt' "$PUSHOVER_LOG" \
    && ok "pushover: langer Bericht gekuerzt, Abbruch vorn" || fail "pushover lang: $(tail -n +2 "$PUSHOVER_LOG" | wc -m) Zeichen"

echo; [ "$FEHLER" = 0 ] && echo "ALLE TESTS GRUEN" || echo "$FEHLER TEST(S) ROT"
exit "$FEHLER"
