#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
#  flyway-fremdrepo-lint — dieselbe Frage wie flyway-dubletten-lint.sh, aber ueber REPO-Grenzen
#
#  WARUM (Karte 1128, Restluecke 1 aus Karte 1121): Flyway scannt `classpath:db/migration` ueber
#  den GESAMTEN Klassenpfad. Der Klassenpfad einer laufenden Anwendung endet nicht am Repo:
#
#      plaintext-app     = app-Module          + plaintext-root-*  (Parent + Abhaengigkeiten)
#      plaintext-guild   = guild-Module        + plaintext-root-*  + acht plaintext-z-*-Module (Stand 08.09.;
#                          seit 26.11.2026 liegen die guild-Module in plaintext-modul-guild-*),
#                                                die im Repo plaintext-APP liegen
#      plaintext-schuetu = schuetu-Module      + plaintext-root-*
#      plaintext-iot     = iot-Module          + plaintext-root-*
#
#  Nachgemessen am 08.09.2026 ueber die artifactIds in den pom.xml der vier Repos: guild zieht
#  plaintext-app-interfaces, -z-auszahlungen, -z-countdown, -z-kalenderhost, -z-kontakte,
#  -z-mailbox, -z-postkonto, -z-rechnungen und -z-wiki aus dem app-Repo. app x guild ist also
#  KEIN theoretisches Paar, sondern eine echte Kante.
#
#  flyway-dubletten-lint.sh prueft nur das eigene Repo. Eine root-Migration und eine
#  app-Migration mit derselben Nummer sind dort BEIDE gruen — und brechen den Kontextstart der
#  laufenden Anwendung trotzdem ab:
#
#      Error creating bean with name 'flywayInitializer' …
#      Found more than one migration with version 1788709017
#
#  Am 08.09.2026 kollidiert nichts (alle zehn Paare mit `comm -12` verglichen, alle leer). Das
#  ist ein ZUSTAND, keine Absicherung: die Nummer ist `date +%s`, und zwei Repos brauchen nur
#  dieselbe Sekunde.
#
#  ── WARUM DIE NUMMERN LIVE GEHOLT WERDEN UND NICHT AUS EINER LISTE ────────────────────────
#  Verworfen wurden zwei naheliegendere Bauformen. Beide sind hier aufgeschrieben, weil sonst in
#  vier Wochen jemand dieselbe Frage noch einmal stellt:
#
#  (A) EIN ZENTRALER JOB, DER ALLE REPOS KLONT. Er haengt an keinem Pull Request und kann
#      deshalb nur MELDEN, was bereits gemergt ist — ein Monitor, keine Leitplanke. Genau das
#      Gegenteil dessen, was Karte 1121 erreicht hat (der Befund wandert VOR den teuren Bau).
#      Ausserdem: fuenf Klone fuer Daten, die je ein API-Aufruf liefert.
#
#  (B) EINE VEROEFFENTLICHTE NUMMERNLISTE, GEGEN DIE JEDES REPO PRUEFT. Sie ist per Konstruktion
#      veraltet: das Fenster zwischen "root mergt eine Migration" und "die Liste ist neu
#      veroeffentlicht" ist exakt das Fenster, in dem ein kollidierender app-PR gruen
#      durchlaeuft. Dazu ein Veroeffentlichungsschritt in fuenf Repos und ein Ablageort. Sie
#      hat also den Datenverzug von (A) UND zusaetzliche Infrastruktur.
#
#  Der Live-Abruf hat beides nicht: er laeuft IM Pull Request, vor dem Bau, und liest den Stand
#  von genau jetzt. Sein Preis ist eine Netzabhaengigkeit — die wird unten LAUT behandelt
#  (jeder Fehlschlag ist rot, nie ein stiller Uebersprung), inklusive `truncated` und
#  "null Migrationen zurueckbekommen".
#
#  ── BEWUSST GROB: JEDES REPO GEGEN JEDES ─────────────────────────────────────────────────
#  Der echte Graph ist enger als "alle gegen alle" (iot und guild teilen keinen Klassenpfad).
#  Trotzdem wird hier ohne Graph geprueft. Grund: die Nummern sind Unix-Epochen. Ein Treffer
#  zwischen zwei Repos, die einander nichts angehen, verlangt, dass zwei Menschen in derselben
#  SEKUNDE `./getflywaynr` ziehen — und die Abhilfe waere dieselbe wie bei einem echten Treffer
#  (eine der beiden Nummern neu ziehen, Kosten: eine Minute). Ein gepflegter
#  Abhaengigkeitsgraph waere dagegen eine zweite Wahrheit neben den pom.xml, die genau dann
#  falsch ist, wenn sie gebraucht wird.
#
#  ── DIE MODUL-REPOS (Karte 1639) ───────────────────────────────────────────────────────
#  Seit den Umzuegen aus app (Karten 1599/1609/1617/1624/1601) liegen Migrationen auch in
#  `plaintext-modul-*` (03.11.2026: 21 Repos, 20 davon mit zusammen 109 Migrationen). Ihre Jars
#  landen im Klassenpfad von app/guild — dieselbe Kante wie oben. Die Liste waechst mit jedem
#  Umzug, deshalb steht sie NICHT in FAMILIE_VORGABE, sondern wird je Lauf LIVE geholt, aus
#  ZWEI Quellen, vereinigt:
#    1. `gh repo list` mit dem Praefix — vollstaendig, aber nur fuer das, was der Token SIEHT.
#       Ein Repo ohne Leserecht fehlt hier einfach, ohne Fehler: das waere der stille Uebersprung.
#    2. `repos:` aus plaintext-modules/registry-konfig.yaml — unabhaengig vom Token, aber von
#       Hand gepflegt (am 03.11.2026 fehlte plaintext-modul-mailbox mit 17 Migrationen; allein
#       waere diese Quelle also die verworfene Bauform B).
#  Was in 2 steht und der Token nicht lesen kann, laeuft unten in `fremde_pfade` auf 404 und
#  ist ROT. Ungedeckt bleibt nur ein Repo, das weder registriert NOCH fuer den Token sichtbar
#  ist. Die NULL-Regel gilt fuer Modul-Repos gelockert: reine -api-Repos und mermaid haben
#  keine Migrationen. Dafuer prueft `fremde_pfade` fuer JEDES Repo, dass der Baum nicht leer
#  ist — "null Migrationen" heisst dann "gelesen und keine da", nicht "nichts gelesen".
#
#  Aufruf:
#      quality/flyway-fremdrepo-lint.sh <wurzel> --eigenes <owner/repo> [--pr <nr>]
#                                       [--familie "<owner/repo> …"] [--ohne-offene-prs]
#      quality/flyway-fremdrepo-lint.sh --selbsttest      (nur Selbsttest, ohne Netz)
#  `--familie` ersetzt die GANZE Familie, die Modul-Repos werden dann nicht dazugeholt.
#
#  Rueckgabe: 0 sauber (Warnungen aendern daran nichts), 1 Dublette gegen einen FREMDEN
#             master-Stand, oder kaputter Selbsttest, oder API-Fehlschlag.
# ═══════════════════════════════════════════════════════════════
set -uo pipefail

