#!/usr/bin/env bash
# test-root-autobump.sh — bewacht die Vollstaendigkeitspruefung (Massnahme 4, 29.08.2026):
# ci/reposilite-release.sh, ci/root-autobump.sh (detect/apply) und die Selbstkontrolle
# release_vollstaendig_pruefen() aus tui-build-logic.sh.
#
# WORUM ES GEHT
#
# Ein root-Release laedt 24 Module ueber rund 15 Minuten hoch; die <release>-Angabe der
# Parent-Metadata steht schon nach dem ersten. Ein Auto-Bump in diesem Fenster sah ein halbes
# Release (Verify rot, unaufloesbarer PR). Seit Massnahme 4 gilt eine Version erst als
# veroeffentlicht, wenn jedes Modul aus ihrem Parent-POM als <modul>-<version>.pom da ist.
# `deployAtEnd=true` (zwei Deploy-Ausfuehrungen -> 409) war der gescheiterte erste Versuch.
#
# Das Repo ist hier ein Verzeichnis (file://) — kein Netz, keine Attrappe fuer curl: das Skript
# laeuft echt, mit denselben Pfaden wie gegen maven.plaintext.ch. Die Faelle:
#   A  halbes Release (ein Modul fehlt)  -> detect: bump=false, Exit 0, Meldung "unvollstaendig";
#                                            apply: verweigert, pom unveraendert
#   B  Release komplett                  -> detect: bump=true; apply: parent + Property gebumpt
#   C  Parent-POM noch gar nicht da       -> detect: bump=false, Exit 0
#   D  Consumer braucht ein Artefakt, das root nicht (mehr) hat -> harter Abbruch (kein Zeitfenster)
#   E  BUMP_IGNORIERE_MODULE nimmt ein bewusst nicht deploytes Modul aus der Pruefung
#   F  Modulliste: auskommentierte Module und Module in <profiles> zaehlen nicht
#   G  nicht pruefbar (5xx) zaehlt wie fehlend und wird mit HTTP-Code gemeldet
#   H  Selbstkontrolle im Release-Job: nie fatal, Verzeichnis -> artifactId, ::warning in der CI
#   I  (Karte 1127) Repo antwortet gar nicht      -> detect: Exit 4, ::error, KEINE Outputs
#   J  (Karte 1127) Repo bricht mitten in der Modulpruefung weg -> detect: Exit 4, nicht "warten"
#      Beide sind die Gegenprobe zum Fehler, um den es geht: "konnte nicht nachsehen" darf nie
#      wie "kein Rueckstand" aussehen.
#   K  (Karte 1326) neueste im Upload, eine vollstaendige dazwischen -> diese wird gebumpt
#   L  (Karte 1327) gekoppelter app-Pin (guild): root nur zusammen mit der app-Version, deren
#      plaintext-parent genau diese root-Version als <parent> hat; keine passende app -> kein
#      Bump, aber eine Meldung (app_fehlt=, ::warning) statt eines stillen "nichts zu tun"
#      L6/L7 (Karte 1527): root aktuell -> reiner app-Bump auf die neueste vollstaendige app mit
#      root-Basis == Pin; eine app nur auf neuerer root (oder unvollstaendig) -> kein Bump
#
# Aufruf:  ./test-root-autobump.sh
set -uo pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
SKRIPT="$HIER/ci/root-autobump.sh"
LIB="$HIER/ci/reposilite-release.sh"
TUI="$HIER/tui-build-logic.sh"
for f in "$SKRIPT" "$LIB" "$TUI"; do [ -r "$f" ] || { echo "nicht lesbar: $f" >&2; exit 2; }; done

FEHLER=0
pruefe() { if [ "$2" = "$3" ]; then printf '  ok   %s\n' "$1"
           else printf '  FEHL %s\n       erwartet: %s\n       erhalten: %s\n' "$1" "$2" "$3"; FEHLER=1; fi; }