# ── grep_q: `grep -q` unter `pipefail` ist eine Falle ─────────────────────────────────
# `grep -q` steigt beim ERSTEN Treffer aus und schliesst seine Eingabe. Der Schreiber links
# blockiert dann in `write()` und bekommt SIGPIPE, Rueckgabewert 141. `pipefail` reicht das als
# Pipeline-Fehler durch: die Pipeline meldet "nicht gefunden", obwohl das Muster dasteht.
# Bedingung ist, dass der Schreiber nach dem Treffer noch schreiben WILL — das tut er, sobald
# die Datenmenge den Pipe-Puffer (64 KiB) uebersteigt.
#
# Gemessen (Karte 1161), `cut -f1 <datei> | grep -qx "<erster Eintrag>"`, je 20 Laeufe:
#   3200 Zeilen ( 21 KB): 20 von 20 gefunden
#  12800 Zeilen ( 91 KB): 17 von 20            <- kippt
#  25600 Zeilen (194 KB):  0 von 20            <- deterministisch blind
#
# DIE BEDINGUNG IST ENGER, ALS SIE KLINGT: `grep` ist ZEILENorientiert und kann erst aussteigen,
# wenn es eine VOLLSTAENDIGE Trefferzeile gelesen hat. Es braucht also mehr als 64 KB NACH der
# Trefferzeile — eine grosse Eingabe allein reicht nicht. Genau das ist hier gegeben: `cut -f1`
# liefert eine Nummer je Zeile, und die kollidierende Nummer kann die erste sein.
#
# HIER ist die Ausfallrichtung die schlechte: `if ... grep -qx "$NUMMER"` unten entscheidet, ob
# eine Flyway-Nummer schon vergeben ist. Faellt die Pruefung auf 141, gilt eine DOPPELTE Nummer
# als frei — und die Ausgabe lautet "keine Befunde". Kein Warnzeichen, nur ein stiller Verlust
# der Sicherung.
#
# AM ECHTEN SKRIPT GEMESSEN (10.09.2026), nicht an einer Nachbildung: Arbeitsbaum mit 25600
# Migrationen, ein gestelltes `gh` meldet einen offenen PR mit der KLEINSTEN eigenen Nummer
# (also der ersten Zeile von `cut -f1`), je 5 Laeufe:
#   mit `grep -qx`: Dublette gefunden 0 von 5   -> Ausgabe "Kein offener Pull Request der
#                                                  Familie belegt eine der eigenen Nummern"
#   mit `grep_q -x`: Dublette gefunden 5 von 5
# Gegenprobe in der anderen Richtung, gleiche Groesse, PR-Nummer NICHT im eigenen Baum:
#   mit `grep_q -x`: kein Befund, RC=0 — kein Fehlalarm.
#
# `eigen.tsv` liegt heute bei rund 2 KB (groesste App: 256 Migrationen), also Faktor ~30 unter
# der Schwelle; der Lint ist heute belastbar und wird still blind, wenn eine App in die Tausende
# waechst. Der Punkt ist die Bauform, nicht die heutige Groesse.
#
# `grep_q` liest die Eingabe VOLLSTAENDIG (`grep -c`) und meldet denselben Rueckgabewert wie
# `grep -q`: 0 = mindestens ein Treffer, 1 = keiner. Optionen und Muster gehen unveraendert
# durch, die Aussage jeder Pruefung bleibt gleich — nur der Wettlauf ist weg. Wortgleich mit dem
# Helfer aus den Testsuiten (test-release-lock.sh u. a., Karte 1155, PR #113/f6ed1ef); bewusst
# derselbe Name und derselbe Rumpf, statt eine zweite Variante zu erfinden.
grep_q() { local n; n=$(grep -c "$@") || true; [ "${n:-0}" -gt 0 ]; }

# Die Kern-Familie. Wer ein Repo mit `db/migration` dazunimmt, traegt es HIER ein — und nur hier;
# alle fuenf Aufrufer erben die Liste. Ein Repo ohne Migrationen gehoert NICHT hinein: die
# Plausibilitaetspruefung unten wuerde es rot melden (siehe dort, das ist Absicht).
# `plaintext-modul-*` gehoert NICHT hierher: die kommen je Lauf live dazu (modul_repos, Karte 1639).
# `plaintext-root` (v1) steht seit dem Archivieren von v1 am 08.11.2026 (Karte 1621) nicht mehr
# darin: v1 landet nie wieder in einem Klassenpfad der Familie, Dubletten gegen es sind unerreichbar.
# `plaintext-guild` steht seit 26.11.2026 (Karte 2525) nicht mehr darin: seine Migrationen sind mit den
# Guild-Modulen in die Repos `plaintext-modul-guild-*` gezogen (kommen live dazu), die Huelle hat keine mehr.
FAMILIE_VORGABE='Plaintext-Gmbh/plaintext-app
Plaintext-Gmbh/plaintext-schuetu
Plaintext-Gmbh/plaintext-iot'