# ── Karte 1155: kein `... | grep -q` und kein `... | head -1` unter `set -o pipefail` ─────────
# `grep -q` steigt beim ERSTEN Treffer aus und schliesst das Leseende. Der Schreiber der Pipe
# (awk/sed/grep -v) liest die 164-KB-Datei danach noch bis zum Ende und schreibt seinen naechsten
# Puffer-Block (stdio, 4 KB) in eine geschlossene Pipe: SIGPIPE, Rueckgabewert 141. `pipefail`
# reicht das als Pipeline-Fehler durch — die Pruefung meldete "nein", obwohl das Muster dasteht.
# Bedingung ist also nicht die Groesse allein, sondern ein WEITERER Schreibvorgang nach dem
# Treffer: Koerper ueber ~4 KB mit dem Treffer im ersten Block trifft es, `printf "$BLOCK"` mit
# einem einzigen write() nicht. Gemessen am 09.09.2026: test-lokal-release.sh 26 von 40 Laeufen
# rot, test-versionsschritt.sh 18 von 40 — ohne dass am geprueften Code etwas gefehlt haette.
#
# Gefaehrlicher als das falsche Rot ist das falsche GRUEN bei den invertierten Pruefungen
# (`... | grep_q MUSTER && echo nein || echo ja`): dort faellt der Fehlschlag auf "in Ordnung".
# Gemessen an einer absichtlich eingebauten Regression in einem 16-KB-Funktionskoerper: 15 von 20
# Laeufen meldeten "ja" — die Sicherung schwieg genau im Regressionsfall.
#
# `grep_q` liest die Eingabe VOLLSTAENDIG (grep -c) und meldet denselben Rueckgabewert wie
# `grep -q`: 0 = mindestens ein Treffer, 1 = keiner. Optionen und Muster gehen unveraendert durch,
# die Aussage jeder Pruefung bleibt damit gleich — nur der Wettlauf ist weg. Aus demselben Grund
# steht statt `| head -1` jetzt `| sed -n 1p`: sed liest bis EOF, head steigt vorher aus.
grep_q() { local n; n=$(grep -c "$@") || true; [ "${n:-0}" -gt 0 ]; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
REPO="$T/repo"; G="$REPO/ch/plaintext"
export ROOT_MAVEN_REPO="file://$REPO"
export POM_FILE="$T/pom.xml"
export GITHUB_OUTPUT="$T/gh-output"

# ── Repo-Attrappe im Dateisystem ───────────────────────────────────────────
pom_ablegen() {   # $1 = artifactId  $2 = Version  [$3 = Inhalt]
    mkdir -p "$G/$1/$2"
    printf '%s\n' "${3:-<project><artifactId>$1</artifactId><version>$2</version></project>}" > "$G/$1/$2/$1-$2.pom"
}
parent_pom() {   # $1 = Version, $2.. = Module
    local v="$1"; shift
    local m mods=""
    for m in "$@"; do mods="${mods}        <module>${m}</module>
"; done
    cat <<EOF
<project>
    <artifactId>plaintext-root-parent</artifactId>
    <version>${v}</version>
    <!-- <module>plaintext-root-auskommentiert</module> -->
    <!--
        mehrzeilig, mit -> im Text
        <module>plaintext-root-mehrzeilig</module>
    -->
    <modules>
${mods}    </modules>
    <profiles>
        <profile>
            <id>nur-manuell</id>
            <modules><module>plaintext-root-profilmodul</module></modules>
        </profile>
    </profiles>
</project>
EOF
}
metadata() {   # $1 = release, $2.. = alle Versionen
    local r="$1"; shift
    { echo '<metadata><artifactId>plaintext-root-parent</artifactId><versioning>'
      echo "<release>$r</release><versions>"
      for v in "$@"; do echo "<version>$v</version>"; done
      echo '</versions></versioning></metadata>'; } > "$G/plaintext-root-parent/maven-metadata.xml"
}
consumer_pom() {   # $1 = gepinnte Version, $2.. = benoetigte Artefakte
    local v="$1"; shift
    { echo '<project>'
      echo "  <parent><groupId>ch.plaintext</groupId><artifactId>plaintext-root-parent</artifactId><version>$v</version></parent>"
      echo '  <artifactId>plaintext-app-parent</artifactId>'
      echo "  <properties><plaintext-root.version>$v</plaintext-root.version></properties>"
      echo '  <dependencies>'
      for a in "$@"; do
        echo "    <dependency><groupId>ch.plaintext</groupId><artifactId>$a</artifactId><version>\${plaintext-root.version}</version></dependency>"
      done
      echo '  </dependencies>'
      echo '</project>'; } > "$POM_FILE"
}
MODULE="plaintext-root-common plaintext-root-web plaintext-admin-cron"
# 1.636.0: komplett.  1.638.0: Parent + zwei von drei Modulen (das halbe Release).
# shellcheck disable=SC2086  # MODULE ist absichtlich eine Wortliste
pom_ablegen plaintext-root-parent 1.636.0 "$(parent_pom 1.636.0 $MODULE)"
for m in $MODULE; do pom_ablegen "$m" 1.636.0; done
# shellcheck disable=SC2086
pom_ablegen plaintext-root-parent 1.638.0 "$(parent_pom 1.638.0 $MODULE)"
pom_ablegen plaintext-root-common 1.638.0
pom_ablegen plaintext-root-web 1.638.0
metadata 1.638.0 1.636.0 1.638.0
consumer_pom 1.636.0 plaintext-root-common plaintext-root-web

lauf() {   # $1.. = Argumente fuer das Skript; setzt AUS (stdout+stderr) und RC
    : > "$GITHUB_OUTPUT"
    AUS="$(bash "$SKRIPT" "$@" 2>&1)"; RC=$?
}
ausgabe() { grep -m1 "^$1=" "$GITHUB_OUTPUT" | cut -d= -f2-; }
pin() { grep -o '<plaintext-root\.version>[^<]*<' "$POM_FILE" | sed 's/.*>//;s/<$//'; }
parent() { awk '/<parent>/{p=1} p&&/<version>/{gsub(/.*<version>|<\/version>.*/,""); print; exit}' "$POM_FILE"; }

echo "== A: halbes Release (plaintext-admin-cron 1.638.0 fehlt) =================="
lauf detect
pruefe "detect: Exit 0 (kein Fehler, nur warten)"     "0"                    "$RC"
pruefe "detect: bump=false"                           "false"                "$(ausgabe bump)"
pruefe "detect: vollstaendig=false"                   "false"                "$(ausgabe vollstaendig)"
pruefe "detect: fehlend nennt das Modul"              "plaintext-admin-cron" "$(ausgabe fehlend)"
pruefe "detect: latest bleibt sichtbar"               "1.638.0"              "$(ausgabe latest)"
pruefe "detect: Meldung 'noch unvollstaendig ... naechster Lauf'" "ja" \
       "$(printf '%s' "$AUS" | grep_q 'Release 1.638.0 noch unvollstaendig (fehlt: plaintext-admin-cron), naechster Lauf' && echo ja || echo nein)"
pruefe "detect: kein ::error"                         "0"                    "$(printf '%s' "$AUS" | grep -c '::error' || true)"
lauf apply 1.638.0
pruefe "apply: verweigert (Exit != 0)"                "ja"                   "$([ "$RC" -ne 0 ] && echo ja || echo nein)"
pruefe "apply: nennt das fehlende Modul"              "ja" \
       "$(printf '%s' "$AUS" | grep_q 'unvollstaendig (fehlt: plaintext-admin-cron)' && echo ja || echo nein)"
pruefe "apply: pom unveraendert (Pin)"                "1.636.0"              "$(pin)"
pruefe "apply: pom unveraendert (parent)"             "1.636.0"              "$(parent)"

echo "== B: Release komplett ======================================================="
pom_ablegen plaintext-admin-cron 1.638.0
lauf detect
pruefe "detect: Exit 0"                               "0"                    "$RC"
pruefe "detect: bump=true"                            "true"                 "$(ausgabe bump)"
pruefe "detect: vollstaendig=true"                    "true"                 "$(ausgabe vollstaendig)"
pruefe "detect: fehlend leer"                         ""                     "$(ausgabe fehlend)"
pruefe "detect: behind=1"                             "1"                    "$(ausgabe behind)"
lauf apply 1.638.0
pruefe "apply: Exit 0"                                "0"                    "$RC"
pruefe "apply: Pin gebumpt"                           "1.638.0"              "$(pin)"
pruefe "apply: parent gebumpt"                        "1.638.0"              "$(parent)"
lauf detect
# Karte 1127: "kein Bump noetig" endete frueher mit Exit 1 — genau wie ein Netzfehler. Genau
# diese Verwechslung liess den Ausfall des Maven-Repos als "kein Rueckstand" durchgehen.
pruefe "detect danach: kein Bump mehr, aber NACHGESEHEN (Exit 0)" "0"        "$RC"
pruefe "detect danach: bump=false"                    "false"                "$(ausgabe bump)"
pruefe "detect danach: geprueft=true"                 "true"                 "$(ausgabe geprueft)"
pruefe "detect danach: vollstaendig=true (keine Pruefung noetig, nichts behauptet)" "true" "$(ausgabe vollstaendig)"

echo "== C: Metadata kennt 1.640.0, Parent-POM noch nicht da ======================"
metadata 1.640.0 1.636.0 1.638.0 1.640.0
lauf detect
pruefe "detect: Exit 0"                               "0"                    "$RC"
pruefe "detect: bump=false"                           "false"                "$(ausgabe bump)"
pruefe "detect: Meldung 'Parent-POM nicht abrufbar'"  "ja" \
       "$(printf '%s' "$AUS" | grep_q 'Parent-POM nicht abrufbar' && echo ja || echo nein)"
lauf apply 1.640.0
pruefe "apply: verweigert"                            "ja"                   "$([ "$RC" -ne 0 ] && echo ja || echo nein)"
pruefe "apply: Pin unveraendert"                      "1.638.0"              "$(pin)"
metadata 1.638.0 1.636.0 1.638.0

echo "== D: Consumer braucht ein Artefakt, das root nicht hat ======================"
# Release 1.638.0 ist komplett — das fehlende Artefakt ist also KEIN Zeitfenster: harter Abbruch.
consumer_pom 1.636.0 plaintext-root-common plaintext-admin-verschwunden
lauf detect
pruefe "detect: Abbruch (Exit != 0)"                  "ja"                   "$([ "$RC" -ne 0 ] && echo ja || echo nein)"
pruefe "detect: ::error nennt das Artefakt"           "ja" \
       "$(printf '%s' "$AUS" | grep_q '::error::.*plaintext-admin-verschwunden.*NICHT publiziert' && echo ja || echo nein)"
consumer_pom 1.636.0 plaintext-root-common plaintext-root-web

echo "== E: BUMP_IGNORIERE_MODULE ================================================="
rm "$G/plaintext-admin-cron/1.638.0/plaintext-admin-cron-1.638.0.pom"
lauf detect
pruefe "ohne Ausnahme: bump=false"                    "false"                "$(ausgabe bump)"
BUMP_IGNORIERE_MODULE="plaintext-admin-cron" lauf detect
pruefe "mit Ausnahme: bump=true"                      "true"                 "$(ausgabe bump)"
pruefe "mit Ausnahme: vollstaendig=true"              "true"                 "$(ausgabe vollstaendig)"
pom_ablegen plaintext-admin-cron 1.638.0

echo "== F/G: Bibliothek direkt =================================================="
# shellcheck source=ci/reposilite-release.sh
. "$LIB"
pruefe "Modulliste: nur echte Module, keine Kommentare, keine Profile" \
       "plaintext-root-common plaintext-root-web plaintext-admin-cron" \
       "$(reposilite_module_liste "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-parent 1.638.0 | tr '\n' ' ' | sed 's/ $//')"
pruefe "Modulliste: Parent fehlt -> Rueckgabe 1" "1" \
       "$(reposilite_module_liste "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-parent 9.9.9 >/dev/null; echo $?)"
pruefe "vorhanden: file:// da"                        "0" "$(reposilite_vorhanden "$(reposilite_pom_url "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-web 1.638.0)" >/dev/null; echo $?)"
pruefe "vorhanden: file:// fehlt"                     "1" "$(reposilite_vorhanden "$(reposilite_pom_url "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-web 9.9.9)" >/dev/null; echo $?)"
pruefe "release_fehlend: komplett -> 0, leer"         "0:" \
       "$(f="$(reposilite_release_fehlend "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-parent 1.638.0)"; echo "$?:$f")"
pruefe "release_fehlend: 1.636.0 komplett"            "0:" \
       "$(f="$(reposilite_release_fehlend "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-parent 1.636.0)"; echo "$?:$f")"
rm "$G/plaintext-root-web/1.638.0/plaintext-root-web-1.638.0.pom"
pruefe "release_fehlend: eines fehlt -> 1 + Name"     "1:plaintext-root-web" \
       "$(f="$(reposilite_release_fehlend "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-parent 1.638.0)"; echo "$?:$f")"
pruefe "release_fehlend: Parent fehlt -> 2"           "2" \
       "$(reposilite_release_fehlend "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-parent 9.9.9 >/dev/null; echo $?)"
pruefe "fehlend_text: unvollstaendig"                 "Release 1.638.0 noch unvollstaendig (fehlt: plaintext-root-web)" \
       "$(reposilite_fehlend_text 1 1.638.0 plaintext-root-web)"
# G: nicht pruefbar (5xx) — die Attrappe antwortet fuer plaintext-root-web mit 503
reposilite_vorhanden() { case "$1" in *plaintext-root-web*) echo 503; return 2 ;; *) echo 200; return 0 ;; esac; }
pruefe "nicht pruefbar zaehlt wie fehlend, mit HTTP-Code" "1:plaintext-root-web (HTTP 503)" \
       "$(f="$(reposilite_release_fehlend "$ROOT_MAVEN_REPO" ch/plaintext plaintext-root-parent 1.638.0)"; echo "$?:$f")"
unset -f reposilite_vorhanden
# shellcheck source=ci/reposilite-release.sh
. "$LIB"
pom_ablegen plaintext-root-web 1.638.0