ORG='Plaintext-Gmbh'
MODUL_PRAEFIX='plaintext-modul-'
REGISTRY_REPO="${ORG}/plaintext-modules"
REGISTRY_DATEI='registry-konfig.yaml'

MIGRATIONS_PFAD='db/migration'
# Wortgleich mit flyway-dubletten-lint.sh: der PFADbestandteil, nicht nur der Dateiname. Eine
# Datei `V1__x.sql` unter src/test/resources/testdaten ist keine Migration.
MUSTER="(^|/)${MIGRATIONS_PFAD}/V[^/]+__"

# ── Versionsnummer aus dem Dateinamen ─────────────────────────────────────────
# Identisch zu flyway-dubletten-lint.sh, inklusive der Grenze: Flyways numerischer
# Teilvergleich (`V1` == `V1.0`) ist NICHT nachgebildet. Alle 302 Nummern der fuenf Repos sind
# reine Unix-Epochen ohne Punkt (nachgezaehlt 08.09.2026).
version_aus_pfad() {
    local basis
    basis="$(basename -- "$1")"
    basis="${basis#V}"
    basis="${basis%%__*}"
    printf '%s' "${basis//_/.}"
}

# stdin: Pfade. stdout: "nummer<TAB>pfad", sortiert. Nicht-Migrationen fallen raus.
#
# DER FILTER STEHT HIER UND NICHT NUR BEIM AUFRUFER. Beim ersten Anlauf filterte nur der
# Aufrufer, und der Selbsttest (Richtung 2) wurde prompt rot: er fuettert Pfade direkt und
# bekam `src/test/resources/testdaten/V…` als Migration gemeldet. Das ist genau der Fehlalarm,
# den der Pfadbestandteil `db/migration` verhindern soll — gefunden hat ihn die Gegenprobe,
# nicht das Lesen.
nummern_aus_pfaden() {
    local zeile
    grep -E "$MUSTER" | while IFS= read -r zeile; do
        [ -n "$zeile" ] || continue
        printf '%s\t%s\n' "$(version_aus_pfad "$zeile")" "$zeile"
    done | sort
    # `grep` liefert 1, wenn nichts passt — unter `pipefail` waere das am Aufrufer ein Fehler
    # aus dem Nichts.
    return 0
}

# ── Schnittmenge zweier Nummernlisten ─────────────────────────────────────────
# Argumente: zwei Dateien im Format "nummer<TAB>pfad". Druckt je gemeinsamer Nummer einen Block
# mit BEIDEN Fundorten. Rueckgabe 1, sobald es einen Treffer gibt.
#
# `comm -12` auf den reinen Nummernspalten — und danach die Pfade dazugesucht. Der naive Weg
# (beide Listen aneinanderhaengen und `uniq -d`) wuerde eine Nummer, die INNERHALB eines Repos
# doppelt vorkommt, faelschlich als repo-uebergreifenden Treffer melden. Diesen Fall hat
# flyway-dubletten-lint.sh, und die Meldung gehoert dorthin.
schnittmenge_melden() {
    local a="$1" b="$2" name_a="$3" name_b="$4"
    local treffer nummer gefunden=0

    treffer="$(comm -12 <(cut -f1 "$a" | sort -u) <(cut -f1 "$b" | sort -u))"
    [ -n "$treffer" ] || return 0

    while IFS= read -r nummer; do
        [ -n "$nummer" ] || continue
        gefunden=1
        echo "  Version $nummer liegt in BEIDEN Repos:"
        awk -F'\t' -v v="$nummer" -v r="$name_a" '$1 == v { print "    " r ": " $2 }' "$a"
        awk -F'\t' -v v="$nummer" -v r="$name_b" '$1 == v { print "    " r ": " $2 }' "$b"
    done <<< "$treffer"

    return $gefunden
}

# ── Umzug statt Kollision (Karte 2621) ────────────────────────────────────────
# Argumente: eigen.tsv, fremd.tsv ("nummer<TAB>pfad") und je eine Datei "pfad<TAB>blob-sha" beider
# Repos. Rueckgabe 0 nur, wenn JEDE gemeinsame Nummer genau eine Datei je Repo hat und beide
# denselben Dateinamen UND denselben Inhalt (Git-Blob) tragen: dieselbe Migration, aus einem Repo
# ins andere umgezogen (z.B. ein aus root herausgeloestes Modul, solange root sie noch hat). Das
# ist keine neue Kollision; landen beide doch in einem Klassenpfad, bricht Flyway den Start laut ab
# ("more than one migration with version"), und der Lader laesst ein Modul mit Klassen der Huelle
# aus. Gleiche Nummer mit anderem Namen oder anderem Inhalt bleibt rot.
nur_umzuege() {
    local eigen="$1" fremd="$2" eigen_blobs="$3" fremd_blobs="$4" nummer ep fp es fs
    while IFS= read -r nummer; do
        [ -n "$nummer" ] || continue
        [ "$(awk -F'\t' -v v="$nummer" '$1 == v' "$eigen" | grep -c .)" -eq 1 ] || return 1
        [ "$(awk -F'\t' -v v="$nummer" '$1 == v' "$fremd" | grep -c .)" -eq 1 ] || return 1
        ep="$(awk -F'\t' -v v="$nummer" '$1 == v { print $2 }' "$eigen")"
        fp="$(awk -F'\t' -v v="$nummer" '$1 == v { print $2 }' "$fremd")"
        [ "$(basename -- "$ep")" = "$(basename -- "$fp")" ] || return 1
        es="$(awk -F'\t' -v p="$ep" '$1 == p { print $2 }' "$eigen_blobs")"
        fs="$(awk -F'\t' -v p="$fp" '$1 == p { print $2 }' "$fremd_blobs")"
        [ -n "$es" ] && [ "$es" = "$fs" ] || return 1
    done < <(comm -12 <(cut -f1 "$eigen" | sort -u) <(cut -f1 "$fremd" | sort -u))
    return 0
}