echo "== H: Selbstkontrolle im Release-Job (tui-build-logic.sh) ==================="
# Die Funktion aus dem Skript schneiden; das ganze tui-build-logic.sh verlangt build-conf.txt.
eval "$(sed -n '/^release_vollstaendig_pruefen() {/,/^}/p' "$TUI")"
pruefe "Funktion gefunden" "ja" "$(type release_vollstaendig_pruefen >/dev/null 2>&1 && echo ja || echo nein)"
# Quellbaum-Attrappe: Modulverzeichnis != artifactId (Verzeichnis "web", artifactId plaintext-root-web)
Q="$T/quelle"; mkdir -p "$Q/plaintext-root-common" "$Q/web" "$Q/plaintext-admin-cron"
printf '<project><modules><module>plaintext-root-common</module></modules></project>\n' > "$Q/pom.xml"
printf '<project><parent><artifactId>plaintext-root-parent</artifactId></parent><artifactId>plaintext-root-web</artifactId></project>\n' > "$Q/web/pom.xml"
# shellcheck disable=SC2086
pom_ablegen plaintext-root-parent 1.639.0 "$(parent_pom 1.639.0 plaintext-root-common web plaintext-admin-cron)"
pom_ablegen plaintext-root-common 1.639.0; pom_ablegen plaintext-root-web 1.639.0; pom_ablegen plaintext-admin-cron 1.639.0
# shellcheck disable=SC2034  # Farben liest die per eval geladene Funktion
RED='' GREEN='' YELLOW='' NC=''
export MVN_RELEASE_DEPLOY=true RELEASE_REPO_URL="$ROOT_MAVEN_REPO" REL_GROUP=ch/plaintext REL_ARTIFACT=plaintext-root-parent
AUS="$(cd "$Q" && CI='' release_vollstaendig_pruefen 1.639.0 2>&1)"; RC=$?
pruefe "komplett: return 0"                           "0" "$RC"
pruefe "komplett: gruene Zeile mit Modulzahl"         "ja" "$(printf '%s' "$AUS" | grep_q 'Release 1.639.0 vollstaendig im Release-Repo (3 Module)' && echo ja || echo nein)"
rm "$G/plaintext-root-web/1.639.0/plaintext-root-web-1.639.0.pom"
AUS="$(cd "$Q" && CI='' release_vollstaendig_pruefen 1.639.0 2>&1)"; RC=$?
pruefe "unvollstaendig: trotzdem return 0 (nie fatal)" "0" "$RC"
pruefe "unvollstaendig: nennt die artifactId (nicht das Verzeichnis)" "ja" \
       "$(printf '%s' "$AUS" | grep_q 'UNVOLLSTAENDIG — es fehlt: plaintext-root-web' && echo ja || echo nein)"
pruefe "unvollstaendig: ohne CI keine ::warning"      "0" "$(printf '%s' "$AUS" | grep -c '::warning' || true)"
AUS="$(cd "$Q" && CI=true release_vollstaendig_pruefen 1.639.0 2>&1)"; RC=$?
pruefe "unvollstaendig, CI: ::warning-Annotation"     "ja" \
       "$(printf '%s' "$AUS" | grep_q '^::warning title=Release 1.639.0 unvollstaendig::fehlt in .*plaintext-root-web' && echo ja || echo nein)"
AUS="$(cd "$Q" && MVN_RELEASE_DEPLOY=false release_vollstaendig_pruefen 1.639.0 2>&1)"; RC=$?
pruefe "ohne mvn deploy: nichts zu pruefen, still"    "0:" "$RC:$AUS"
AUS="$(cd "$Q" && CI='' release_vollstaendig_pruefen 9.9.9 2>&1)"; RC=$?
pruefe "Parent fehlt: return 0, rote Zeile"           "0:ja" "$RC:$(printf '%s' "$AUS" | grep_q 'Parent-POM plaintext-root-parent-9.9.9.pom nicht im Release-Repo' && echo ja || echo nein)"

echo "== I: Repo antwortet gar nicht (Karte 1127) ================================"
# Der Fehler, um den es in Karte 1127 geht: bis zum 07.09.2026 endete `detect` sowohl bei
# "kein Rueckstand" als auch bei "Repo nicht erreichbar" mit Exit 1, und der Workflow rief das
# Skript mit `|| true` auf — beide Faelle waren fuer die Ampel derselbe gruene Schritt.
consumer_pom 1.636.0 plaintext-root-common plaintext-root-web
ROOT_MAVEN_REPO="file://$T/gibt-es-nicht" lauf detect
pruefe "Repo weg: Exit 4 (nicht 0 und nicht 1)"       "4"                    "$RC"
pruefe "Repo weg: ::error 'konnte nicht nachsehen'"   "ja" \
       "$(printf '%s' "$AUS" | grep_q '::error title=Auto-Bump konnte nicht nachsehen::' && echo ja || echo nein)"
pruefe "Repo weg: KEIN bump= in den Outputs (leer heisst 'keine Antwort')" "" "$(ausgabe bump)"
pruefe "Repo weg: behauptet nicht 'kein Rueckstand'"  "0" \
       "$(printf '%s' "$AUS" | grep -c 'bump=false' || true)"

echo "== J: Repo bricht in der Modulpruefung weg (Karte 1127) ====================="
# Die zweite Stelle mit HTTP-Zugriff: die Metadata ist noch lesbar, das Parent-POM des Release
# nicht mehr. Frueher hiess das pauschal "Release noch im Upload, naechster Lauf" — Exit 0.
# curl-Attrappe im PATH, damit genau EINE URL wegbricht und alles andere echt bleibt.
mkdir -p "$T/bin"
CURL_ECHT="$(command -v curl)"
cat > "$T/bin/curl" <<EOF
#!/usr/bin/env bash
# Attrappe (Test J): beantwortet die URL aus \$CURL_KAPUTT wie ein weggebrochenes Repo
# (Exit 7, keine Ausgabe -> %{http_code} bleibt leer und wird vom Aufrufer zu 000).
for a in "\$@"; do case "\$a" in *"\${CURL_KAPUTT:-@@nie@@}"*) exit 7 ;; esac; done
exec "$CURL_ECHT" "\$@"
EOF
chmod +x "$T/bin/curl"
PATH="$T/bin:$PATH" CURL_KAPUTT="plaintext-root-parent-1.638.0.pom" lauf detect
pruefe "Modulpruefung weg: Exit 4"                    "4"                    "$RC"
pruefe "Modulpruefung weg: nennt das Parent-POM"      "ja" \
       "$(printf '%s' "$AUS" | grep_q 'Parent-POM von 1.638.0 nicht lesbar' && echo ja || echo nein)"
pruefe "Modulpruefung weg: geprueft=false"            "false"                "$(ausgabe geprueft)"
pruefe "Modulpruefung weg: keine 'naechster Lauf'-Beruhigung" "0" \
       "$(printf '%s' "$AUS" | grep -c 'naechster Lauf' || true)"
# Gegenprobe zur Attrappe selbst: ohne kaputte URL laeuft derselbe Aufruf normal durch.
PATH="$T/bin:$PATH" lauf detect
pruefe "Attrappe untaetig: wieder Exit 0"             "0"                    "$RC"

echo "== K: (Karte 1326) neueste im Upload, eine vollstaendige dazwischen ==========="
# Gemessen an guild Lauf 420 (23.09.2026 01:55): Pin 1.699.0, 1.718.0 vollstaendig, 1.719.0 im
# Upload — der Lauf tat NICHTS ("kein Bump faellig ... oder Release noch im Upload"). Richtig ist:
# die neueste VOLLSTAENDIGE Version bumpen, der naechste Lauf holt den Rest.
ALT_REPO="$REPO"; ALT_G="$G"; ALT_MR="$ROOT_MAVEN_REPO"
REPO="$T/repo-k"; G="$REPO/ch/plaintext"; export ROOT_MAVEN_REPO="file://$REPO"
# shellcheck disable=SC2086
for v in 1.699.0 1.717.0 1.718.0; do pom_ablegen plaintext-root-parent $v "$(parent_pom $v $MODULE)"; for m in $MODULE; do pom_ablegen "$m" $v; done; done
# shellcheck disable=SC2086
pom_ablegen plaintext-root-parent 1.719.0 "$(parent_pom 1.719.0 $MODULE)"
pom_ablegen plaintext-root-common 1.719.0
metadata 1.719.0 1.699.0 1.717.0 1.718.0 1.719.0
consumer_pom 1.699.0 plaintext-root-common plaintext-root-web
lauf detect
pruefe "K detect: Exit 0"                             "0"                    "$RC"
pruefe "K detect: bump=true (nicht 'warten')"         "true"                 "$(ausgabe bump)"
pruefe "K detect: latest = neueste VOLLSTAENDIGE"     "1.718.0"              "$(ausgabe latest)"
pruefe "K detect: neueste bleibt sichtbar"            "1.719.0"              "$(ausgabe neueste)"
pruefe "K detect: vollstaendig=true (fuer das Ziel)"  "true"                 "$(ausgabe vollstaendig)"
pruefe "K detect: Meldung 'weicht aus'"               "ja" \
       "$(printf '%s' "$AUS" | grep_q 'Auto-Bump weicht aus.*1.718.0' && echo ja || echo nein)"
lauf apply "$(ausgabe latest)"
pruefe "K apply: Pin auf 1.718.0"                     "1.718.0"              "$(pin)"
# Gegenprobe: gibt es zwischen Pin und neuester keine vollstaendige, bleibt es beim Warten.
consumer_pom 1.718.0 plaintext-root-common plaintext-root-web
lauf detect
pruefe "K' Pin = letzte vollstaendige: bump=false"    "false"                "$(ausgabe bump)"
pruefe "K' latest bleibt die neueste"                 "1.719.0"              "$(ausgabe latest)"
pruefe "K' Meldung 'naechster Lauf'"                  "ja" \
       "$(printf '%s' "$AUS" | grep_q 'Release 1.719.0 noch unvollstaendig.*naechster Lauf' && echo ja || echo nein)"
REPO="$ALT_REPO"; G="$ALT_G"; export ROOT_MAVEN_REPO="$ALT_MR"

echo "== L: (Karte 1327) gekoppelter app-Pin — root nur zusammen mit der passenden app ==="
# Gemessen an guild 20.–23.09.2026: der Bump hob nur root, die app blieb auf 2.1829.0 (root-Basis
# 1.699.0) — jeder Verify rot. Richtig: app-Version mit root-Basis = Ziel mitziehen; gibt es
# keine, KEIN Bump und eine sichtbare Meldung.
ALT_REPO="$REPO"; ALT_G="$G"; ALT_MR="$ROOT_MAVEN_REPO"
REPO="$T/repo-l"; G="$REPO/ch/plaintext"; export ROOT_MAVEN_REPO="file://$REPO"
# shellcheck disable=SC2086
for v in 1.720.0 1.721.0 1.722.0; do pom_ablegen plaintext-root-parent $v "$(parent_pom $v $MODULE)"; for m in $MODULE; do pom_ablegen "$m" $v; done; done
metadata 1.722.0 1.720.0 1.721.0 1.722.0
APP_MODULE="plaintext-app-interfaces plaintext-z-wiki"
app_release() {   # $1 = app-Version, $2 = root-Basis, $3.. = Module (Default APP_MODULE)
    local v="$1" b="$2"; shift 2
    local m
    pom_ablegen plaintext-parent "$v" "<project>
  <parent><groupId>ch.plaintext</groupId><artifactId>plaintext-root-parent</artifactId>
    <!-- <version>9.9.9</version> ein Kommentar ist keine Basis -->
    <version>$b</version></parent>
  <artifactId>plaintext-parent</artifactId><version>$v</version>
</project>"
    # shellcheck disable=SC2086  # APP_MODULE ist absichtlich eine Wortliste
    [ "$#" -gt 0 ] || set -- $APP_MODULE
    for m in "$@"; do pom_ablegen "$m" "$v"; done
}
app_metadata() {   # $1.. = alle app-Versionen
    { echo '<metadata><artifactId>plaintext-parent</artifactId><versioning><versions>'
      for v in "$@"; do echo "<version>$v</version>"; done
      echo '</versions></versioning></metadata>'; } > "$G/plaintext-parent/maven-metadata.xml"
}
consumer_pom_app() {   # $1 = root-Pin, $2 = app-Pin
    { echo '<project>'
      echo "  <parent><groupId>ch.plaintext</groupId><artifactId>plaintext-root-parent</artifactId><version>$1</version></parent>"
      echo '  <artifactId>plaintext-guild-parent</artifactId>'
      echo "  <properties><plaintext-root.version>$1</plaintext-root.version>"
      echo "    <plaintext-app.version>$2</plaintext-app.version></properties>"
      echo '  <dependencies>'
      echo "    <dependency><groupId>ch.plaintext</groupId><artifactId>plaintext-root-common</artifactId><version>\${plaintext-root.version}</version></dependency>"
      for a in $APP_MODULE; do
        echo "    <dependency><groupId>ch.plaintext</groupId><artifactId>$a</artifactId><version>\${plaintext-app.version}</version></dependency>"
      done
      echo '  </dependencies>'
      echo '</project>'; } > "$POM_FILE"
}
app_pin() { grep -o '<plaintext-app\.version>[^<]*<' "$POM_FILE" | sed 's/.*>//;s/<$//'; }
app_release 2.1847.0 1.720.0
app_release 2.1848.0 1.721.0
app_release 2.1849.0 1.722.0
app_metadata 2.1847.0 2.1848.0 2.1849.0