# ── gh mit Wiederholung ───────────────────────────────────────────────────────
# Drei Versuche, weil ein einzelner Netzhaenger sonst einen ganzen CI-Lauf rot faerbt. Mehr als
# drei nicht: eine kaputte Berechtigung wird durch Warten nicht besser, und ein Lint, der zwei
# Minuten am Netz haengt, ist selbst ein Problem.
gh_mit_wiederholung() {
    local versuch ausgabe
    for versuch in 1 2 3; do
        if ausgabe="$(gh "$@" 2>&1)"; then
            printf '%s' "$ausgabe"
            return 0
        fi
        [ "$versuch" -lt 3 ] && sleep $((versuch * 3))
    done
    printf '%s' "$ausgabe" >&2
    return 1
}

# ── Migrationspfade eines fremden Repos vom Standardzweig ─────────────────────
# Ein einziger Aufruf je Repo (`git/trees?recursive=1`) statt eines Klons. Gemessen am
# 08.09.2026: app 2631 Dateien, root 1779, guild 654, schuetu 668, iot 203 — alle weit unter
# der Grenze der API (100 000 Eintraege / 7 MB), `truncated` ist bei allen false.
fremde_pfade() {
    local repo="$1" json trunkiert
    if ! json="$(gh_mit_wiederholung api "repos/${repo}/git/trees/HEAD?recursive=1")"; then
        echo "::error::Migrationsnummern von '${repo}' nicht lesbar (drei Versuche). Ohne diese Liste ist die repo-uebergreifende Pruefung wirkungslos — deshalb rot statt still uebersprungen. Haeufigste Ursache: der Token im Schritt hat kein Leserecht auf dieses (private) Repo. Meldung der API steht oben." >&2
        return 1
    fi
    # `truncated: true` heisst: die Dateiliste ist UNVOLLSTAENDIG. Eine unvollstaendige Liste
    # laesst genau die Migration weg, die kollidiert, und meldet gruen. Deshalb hart rot.
    trunkiert="$(printf '%s' "$json" | jq -r '.truncated')"
    if [ "$trunkiert" != "false" ]; then
        echo "::error::Die Dateiliste von '${repo}' kam GEKUERZT zurueck (truncated=${trunkiert}). Eine gekuerzte Liste kann die kollidierende Migration auslassen und waere gruen. Das Repo ist ueber die Baum-API nicht mehr in einem Stueck lesbar — hier muss auf einen flachen Klon umgestellt werden." >&2
        return 1
    fi
    # Ein LEERER Baum ist kein Lesebeleg. Erst diese Pruefung macht "null Migrationen" bei
    # Modul-Repos zu einer Aussage (Karte 1639, siehe Kopf).
    if [ "$(printf '%s' "$json" | jq -r '.tree | length')" -eq 0 ]; then
        echo "::error::Die Dateiliste von '${repo}' kam LEER zurueck. Das ist kein gelesener Stand — rot statt '0 Migrationen'." >&2
        return 1
    fi
    # Karte 2621: Pfad und Blob-sha fuer nur_umzuege, nur wenn der Aufrufer FREMD_BLOBS setzt.
    if [ -n "${FREMD_BLOBS:-}" ]; then
        printf '%s' "$json" | jq -r '.tree[] | select(.type == "blob") | .path + "\t" + .sha' > "$FREMD_BLOBS"
    fi
    printf '%s' "$json" | jq -r '.tree[].path' | grep -E "$MUSTER" | sort
    return 0
}

# ── Modul-Repos (Karte 1639) ──────────────────────────────────────────────────
# stdin: registry-konfig.yaml. stdout: die Namen der Modul-Repos unter `repos:`.
registry_modul_repos() {
    grep -oE "name: *${MODUL_PRAEFIX}[A-Za-z0-9._-]+" | sed 's/^name: *//'
    return 0
}

# Darf ein Repo null Migrationen haben? Nur Modul-Repos (reine -api, mermaid). Die drei Kern-Repos
# haben welche; bei ihnen bleibt null ein Alarm. `plaintext-modules` ist KEIN Modul-Repo.
null_erlaubt() {
    case "${1##*/}" in
        "${MODUL_PRAEFIX}"*) return 0 ;;
        *) return 1 ;;
    esac
}

# stdout: "<ORG>/<repo>" je Modul-Repo, Vereinigung aus Live-Liste und Registry (Kopf: WARUM zwei).
# Jeder Fehlschlag ist rot. Liefert die Registry null Modul-Repos, hat sich ihr Format geaendert —
# dann waere Quelle 2 still weg, also ebenfalls rot.
modul_repos() {
    local liste registry
    if ! liste="$(gh_mit_wiederholung repo list "$ORG" --limit 1000 --json name -q '.[].name')"; then
        echo "::error::Repo-Liste von '${ORG}' nicht lesbar — die Modul-Repos (${MODUL_PRAEFIX}*) waeren ungeprueft." >&2
        return 1
    fi
    if ! registry="$(gh_mit_wiederholung api "repos/${REGISTRY_REPO}/contents/${REGISTRY_DATEI}" -H 'Accept: application/vnd.github.raw')"; then
        echo "::error::${REGISTRY_REPO}/${REGISTRY_DATEI} nicht lesbar. Ohne sie fiele ein Modul-Repo, das der Token nicht sieht, STILL aus der Pruefung (Leserecht des Tokens pruefen)." >&2
        return 1
    fi
    registry="$(printf '%s\n' "$registry" | registry_modul_repos)"
    if [ -z "$registry" ]; then
        echo "::error::${REGISTRY_REPO}/${REGISTRY_DATEI} nennt kein einziges '${MODUL_PRAEFIX}*'-Repo — Format geaendert? registry_modul_repos in $(basename "$0") anpassen." >&2
        return 1
    fi
    { printf '%s\n' "$liste" | grep -E "^${MODUL_PRAEFIX}"; printf '%s\n' "$registry"; } \
        | sort -u | sed "s|^|${ORG}/|"
    return 0
}