echo "-- L1 gekoppelt: root 1.720.0/app 2.1847.0, root-Ziel 1.722.0 = Basis von app 2.1849.0"
consumer_pom_app 1.720.0 2.1847.0
lauf detect
pruefe "L1 detect: Exit 0"                            "0"                    "$RC"
pruefe "L1 detect: bump=true"                         "true"                 "$(ausgabe bump)"
pruefe "L1 detect: latest (root-Ziel)"                "1.722.0"              "$(ausgabe latest)"
pruefe "L1 detect: app_current"                       "2.1847.0"             "$(ausgabe app_current)"
pruefe "L1 detect: app_latest = app auf root 1.722.0" "2.1849.0"             "$(ausgabe app_latest)"
pruefe "L1 detect: app_fehlt leer"                    ""                     "$(ausgabe app_fehlt)"
L_ROOT="$(ausgabe latest)"; L_APP="$(ausgabe app_latest)"   # lauf leert GITHUB_OUTPUT
lauf apply 1.722.0
pruefe "L1 apply ohne app: verweigert"                "ja"                   "$([ "$RC" -ne 0 ] && echo ja || echo nein)"
pruefe "L1 apply ohne app: nennt die Kopplung"        "ja" \
       "$(printf '%s' "$AUS" | grep_q 'apply braucht die app-Version' && echo ja || echo nein)"
pruefe "L1 apply ohne app: root-Pin unveraendert"     "1.720.0"              "$(pin)"
lauf apply 1.722.0 2.1848.0
pruefe "L1 apply mit falscher app: verweigert"        "ja"                   "$([ "$RC" -ne 0 ] && echo ja || echo nein)"
pruefe "L1 apply mit falscher app: nennt die Basis"   "ja" \
       "$(printf '%s' "$AUS" | grep_q 'app 2.1848.0 steht auf root 1.721.0, nicht auf 1.722.0' && echo ja || echo nein)"
pruefe "L1 apply mit falscher app: app unveraendert"  "2.1847.0"             "$(app_pin)"
lauf apply "$L_ROOT" "$L_APP"
pruefe "L1 apply: Exit 0"                             "0"                    "$RC"
pruefe "L1 apply: root-Pin"                           "1.722.0"              "$(pin)"
pruefe "L1 apply: parent"                             "1.722.0"              "$(parent)"
pruefe "L1 apply: app-Pin mitgezogen"                 "2.1849.0"             "$(app_pin)"

echo "-- L2 keine passende app: root 1.721.0/app 2.1848.0, root 1.722.0 da, app dazu fehlt"
app_metadata 2.1847.0 2.1848.0
rm -rf "$G/plaintext-parent/2.1849.0"
consumer_pom_app 1.721.0 2.1848.0
lauf detect
pruefe "L2 detect: Exit 0 (eine Antwort, kein Ausfall)" "0"                  "$RC"
pruefe "L2 detect: bump=false (KEIN root-only-Bump)"  "false"                "$(ausgabe bump)"
pruefe "L2 detect: app_latest leer"                   ""                     "$(ausgabe app_latest)"
pruefe "L2 detect: app_fehlt nennt den Grund"         "ja" \
       "$(ausgabe app_fehlt | grep_q 'keine app-Version .* zwischen 1.721.0 (ausschl.) und 1.722.0; neueste app 2.1848.0 steht auf root 1.721.0' && echo ja || echo nein)"
pruefe "L2 detect: ::warning (sichtbar, nicht still)" "ja" \
       "$(printf '%s' "$AUS" | grep_q '::warning title=Auto-Bump ohne passende app::root 1.721.0 -> 1.722.0 NICHT gebumpt' && echo ja || echo nein)"
pruefe "L2 detect: geprueft=true"                     "true"                 "$(ausgabe geprueft)"

echo "-- L3 Ausweichen: root 1.720.0/app 2.1847.0, fuer 1.722.0 keine app, fuer 1.721.0 schon"
consumer_pom_app 1.720.0 2.1847.0
lauf detect
pruefe "L3 detect: bump=true"                         "true"                 "$(ausgabe bump)"
pruefe "L3 detect: latest = root-Basis der app"       "1.721.0"              "$(ausgabe latest)"
pruefe "L3 detect: app_latest"                        "2.1848.0"             "$(ausgabe app_latest)"
pruefe "L3 detect: neueste root bleibt sichtbar"      "1.722.0"              "$(ausgabe neueste)"
pruefe "L3 detect: Meldung 'koppelt app'"             "ja" \
       "$(printf '%s' "$AUS" | grep_q 'Auto-Bump koppelt app::.*root 1.721.0 zusammen mit app 2.1848.0' && echo ja || echo nein)"

echo "-- L4 app im Upload: 2.1849.0 da, aber plaintext-z-wiki fehlt -> app 2.1848.0 / root 1.721.0"
app_release 2.1849.0 1.722.0 plaintext-app-interfaces
rm -rf "$G/plaintext-z-wiki/2.1849.0"
app_metadata 2.1847.0 2.1848.0 2.1849.0
lauf detect
pruefe "L4 detect: latest"                            "1.721.0"              "$(ausgabe latest)"
pruefe "L4 detect: app_latest (vollstaendige)"        "2.1848.0"             "$(ausgabe app_latest)"
lauf apply 1.722.0 2.1849.0
pruefe "L4 apply mit unvollstaendiger app: verweigert" "ja"                  "$([ "$RC" -ne 0 ] && echo ja || echo nein)"
pruefe "L4 apply: nennt das fehlende Modul"           "ja" \
       "$(printf '%s' "$AUS" | grep_q 'plaintext-z-wiki nicht publiziert' && echo ja || echo nein)"

echo "-- L6 (Karte 1527) root aktuell, neuere app auf derselben root-Basis -> reiner app-Bump"
# 2.1850.0 vollstaendig auf 1.722.0, 2.1851.0 auf 1.722.0 unvollstaendig, 2.1852.0 schon auf 1.723.0.
app_release 2.1850.0 1.722.0
app_release 2.1851.0 1.722.0 plaintext-app-interfaces
app_release 2.1852.0 1.723.0
app_metadata 2.1847.0 2.1848.0 2.1849.0 2.1850.0 2.1851.0 2.1852.0
consumer_pom_app 1.722.0 2.1849.0
lauf detect
pruefe "L6 detect: Exit 0"                            "0"                    "$RC"
pruefe "L6 detect: bump=true"                         "true"                 "$(ausgabe bump)"
pruefe "L6 detect: latest = root-Pin (root bleibt)"   "1.722.0"              "$(ausgabe latest)"
pruefe "L6 detect: app_latest = neueste vollstaendige auf 1.722.0" "2.1850.0" "$(ausgabe app_latest)"
pruefe "L6 detect: app_basis"                         "1.722.0"              "$(ausgabe app_basis)"
pruefe "L6 detect: app_fehlt leer"                    ""                     "$(ausgabe app_fehlt)"
pruefe "L6 detect: Meldung 'nur app'"                 "ja" \
       "$(printf '%s' "$AUS" | grep_q 'Auto-Bump nur app::root 1.722.0 ist aktuell .* 2.1849.0 -> 2.1850.0' && echo ja || echo nein)"
L_ROOT="$(ausgabe latest)"; L_APP="$(ausgabe app_latest)"
lauf apply "$L_ROOT" "$L_APP"
pruefe "L6 apply: Exit 0 (reiner app-Bump ist ein Bump)" "0"                 "$RC"
pruefe "L6 apply: root-Pin bleibt"                    "1.722.0"              "$(pin)"
pruefe "L6 apply: parent bleibt"                      "1.722.0"              "$(parent)"
pruefe "L6 apply: app-Pin gehoben"                    "2.1850.0"             "$(app_pin)"
lauf apply 1.722.0 2.1850.0
pruefe "L6 apply ohne neue app: 'kein Bump noetig'"   "ja" \
       "$([ "$RC" -ne 0 ] && printf '%s' "$AUS" | grep_q 'kein Bump noetig' && echo ja || echo nein)"

echo "-- L7 (Karte 1527) neuere app nur auf neuerer root-Basis (bzw. unvollstaendig) -> kein app-Bump"
lauf detect
pruefe "L7 detect: Exit 0"                            "0"                    "$RC"
pruefe "L7 detect: bump=false"                        "false"                "$(ausgabe bump)"
pruefe "L7 detect: app_latest leer"                   ""                     "$(ausgabe app_latest)"
pruefe "L7 detect: app_fehlt leer (Ruhe, kein Stillstand)" ""                "$(ausgabe app_fehlt)"
pruefe "L7 detect: kein ::warning"                    "0"                    "$(printf '%s' "$AUS" | grep -c '::warning' || true)"
lauf apply 1.722.0 2.1852.0
pruefe "L7 apply mit app auf neuerer root: verweigert" "ja" \
       "$([ "$RC" -ne 0 ] && printf '%s' "$AUS" | grep_q 'app 2.1852.0 steht auf root 1.723.0, nicht auf 1.722.0' && echo ja || echo nein)"
pruefe "L7 apply: app-Pin unveraendert"               "2.1850.0"             "$(app_pin)"
lauf apply 1.722.0 2.1849.0
pruefe "L7 apply app-Downgrade: verweigert"           "ja" \
       "$([ "$RC" -ne 0 ] && printf '%s' "$AUS" | grep_q 'app-Downgrade 2.1850.0 -> 2.1849.0 verweigert' && echo ja || echo nein)"

echo "-- L5 ungekoppelte pom: keine app_-Ausgaben, apply mit app verweigert"
consumer_pom 1.720.0 plaintext-root-common plaintext-root-web
lauf detect
pruefe "L5 detect: bump=true, latest=1.722.0"         "true 1.722.0"         "$(ausgabe bump) $(ausgabe latest)"
pruefe "L5 detect: kein app_current"                  "0"                    "$(grep -c '^app_' "$GITHUB_OUTPUT" || true)"
lauf apply 1.722.0 2.1849.0
pruefe "L5 apply mit app ohne Pin: verweigert"        "ja"                   "$([ "$RC" -ne 0 ] && echo ja || echo nein)"
REPO="$ALT_REPO"; G="$ALT_G"; export ROOT_MAVEN_REPO="$ALT_MR"

echo "== V2: v2-Parent liest die v2-Metadaten (Karte 1621) ======================="
# Selbstenthaltene Fixture unter ch/plaintext/v2: 3.0.0 komplett, 3.1.0 zunaechst ohne
# Parent-POM (Upload-Fenster). Ein Consumer mit v2-Parent muss DIESE Metadaten lesen und
# die v1-Attrappe unter ch/plaintext unberuehrt lassen.
G2="$REPO/ch/plaintext/v2"
pom2_ablegen() {   # $1 = artifactId  $2 = Version  [$3 = Inhalt]
    mkdir -p "$G2/$1/$2"
    printf '%s\n' "${3:-<project><artifactId>$1</artifactId><version>$2</version></project>}" > "$G2/$1/$2/$1-$2.pom"
}
metadata2() {   # $1 = release, $2.. = alle Versionen
    local r="$1"; shift
    mkdir -p "$G2/plaintext-root-parent"
    { echo '<metadata><artifactId>plaintext-root-parent</artifactId><versioning>'
      echo "<release>$r</release><versions>"
      for v in "$@"; do echo "<version>$v</version>"; done
      echo '</versions></versioning></metadata>'; } > "$G2/plaintext-root-parent/maven-metadata.xml"
}
{ echo '<project>'
  echo '  <parent><groupId>ch.plaintext.v2</groupId><artifactId>plaintext-root-parent</artifactId><version>3.0.0</version></parent>'
  echo '  <artifactId>plaintext-app-parent</artifactId>'
  echo '  <properties><plaintext-root.version>3.0.0</plaintext-root.version></properties>'
  echo '  <dependencies>'
  echo '    <dependency><groupId>ch.plaintext.v2</groupId><artifactId>plaintext-root-web</artifactId><version>${plaintext-root.version}</version></dependency>'
  echo '  </dependencies>'
  echo '</project>'; } > "$POM_FILE"