# ── Migrationspfade der offenen Pull Requests eines Repos ─────────────────────
# Eine GraphQL-Abfrage je Repo statt 1+N REST-Aufrufen. Gemessen am 08.09.2026: 28 offene PRs
# ueber die fuenf Repos, das waeren sonst 33 Aufrufe je Lint-Lauf.
#
# stdout: "prnummer<TAB>titel<TAB>pfad".
offene_pr_pfade() {
    local repo="$1" owner="${1%%/*}" name="${1##*/}" json
    if ! json="$(gh_mit_wiederholung api graphql -f owner="$owner" -f name="$name" -f query='
      query($owner:String!,$name:String!){
        repository(owner:$owner,name:$name){
          pullRequests(states:OPEN, first:100){
            nodes{ number title files(first:100){ pageInfo{hasNextPage} nodes{ path } } }
          }
        }
      }')"; then
        # ABSICHTLICH NUR EINE WARNUNG, kein Fehler: dieser Teil warnt ohnehin nur. Ein
        # Netzhaenger hier darf keinen PR rot faerben — aber er muss sichtbar sein, sonst ist
        # "keine Warnung" nicht von "nicht nachgesehen" zu unterscheiden.
        echo "::warning::Offene Pull Requests von '${repo}' nicht lesbar — die Vorwarnung auf parallele Zweige entfaellt fuer dieses Repo. Der blockierende Teil (gegen den master-Stand) ist davon nicht betroffen." >&2
        return 0
    fi
    # Eine gekuerzte Dateiliste eines EINZELNEN PR wird benannt. Ohne diese Zeile waere ein PR
    # mit ueber 100 geaenderten Dateien stillschweigend ungeprueft.
    printf '%s' "$json" \
      | jq -r '.data.repository.pullRequests.nodes[] | select(.files.pageInfo.hasNextPage) | "::warning::PR #\(.number) in '"$repo"' aendert mehr als 100 Dateien — seine Dateiliste ist gekuerzt, eine Migration darin bliebe unbemerkt."' >&2
    printf '%s' "$json" \
      | jq -r '.data.repository.pullRequests.nodes[] as $p | $p.files.nodes[] | "\($p.number)\t\($p.title)\t\(.path)"' \
      | grep -E "$MUSTER" | sort -u
    return 0
}