pom2_ablegen plaintext-root-parent 3.0.0 "$(parent_pom 3.0.0 plaintext-root-web)"
pom2_ablegen plaintext-root-web 3.0.0
metadata2 3.1.0 3.0.0 3.1.0
lauf detect
pruefe "V2 detect: liest die v2-Metadaten (latest=3.1.0)" "3.1.0"  "$(ausgabe latest)"
pruefe "V2 detect: 3.1.0 ohne Parent-POM -> bump=false"    "false" "$(ausgabe bump)"
pruefe "V2 detect: vollstaendig=false"                    "false" "$(ausgabe vollstaendig)"
pruefe "V2 detect: behind=1 (3.1.0 vor dem Pin)"           "1"     "$(ausgabe behind)"
pom2_ablegen plaintext-root-parent 3.1.0 "$(parent_pom 3.1.0 plaintext-root-web)"
pom2_ablegen plaintext-root-web 3.1.0
lauf detect
pruefe "V2 detect: 3.1.0 komplett -> bump=true"            "true"  "$(ausgabe bump)"
lauf apply 3.1.0
pruefe "V2 apply: Exit 0"                                  "0"     "$RC"
pruefe "V2 apply: Pin gebumpt"                             "3.1.0" "$(pin)"
pruefe "V2 apply: parent gebumpt"                          "3.1.0" "$(parent)"
lauf detect
pruefe "V2 apply danach: kein Bump mehr"                   "false" "$(ausgabe bump)"
# v1-Consumer-Zustand wiederherstellen (L5-Endstand), damit spaetere Abschnitte ihn so vorfinden.
consumer_pom 1.720.0 plaintext-root-common plaintext-root-web

echo "== UEBERGANG: v2-uebergang im ch.plaintext-Parent (Karte 2750) ==========="
# Ab root 3.144.0 steht v2-uebergang in <modules> des ch.plaintext-Parents, liegt aber nur unter
# ch/plaintext/v2. Ohne die Ausnahme meldete detect fuer jedes 3.x-Release "fehlt: v2-uebergang".
pom_ablegen plaintext-root-parent 3.152.0 "$(parent_pom 3.152.0 plaintext-root-common v2-uebergang)"
pom_ablegen plaintext-root-common 3.152.0
pom2_ablegen v2-uebergang 3.152.0
metadata 3.152.0 1.720.0 3.152.0
consumer_pom 1.720.0 plaintext-root-common
lauf detect
pruefe "UEBERGANG detect: v2-uebergang ohne ch/plaintext-POM -> vollstaendig=true" "true" "$(ausgabe vollstaendig)"
pruefe "UEBERGANG detect: bump=true"                         "true"  "$(ausgabe bump)"
rm "$G/plaintext-root-common/3.152.0/plaintext-root-common-3.152.0.pom"
lauf detect
pruefe "UEBERGANG Gegenprobe: echtes fehlendes Modul zaehlt weiter" "false" "$(ausgabe vollstaendig)"
pom_ablegen plaintext-root-common 3.152.0
# v1-Consumer-Zustand wiederherstellen (L5-Endstand), damit spaetere Abschnitte ihn so vorfinden.
consumer_pom 1.720.0 plaintext-root-common plaintext-root-web

echo "== Verdrahtung ============================================================="
# Karte 1127: das `|| true` im Detect-Schritt war der eigentliche Befund. Es darf nicht
# zurueckkommen — ein Lauf, der nicht nachsehen konnte, muss rot sein.
WF="$HIER/.github/workflows/root-autobump.yaml"
pruefe "Workflow: Detect-Schritt ohne '|| true'"      "0" \
       "$(grep -c 'root-autobump.sh detect || true' "$WF" || true)"
pruefe "Workflow: Detect-Schritt ruft das Skript nackt auf" "1" \
       "$(grep -c 'run: bash .plaintext-scripts/ci/root-autobump.sh detect$' "$WF" || true)"
pruefe "root-autobump.sh sourct die Bibliothek" "ja" "$(grep -q 'reposilite-release.sh' "$SKRIPT" && echo ja || echo nein)"
pruefe "tui-build-logic.sh sourct die Bibliothek" "ja" "$(grep -q 'ci/reposilite-release.sh' "$TUI" && echo ja || echo nein)"
# Seit dem Release-Lock (30.08.2026) steht der Build nicht mehr in do_release selbst, sondern
# im ungesperrten Teil do_release_bauen_und_veroeffentlichen — die Selbstkontrolle ist mit
# umgezogen und muss weiterhin unmittelbar hinter `mvn clean deploy` stehen.
pruefe "der Release-Pfad ruft die Selbstkontrolle nach mvn clean deploy" "ja" \
       "$(sed -n '/^do_release_bauen_und_veroeffentlichen() {/,/^}/p' "$TUI" | grep -A6 'mvn clean deploy' | grep_q 'release_vollstaendig_pruefen "${NEW_VERSION}"' && echo ja || echo nein)"
pruefe "release_vollstaendig_pruefen: kein fataler Ausstieg" "0" \
       "$(sed -n '/^release_vollstaendig_pruefen() {/,/^}/p' "$TUI" | grep -v '^\s*#' | grep -cE 'return [1-9]|exit ' || true)"

echo "== Syntax (bash 3.2 = macOS /bin/bash, ueber den build-Wrapper) ============"
for f in "$LIB" "$SKRIPT" "$TUI"; do
    pruefe "bash -n $(basename "$f")" "ja" "$(bash -n "$f" 2>/dev/null && echo ja || echo nein)"
    [ -x /bin/bash ] && pruefe "/bin/bash -n $(basename "$f")" "ja" "$(/bin/bash -n "$f" 2>/dev/null && echo ja || echo nein)"
done

echo
if [ "$FEHLER" = "0" ]; then echo "ERGEBNIS: alle Faelle wie erwartet"; else echo "ERGEBNIS: FEHLER"; fi
exit "$FEHLER"