# ── Selbsttest ────────────────────────────────────────────────────────────────
# Derselbe Gedanke wie in flyway-dubletten-lint.sh: eine Regel, deren gruener Lauf nie gegen
# einen echten Fehlerfall gehalten wurde, belegt nichts. Geprueft wird die Vergleichslogik
# (Nummernauszug + Schnittmenge) offline in BEIDE Richtungen. Der API-Teil laesst sich hier
# nicht nachbilden; fuer ihn stehen die Plausibilitaetspruefungen oben (`truncated`, "null
# Migrationen", Fehlschlag = rot).
selbsttest() {
    local t rc ausgabe
    t="$(mktemp -d)" || return 1
    # shellcheck disable=SC2064
    trap "rm -rf '$t'" RETURN

    # ── Richtung 1: eine Nummer in ZWEI Repos muss gefunden werden ──
    # Nachbau des Falls, um den es geht: dieselbe Sekunde in root und in app.
    printf '%s\n' \
        'plaintext-root-common/src/main/resources/db/migration/V1788709017__root_tabelle.sql' \
        'plaintext-admin-cron/src/main/resources/db/migration/V1799000001__cron.sql' \
        | nummern_aus_pfaden > "$t/root.tsv"
    printf '%s\n' \
        'plaintext-z-wiki/src/main/resources/db/migration/V1788709017__wiki_tabelle.sql' \
        'plaintext-z-ocr/src/main/resources/db/migration/V1799000002__ocr.sql' \
        | nummern_aus_pfaden > "$t/app.tsv"

    ausgabe="$(schnittmenge_melden "$t/app.tsv" "$t/root.tsv" 'plaintext-app' 'plaintext-root')"
    rc=$?
    if [ "$rc" -ne 1 ]; then
        echo "::error::Selbsttest fehlgeschlagen — eine KUENSTLICH angelegte repo-uebergreifende Dublette wird NICHT gefunden (rc=$rc). Die Regel ist wirkungslos; ein gruener Lauf belegt dann nichts."
        return 1
    fi
    if [ "$(printf '%s\n' "$ausgabe" | grep -c 'V1788709017__')" -ne 2 ]; then
        echo "::error::Selbsttest fehlgeschlagen — erwartet BEIDE Fundorte in der Meldung, gefunden:"
        printf '%s\n' "$ausgabe"
        return 1
    fi

    # ── Richtung 2: saubere Staende muessen gruen bleiben ──
    # Mit drin sind die Faelle, die wie eine Dublette AUSSEHEN und keine sind: eine
    # Undo-Migration `U…` und eine wiederholbare `R__` zur selben Nummer, und eine gleichnamige
    # Datei ausserhalb von db/migration. Ohne diesen Teil faerbt der Lint richtige Zustaende rot
    # und wird binnen einer Woche wieder ausgebaut.
    printf '%s\n' \
        'plaintext-root-common/src/main/resources/db/migration/V1799000010__eins.sql' \
        'plaintext-root-common/src/main/resources/db/migration/U1799000020__eins_zurueck.sql' \
        'plaintext-root-common/src/main/resources/db/migration/R__sichten.sql' \
        | nummern_aus_pfaden > "$t/root2.tsv"
    printf '%s\n' \
        'plaintext-z-wiki/src/main/resources/db/migration/V1799000020__zwei.sql' \
        'plaintext-z-wiki/src/test/resources/testdaten/V1799000010__zwei.sql' \
        | nummern_aus_pfaden > "$t/app2.tsv"

    ausgabe="$(schnittmenge_melden "$t/app2.tsv" "$t/root2.tsv" 'plaintext-app' 'plaintext-root')"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "::error::Selbsttest fehlgeschlagen — zwei SAUBERE Staende werden als Dublette gemeldet (U…/R__/Datei ausserhalb db/migration nicht ausgenommen):"
        printf '%s\n' "$ausgabe"
        return 1
    fi

    # ── Richtung 3: eine repo-INTERNE Dublette darf hier NICHT gemeldet werden ──
    # Sie gehoert flyway-dubletten-lint.sh. Wuerde sie hier ebenfalls rot, stuende dieselbe
    # Sache doppelt im Log und der Fundort waere falsch benannt ("liegt in BEIDEN Repos").
    printf '%s\n' \
        'plaintext-guild-lists/src/main/resources/db/migration/V1788709017__a.sql' \
        'plaintext-guild-portal/src/main/resources/db/migration/V1788709017__b.sql' \
        | nummern_aus_pfaden > "$t/guild.tsv"
    printf '%s\n' \
        'plaintext-root-common/src/main/resources/db/migration/V1799000099__x.sql' \
        | nummern_aus_pfaden > "$t/root3.tsv"
    ausgabe="$(schnittmenge_melden "$t/guild.tsv" "$t/root3.tsv" 'plaintext-guild' 'plaintext-root')"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "::error::Selbsttest fehlgeschlagen — eine repo-INTERNE Dublette wird hier als repo-uebergreifende gemeldet. Sie gehoert in flyway-dubletten-lint.sh:"
        printf '%s\n' "$ausgabe"
        return 1
    fi

    # ── Richtung 4 (Karte 1639): Modul-Repos ──
    # a) Die Registry wird so gelesen, wie sie heute aussieht (Auszug), und `plaintext-modules`
    #    selbst bzw. Kern-Repos fallen NICHT hinein.
    ausgabe="$(printf '%s\n' \
        'repos:' \
        '  - {name: plaintext-app, klasse: app}' \
        '  - {name: plaintext-modul-vorlage, klasse: Vorlage (Modul-Repo)}' \
        '  - {name: plaintext-modul-mermaid, klasse: Modul-Repo (aus app umgezogen)}' \
        'umbenannt:' \
        '  plaintext-z-quiz: plaintext-modul-quiz' \
        | registry_modul_repos | tr '\n' ' ')"
    if [ "$ausgabe" != "plaintext-modul-vorlage plaintext-modul-mermaid " ]; then
        echo "::error::Selbsttest fehlgeschlagen — registry_modul_repos liest die Registry falsch: '$ausgabe'"
        return 1
    fi
    # b) Null Migrationen: bei einem Modul-Repo erlaubt, bei Kern-Repos und bei
    #    `plaintext-modules` (Praefix-Falle: "plaintext-modul" + "es") weiterhin ein Alarm.
    if ! null_erlaubt 'Plaintext-Gmbh/plaintext-modul-mermaid' \
       || null_erlaubt 'Plaintext-Gmbh/plaintext-app' \
       || null_erlaubt 'Plaintext-Gmbh/plaintext-modules'; then
        echo "::error::Selbsttest fehlgeschlagen — null_erlaubt trennt Modul-Repos nicht von Kern-Repos bzw. plaintext-modules."
        return 1
    fi

    # ── Richtung 5 (Karte 2621): Umzug gleicher Datei ist keine Kollision, anderer Inhalt schon ──
    printf '%s\n' 'plaintext-admin-webhooks/src/main/resources/db/migration/V1784718156__create_webhook_tables.sql' \
        | nummern_aus_pfaden > "$t/r5.tsv"
    printf '%s\n' 'plaintext-modul-webhooks/src/main/resources/db/migration/V1784718156__create_webhook_tables.sql' \
        | nummern_aus_pfaden > "$t/m5.tsv"
    printf '%s\t%s\n' 'plaintext-admin-webhooks/src/main/resources/db/migration/V1784718156__create_webhook_tables.sql' 'abc1' > "$t/r5.blobs"
    printf '%s\t%s\n' 'plaintext-modul-webhooks/src/main/resources/db/migration/V1784718156__create_webhook_tables.sql' 'abc1' > "$t/m5.blobs"
    printf '%s\t%s\n' 'plaintext-modul-webhooks/src/main/resources/db/migration/V1784718156__create_webhook_tables.sql' 'def2' > "$t/m5b.blobs"
    if ! nur_umzuege "$t/r5.tsv" "$t/m5.tsv" "$t/r5.blobs" "$t/m5.blobs" \
       || nur_umzuege "$t/r5.tsv" "$t/m5.tsv" "$t/r5.blobs" "$t/m5b.blobs" \
       || nur_umzuege "$t/app.tsv" "$t/root.tsv" "$t/r5.blobs" "$t/m5.blobs"; then
        echo "::error::Selbsttest fehlgeschlagen — nur_umzuege erkennt den Umzug gleicher Datei nicht oder laesst anderen Inhalt bzw. anderen Namen durch."
        return 1
    fi

    echo "Selbsttest bestanden: eine kuenstliche Dublette ueber Repo-Grenzen wird mit BEIDEN Fundorten rot; saubere Staende (U…, R__, Datei ausserhalb db/migration) bleiben gruen; eine repo-INTERNE Dublette wird hier nicht mitgemeldet; Registry-Auszug und NULL-Ausnahme fuer Modul-Repos stimmen; Umzug gleicher Datei ist Hinweis, anderer Inhalt oder Name bleibt rot."
    return 0
}

# ── Lauf ──────────────────────────────────────────────────────────────────────
WURZEL='.'
EIGENES=''
PR_NUMMER=''
FAMILIE=''
OFFENE_PRS=ja

if [ "${1:-}" = "--selbsttest" ]; then
    selbsttest
    exit $?
fi

while [ $# -gt 0 ]; do
    case "$1" in
        --eigenes)  EIGENES="${2:-}"; shift 2 || true ;;
        --eigenes=*) EIGENES="${1#--eigenes=}"; shift ;;
        --pr)       PR_NUMMER="${2:-}"; shift 2 || true ;;
        --pr=*)     PR_NUMMER="${1#--pr=}"; shift ;;
        --familie)  FAMILIE="${2:-}"; shift 2 || true ;;
        --familie=*) FAMILIE="${1#--familie=}"; shift ;;
        --ohne-offene-prs) OFFENE_PRS=nein; shift ;;
        -*) echo "::error::Unbekannte Option '$1'. Aufruf: $0 <wurzel> --eigenes <owner/repo> [--pr <nr>] [--familie \"<owner/repo> …\"] [--ohne-offene-prs]"; exit 1 ;;
        *) WURZEL="$1"; shift ;;
    esac
done

[ -d "$WURZEL" ] || { echo "::error::Verzeichnis '$WURZEL' existiert nicht — der Lint haette sonst ein leeres Verzeichnis gruen gemeldet."; exit 1; }
if [ -z "$EIGENES" ]; then
    echo "::error::--eigenes <owner/repo> fehlt. Ohne den eigenen Namen wuerde das Repo gegen SICH SELBST verglichen und jede eigene Migration als Dublette gemeldet."
    exit 1
fi
command -v gh >/dev/null 2>&1 || { echo "::error::'gh' ist nicht installiert. Die Nummern der Nachbarrepos werden ueber die GitHub-API geholt (siehe Kopf dieser Datei, Punkt A/B)."; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "::error::'jq' ist nicht installiert."; exit 1; }

selbsttest || exit 1

ARBEIT="$(mktemp -d)" || exit 1
trap 'rm -rf "$ARBEIT"' EXIT

# ── Die eigenen Nummern ───────────────────────────────────────────────────────
# `git ls-files` und nicht `find`: das zaehlt nur versionierte Dateien und laesst die Kopien
# unter `target/` aussen vor. Auf GitHub steht hier bei `pull_request` der MERGE-Stand
# (actions/checkout holt ohne `ref:` refs/pull/N/merge) — also genau der Stand, der nach dem
# Merge gilt.
if ! git -C "$WURZEL" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "::error::'$WURZEL' ist kein Git-Arbeitsbaum. Der Lint braucht 'git ls-files', um Bau-Kopien unter target/ auszuschliessen."
    exit 1
fi
git -C "$WURZEL" ls-files | grep -E "$MUSTER" | sort | nummern_aus_pfaden > "$ARBEIT/eigen.tsv"
git -C "$WURZEL" ls-files -s | awk '{ split($0, s, "\t"); split(s[1], f, " "); print s[2] "\t" f[2] }' > "$ARBEIT/eigen.blobs"
EIGEN_ANZAHL="$(grep -c . "$ARBEIT/eigen.tsv" || true)"
echo "Eigenes Repo ${EIGENES}: $EIGEN_ANZAHL Flyway-Migrationen im ausgecheckten Stand."

if [ "$EIGEN_ANZAHL" -eq 0 ]; then
    echo "Keine Migrationen in diesem Repo — nichts mit den Nachbarrepos zu vergleichen."
    exit 0
fi

if [ -z "$FAMILIE" ]; then
    MODULE="$(modul_repos)" || exit 1
    echo "Familie: $(printf '%s\n' "$FAMILIE_VORGABE" | grep -c .) Kern-Repos + $(printf '%s\n' "$MODULE" | grep -c .) Modul-Repos (${MODUL_PRAEFIX}*, Live-Liste + Registry)."
    FAMILIE="$FAMILIE_VORGABE
$MODULE"
fi

FEHLER=0

# ── Teil 1 (BLOCKIEREND): gegen den master-Stand der Nachbarrepos ─────────────
# Blockierend, weil ein Treffer hier eine ECHTE, bereits bestehende Kollision ist: die fremde
# Migration liegt auf master, sie ist da. Mergen hiesse, den Kontextstart der Anwendung zu
# brechen. Die Abhilfe ist eine Minute Arbeit (eigene Nummer per './getflywaynr' neu ziehen).
for REPO in $FAMILIE; do
    [ "$REPO" = "$EIGENES" ] && continue

    if ! FREMD_BLOBS="$ARBEIT/fremd.blobs" fremde_pfade "$REPO" > "$ARBEIT/fremd.pfade"; then
        FEHLER=1
        continue
    fi
    FREMD_ANZAHL="$(grep -c . "$ARBEIT/fremd.pfade" || true)"

    # PLAUSIBILITAET. Alle Kern-Repos der Familie haben Migrationen (gezaehlt 08.09.2026: app 155,
    # guild 47, schuetu 18, iot 13; guild seit 26.11.2026 ohne). Kommen null zurueck, ist entweder
    # der Abruf schiefgegangen (leerer Baum bei fehlender Berechtigung) oder das Repo hat
    # wirklich keine Migrationen mehr; im zweiten Fall gehoert es aus FAMILIE_VORGABE
    # gestrichen. Beide Faelle brauchen eine Hand — ein stilles "0 Nummern, also kein
    # Treffer" waere der gruene Lauf, der nichts belegt.
    if [ "$FREMD_ANZAHL" -eq 0 ] && null_erlaubt "$REPO"; then
        echo "  ${REPO}: keine Migrationen (Modul-Repo, Baum gelesen)."
        continue
    fi
    if [ "$FREMD_ANZAHL" -eq 0 ]; then
        echo "::error::Von '${REPO}' kamen NULL Migrationen zurueck. Alle Repos der Familie haben welche — entweder ist der Abruf fehlgeschlagen (Leserecht des Tokens pruefen) oder das Repo hat keine Migrationen mehr und gehoert aus FAMILIE_VORGABE in $(basename "$0") gestrichen."
        FEHLER=1
        continue
    fi

    nummern_aus_pfaden < "$ARBEIT/fremd.pfade" > "$ARBEIT/fremd.tsv"
    BEFUND="$(schnittmenge_melden "$ARBEIT/eigen.tsv" "$ARBEIT/fremd.tsv" "$EIGENES" "$REPO")"
    if [ $? -ne 0 ] && nur_umzuege "$ARBEIT/eigen.tsv" "$ARBEIT/fremd.tsv" "$ARBEIT/eigen.blobs" "$ARBEIT/fremd.blobs"; then
        echo "  ${REPO}: gemeinsame Nummern sind UMZUEGE (gleicher Dateiname, gleicher Inhalt) — Hinweis, nicht rot (Karte 2621):"
        printf '%s\n' "$BEFUND"
    elif [ -n "$BEFUND" ]; then
        echo "Dieselbe Flyway-Versionsnummer in ${EIGENES} und in ${REPO} (master):"
        printf '%s\n' "$BEFUND"
        FEHLER=1
    else
        echo "  ${REPO}: $FREMD_ANZAHL Migrationen, keine gemeinsame Nummer."
    fi
done

# ── Teil 2 (NUR WARNUNG): gegen die offenen Pull Requests der Familie ─────────
# Restluecke 2 aus Karte 1121: zwei gleichzeitig offene Zweige sehen einander nicht. Weder der
# Merge-Ref noch `--basis origin/master` kennen einen Zweig, der noch nicht gemergt ist.
#
# WARUM NUR EINE WARNUNG — und warum das nicht bloss Bequemlichkeit ist:
#   * Der Befund ist NICHT SELBSTVERSCHULDET. Wessen PR rot wird, entscheidet allein, wer
#     spaeter laeuft. Ein PR, der rot ist, weil jemand anders zeitgleich arbeitet, ist der
#     schnellste Weg, eine Regel unglaubwuerdig zu machen.
#   * Der Befund ist FLUECHTIG. Wird der andere PR geschlossen statt gemergt, war die Warnung
#     gegenstandslos — und ein blockierender Befund, den man durch Nichtstun aufloest, erzieht
#     zum Wegklicken.
#   * Er wird SPAETER OHNEHIN BLOCKIEREND. Sobald der andere Zweig auf master liegt, greift
#     Teil 1 bzw. flyway-dubletten-lint.sh. Es geht hier um Vorwarnzeit, nicht um die
#     Absicherung selbst — die steht woanders.
# Wer daraus ein `exit 1` macht, dreht die Beweislast um: dann blockiert nicht mehr die
# Kollision, sondern die Gleichzeitigkeit.
if [ "$OFFENE_PRS" = ja ]; then
    echo
    echo "Vorwarnung: offene Pull Requests der Familie (nur Hinweis, faerbt nichts rot)."
    WARNUNGEN=0
    for REPO in $FAMILIE; do
        offene_pr_pfade "$REPO" > "$ARBEIT/pr.roh" || continue
        [ -s "$ARBEIT/pr.roh" ] || continue

        while IFS=$'\t' read -r NR TITEL PFAD; do
            [ -n "$PFAD" ] || continue
            # Der eigene PR ist kein fremder Zweig. Ohne diese Zeile meldete jeder PR mit einer
            # Migration sich selbst.
            [ "$REPO" = "$EIGENES" ] && [ -n "$PR_NUMMER" ] && [ "$NR" = "$PR_NUMMER" ] && continue
            NUMMER="$(version_aus_pfad "$PFAD")"
            # grep_q statt grep -q: siehe Kopf. Mit `grep -qx` galt eine doppelte Nummer als
            # frei, sobald eigen.tsv den Pipe-Puffer uebersteigt.
            if cut -f1 "$ARBEIT/eigen.tsv" | grep_q -x "$NUMMER"; then
                WARNUNGEN=$((WARNUNGEN + 1))
                echo "::warning::Flyway-Nummer $NUMMER wird auch im OFFENEN PR ${REPO}#${NR} vergeben (${PFAD} — \"${TITEL}\"). Beide Zweige sind fuer sich gruen; wer zuletzt mergt, faerbt rot. Wer zuerst mergt, gewinnt die Nummer — der andere zieht sie per './getflywaynr' neu."
            fi
        done < "$ARBEIT/pr.roh"
    done
    if [ "$WARNUNGEN" -eq 0 ]; then
        echo "  Kein offener Pull Request der Familie belegt eine der eigenen Nummern."
    fi
fi

if [ "$FEHLER" -ne 0 ]; then
    echo "::error::Dieselbe Flyway-Versionsnummer in zwei Repos, deren Module in EINEM Klassenpfad landen. Flyway scannt classpath:db/migration ueber den ganzen Klassenpfad und bricht beim Kontextstart ab ('Found more than one migration with version …') — sichtbar wird das dann weit weg von der Ursache, etwa als roter Playwright-Lauf. Abhilfe: die eigene Migration umbenennen, Nummer per './getflywaynr' neu ziehen."
    exit 1
fi

echo
echo "Keine Flyway-Nummer doppelt ueber Repo-Grenzen — sauber."
