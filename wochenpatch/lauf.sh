#!/usr/bin/env bash
# wochenpatch/lauf.sh — der woechentliche Patch-Release aller Anwendungen (Karte 1340).
#
# Auftrag Daniel, 28.09.2026: den Ablauf dieses Tages (Renovate-Updates, bauen, testen, releasen,
# deployen) als Skripte in plaintext-scripts, jeden Sonntag per Woodpecker-Job.
# SonarQube ist NICHT Teil davon (Daniel: "geht natuerlich nicht per Script").
#
# AUFRUF
#   wochenpatch/lauf.sh                  # Modus aus WOCHENPATCH_MODUS, Vorgabe "trocken"
#
# MODI (WOCHENPATCH_MODUS)
#   trocken    Vorflug ohne Wirkung: klonen, patchen, OWASP pruefen, test-compile, offene fremde
#              PRs und laufende Deploys ansehen — und je Repo berichten, was ein echter Lauf
#              taete. Kein Push, kein PR, kein Merge, keine Pushover-Meldung.
#   pr         Je Repo ein PR "wochenpatch/<datum>" mit allen Patch-Updates. Nichts wird gemergt.
#   ausrollen  root -> app -> guild -> schuetu nacheinander: PR, CI, Squash-Merge, push-Lauf (und
#              Release) abwarten. ProjectMind bekommt einen Patch-Release (Tag).
#   "ausrollen" hat Daniel am 29.09.2026 freigegeben (Karte 1340); der Sonntags-Cron faehrt ihn.
#
# WAS DER WOCHENPATCH NICHT TUT (Karte 3010, reine Huellen): Er hebt NUR Fremdabhaengigkeiten.
#   root-Parent, app-Version und plaintext-modul-* hebt der bump-agent (plaintext-devops), die neue
#   Huelle bringt huellen-ausrollen (plaintext-config) auf PROD, beide So/Di/Do 03:00 auf zorin01.
#   Ein Merge hier startet PROD nicht neu; deshalb kein Warten auf /nosec/version.
#
# LEITPLANKEN
#   - Patch- und Minor-Spruenge (gleiche erste Stelle), Majors bleiben dem Renovate-Dashboard;
#     Datums-/Kalenderversionen nie automatisch (Entscheid Daniel 29.09.2026, maven-patch.sh).
#   - Abbruch bei der ersten roten Pruefung: der PR bleibt offen, nichts danach wird gemergt.
#   - Kein Merge in einem Repo, in dem ein fremder PR offen ist: dieses Repo wird uebersprungen und
#     gemeldet. Die Repos haengen nicht voneinander ab, die uebrigen laufen weiter (Karte 3010).
#   - Vor jedem Merge: kein offener Woodpecker-Lauf auf master DESSELBEN Repos (zwei Releases
#     nebeneinander scheitern am Push).
#   - Am Ende eine Pushover-Meldung mit dem Bericht.
#
# UMGEBUNG (Woodpecker-Secrets): GH_TOKEN (Klon, PR, Merge, Workflow-Dispatch), WOODPECKER_TOKEN
# (laufende Deploys lesen), PUSHOVER_APP_TOKEN, PUSHOVER_USER_KEY. Werkzeuge: git, gh, mvn (Java 25), python3, curl; fuer ProjectMind cargo, node 22.
set -euo pipefail
# Ohne inherit_errexit liefe eine Funktion in $(...) nach einem Fehler einfach weiter.
shopt -s inherit_errexit
HIER="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=wochenpatch/lib.sh
. "$HIER/lib.sh"
MODUS="${WOCHENPATCH_MODUS:-trocken}"
case "$MODUS" in trocken|pr|ausrollen) ;; *) echo "unbekannter Modus: $MODUS" >&2; exit 2 ;; esac
# TEIL: maven | projectmind | alles — der Woodpecker-Job faehrt beide Teile in eigenen Images.
TEIL="${WOCHENPATCH_TEIL:-alles}"
ARBEIT="${WOCHENPATCH_ARBEIT:-$(mktemp -d)}"
if [ "$TEIL" != projectmind ]; then : > "$WP_BERICHT"; fi   # der zweite Teil haengt an
bericht "Wochenpatch $WP_DATUM, Modus $MODUS, Teil $TEIL"
git_zugang
maven_einrichten

# repo | Release ja/nein (nein = der Merge veroeffentlicht nichts: plaintext-guild besteht nur noch
# aus Tests, seine Module liegen in eigenen Repos)
REPOS="
plaintext-root|ja
plaintext-app|ja
plaintext-guild|nein
plaintext-schuetu|ja
"
# iot ist auf GitHub archiviert. fwtool war es bis 28.10.2026 und ist nicht wieder aufgenommen.
GESPERRT=""   # Repos mit fremdem PR, von der Vorpruefung gefuellt

klone() {   # $1 = repo
    local ziel="$ARBEIT/$1"
    rm -rf "$ziel"
    git clone -q --depth 50 "$WP_GIT_BASIS/$1.git" "$ziel" >&2
    git -C "$ziel" config user.name "${WP_GIT_NAME:-plaintext wochenpatch}"
    git -C "$ziel" config user.email "${WP_GIT_MAIL:-renovate@plaintext.ch}"
    git -C "$ziel" checkout -q -b "$WP_ZWEIG"
    echo "$ziel"
}

offene_prs() {   # $1 repo -> je offenem PR eine Zeile "<nr> <zweig> <isDraft>"; Rueckgabe != 0, wenn gh scheitert
    gh pr list -R "$WP_ORG/$1" --state open --limit 100 --json number,headRefName,isDraft \
        --jq '.[] | "\(.number) \(.headRefName) \(.isDraft)"'
}

# Fremd ist ein offener PR, der weder von Renovate/Dependabot noch von einem Wochenpatch noch vom
# bump-agent stammt. Dessen PRs (chore/root-autobump, root-bump-*, modul-bump-*, groupid-*) aendern nur
# eigene Versionen, der Wochenpatch nur fremde: sie stoeren sich nicht (Karte 3010) und bleiben offen.
# Draft-PRs zaehlen nicht als fremd (Entscheid Daniel 07.12.2026, Karte 2762).
fremde_pr_liste() {   # $1 repo -> die fremden PRs in einer Zeile "#<nr> <zweig> ..."
    local alle nr zweig draft liste=""
    alle="$(offene_prs "$1")" || return 1
    while read -r nr zweig draft; do
        [ -n "$nr" ] && [ "$draft" != true ] || continue
        case "$zweig" in
            renovate/*|dependabot/*|wochenpatch/*) ;;
            chore/root-autobump*|chore/root-bump-*|chore/modul-bump-*|chore/groupid-*) ;;
            *) liste="$liste #$nr $zweig" ;;
        esac
    done <<<"$alle"
    echo "${liste# }"
}

# Vorpruefung: Ein fremder PR sperrt nur SEIN Repo. Bis Karte 3010 hielt er den ganzen Lauf an, weil
# die Kinder der eben veroeffentlichten root-Version folgten; diese Kopplung gibt es nicht mehr.
# Was gar nicht pruefbar ist (gh, Woodpecker-API), bricht ab, bevor irgendetwas veraendert ist.
vorpruefung() {
    local repo release liste rc
    while IFS='|' read -r repo release; do
        [ -n "$repo" ] || continue
        liste="$(fremde_pr_liste "$repo")" || die "Vorpruefung: $repo: offene PRs nicht lesbar (gh), nichts veraendert"
        if [ -n "$liste" ]; then
            GESPERRT="$GESPERRT $repo "
            bericht "Vorpruefung: $repo: fremde PRs offen: $liste"
        fi
        rc=0; deploy_laeuft_nicht "$repo" || rc=$?
        case "$rc" in
            0) ;;
            1) bericht "Vorpruefung: $repo: Lauf auf master offen (ausrollen wartet vor dem Merge)" ;;
            *) if [ "$MODUS" = ausrollen ]; then die "Vorpruefung: $repo: Woodpecker-Laeufe nicht lesbar, nichts veraendert"; fi
               bericht "Vorpruefung: $repo: Woodpecker-Laeufe NICHT lesbar (ausrollen wuerde abbrechen)" ;;
        esac
    done <<<"$REPOS"
    [ -n "$GESPERRT" ] || bericht "Vorpruefung: keine fremden PRs offen"
}

pruefe_lokal() {   # $1 = Verzeichnis, $2 = repo
    ( cd "$1"
      [ -f scripts/docs/gen-readme-tabellen.py ] && python3 scripts/docs/gen-readme-tabellen.py >&2
      mvn -q -B -DskipTests -Dmaven.build.cache.enabled=false test-compile >&2 )
}

# Ein Maven-Repo patchen, PR eroeffnen, im Modus "ausrollen" mergen und den push-Lauf abwarten.
maven_repo() {   # $1 repo  $2 Release ja/nein
    local repo="$1" release="$2" dir aenderungen owasp pr nr alt neu betreff liste sha rc=0
    dir="$(klone "$repo")"
    aenderungen="$("$HIER/maven-patch.sh" "$dir")" || die "$repo: maven-patch.sh rot"
    owasp="$("$HIER/owasp-tote-suppressionen.sh" "$dir")" || die "$repo: OWASP-Pruefung (test-compile + dependency:list) rot"
    if git -C "$dir" diff --quiet; then bericht "$repo: nichts zu patchen${aenderungen:+ — $(tr '\n' ';' <<<"$aenderungen")}"; return 0; fi
    pruefe_lokal "$dir" "$repo" || die "$repo: test-compile rot, kein PR"
    betreff="chore(deps): Wochenpatch $WP_DATUM"
    if [ "$MODUS" = trocken ]; then
        bericht "$repo: wuerde PR \"$betreff\" eroeffnen, test-compile gruen"
        bericht "$(sed 's/^/  /' <<<"$aenderungen")"
        [ -z "$owasp" ] || bericht "  OWASP entfernt: $(tr '\n' ' ' <<<"$owasp")"
        if [[ "$GESPERRT" == *" $repo "* ]]; then bericht "  ausrollen: UEBERSPRUNGEN, fremder PR offen"
        elif [ "$release" = ja ]; then bericht "  ausrollen: Squash-Merge, Release nach $(release_version "$dir") abwarten"
        else bericht "  ausrollen: Squash-Merge, push-Lauf abwarten (kein Release)"; fi
        return 0
    fi
    git -C "$dir" add -A
    git -C "$dir" commit -q -F - <<MSG
$betreff

Patch-Updates (wochenpatch/lauf.sh, Karte 1340):
$aenderungen
${owasp:+
Entfernte OWASP-Suppressionen (gepinnte Version nicht mehr auf dem Klassenpfad):
$owasp}
MSG
    git -C "$dir" push -q -u origin "$WP_ZWEIG"
    pr="$(gh pr create -R "$WP_ORG/$repo" --head "$WP_ZWEIG" --title "$betreff" \
          --body "$(printf 'Automatischer Wochenpatch (Karte 1340).\n\n```\n%s\n```\n%s' "$aenderungen" "${owasp:+OWASP entfernt: $owasp}")")"
    nr="${pr##*/}"
    bericht "$repo: PR #$nr — $(tr '\n' ';' <<<"$aenderungen")"
    [ "$MODUS" = ausrollen ] || return 0

    warte_auf_pruefungen "$repo" "$nr" 120 || { pruefungen_befund "$repo" "$nr"; die "$repo: Pruefungen von PR #$nr nicht gruen, Lauf endet hier"; }
    # Seit der Vorpruefung kann ein fremder PR dazugekommen sein.
    liste="$(fremde_pr_liste "$repo")" || die "$repo: offene PRs nicht lesbar (gh), kein Merge"
    if [ -n "$liste" ]; then bericht "Uebersprungen: $repo, fremde PRs offen: $liste (PR #$nr bleibt offen)"; return 0; fi
    warte_auf_deploy_ruhe "$repo" 90 || die "$repo: Lauf auf master offen oder nicht lesbar, kein Merge (PR #$nr bleibt offen)"
    alt="$(release_version "$dir")"
    gh pr merge "$nr" -R "$WP_ORG/$repo" --squash --delete-branch --subject "$betreff (#$nr)" >&2
    # Auf den Lauf DIESES Merges warten statt eine feste Zeit auf den Release-Commit: ein roter Lauf
    # faellt sofort auf (am 25.10. und 01.11.2026 blieb der Grund verborgen), ein langsamer stoert nicht.
    sha="$(gh pr view "$nr" -R "$WP_ORG/$repo" --json mergeCommit --jq '.mergeCommit.oid // ""')"
    [ -n "$sha" ] || die "$repo: Merge-Commit von PR #$nr nicht lesbar"
    warte_auf_pipeline "$repo" "$sha" 120 || rc=$?
    [ "$rc" = 0 ] || die "$repo: PR #$nr gemergt, aber der push-Lauf zu ${sha:0:8} ist nicht gruen (rc $rc)"
    if [ "$release" = nein ]; then bericht "$repo: gemergt, push-Lauf gruen (kein Release)"; return 0; fi
    neu="$(release_version "$dir")"
    [ -n "$neu" ] && [ "$neu" != "$alt" ] || die "$repo: push-Lauf gruen, aber kein neues Release-Tag"
    bericht "$repo: Release $alt -> $neu"
}

projectmind() {
    local dir nr bot liste
    dir="$(klone projectmind)"
    "$HIER/projectmind-patch.sh" "$dir" >/dev/null || die "projectmind: Pruefungen rot"
    if git -C "$dir" diff --quiet; then bericht "projectmind: nichts zu patchen"; return 0; fi
    if [ "$MODUS" = trocken ]; then
        bericht "projectmind: wuerde PR eroeffnen, Pruefungen gruen — $(git -C "$dir" diff --stat | tail -1)"
        bericht "  ausrollen: Squash-Merge, release.yml bump=patch, Cargo.lock auf den Release-PR, Tag"
        return 0
    fi
    git -C "$dir" add Cargo.lock app/package.json app/pnpm-lock.yaml
    git -C "$dir" commit -q -m "chore(deps): Wochenpatch $WP_DATUM (cargo update, pnpm update)"
    git -C "$dir" push -q -u origin "$WP_ZWEIG"
    nr="$(gh pr create -R "$WP_ORG/projectmind" --head "$WP_ZWEIG" --title "chore(deps): Wochenpatch $WP_DATUM" --body "Automatischer Wochenpatch (Karte 1340)." | sed 's|.*/||')"
    bericht "projectmind: PR #$nr"
    [ "$MODUS" = ausrollen ] || return 0
    warte_auf_pruefungen projectmind "$nr" 60 || { pruefungen_befund projectmind "$nr"; die "projectmind: PR #$nr nicht gruen"; }
    liste="$(fremde_pr_liste projectmind)" || die "projectmind: offene PRs nicht lesbar (gh), kein Merge"
    if [ -n "$liste" ]; then bericht "Uebersprungen: projectmind, fremde PRs offen: $liste (PR #$nr bleibt offen)"; return 0; fi
    gh pr merge "$nr" -R "$WP_ORG/projectmind" --squash --delete-branch >&2
    # Release: der Bot-PR startet seine Pflichtpruefungen nicht selbst und laesst Cargo.lock aus.
    gh workflow run release.yml -R "$WP_ORG/projectmind" -f bump=patch
    for _ in $(seq 1 40); do
        bot="$(gh pr list -R "$WP_ORG/projectmind" --state open --json number,headRefName --jq '[.[]|select(.headRefName|startswith("release/v"))][0].headRefName // ""')"
        [ -n "$bot" ] && break; sleep 15
    done
    [ -n "$bot" ] || die "projectmind: kein Release-PR entstanden"
    git -C "$dir" fetch -q origin "+refs/heads/$bot:refs/remotes/origin/$bot"
    git -C "$dir" checkout -q -B "$bot" "origin/$bot"
    ( cd "$dir" && cargo update -w >&2 )
    git -C "$dir" commit -q -a -m "chore(release): Cargo.lock nachgezogen" || git -C "$dir" commit -q --allow-empty -m "ci: Pflichtpruefungen anstossen"
    git -C "$dir" push -q origin "$bot"
    nr="$(gh pr list -R "$WP_ORG/projectmind" --head "$bot" --json number --jq '.[0].number')"
    warte_auf_pruefungen projectmind "$nr" 60 || { pruefungen_befund projectmind "$nr"; die "projectmind: Release-PR #$nr nicht gruen"; }
    gh pr merge "$nr" -R "$WP_ORG/projectmind" --squash --delete-branch >&2
    git -C "$dir" fetch -q origin master
    git -C "$dir" tag -a "${bot#release/}" origin/master -m "ProjectMind ${bot#release/} (Wochenpatch $WP_DATUM)"
    git -C "$dir" push -q origin "${bot#release/}"
    bericht "projectmind: ${bot#release/} getaggt, Release-Build laeuft"
}

# Pushover nimmt hoechstens 1024 Zeichen; der Bericht eines vollen Laufs ist laenger. Deshalb steht
# der Abbruchgrund und was liegengeblieben ist VORN, der Rest wird gekuerzt (voller Bericht im Log).
# Der Versand selbst wird belegt (Karte 1419): Ergebnis und Rueckgabewert ins Log, ein fehlendes
# Skript oder Token ist ein Fehler, kein stilles Ueberspringen — der Job endet dann rot.
melden() {
    local status="$1" text rc=0 aus
    if [ "$MODUS" = trocken ] || [ "${WP_PUSHOVER:-ja}" = nein ]; then return 0; fi
    local skript="${WP_PUSHOVER_SKRIPT:-$HIER/../pushover}"
    [ -x "$skript" ] || { log "FEHLER Pushover: Skript $skript fehlt, nichts gemeldet"; return 1; }
    if [ -z "${PUSHOVER_APP_TOKEN:-}" ] || [ -z "${PUSHOVER_USER_KEY:-}" ]; then
        log "FEHLER Pushover: PUSHOVER_APP_TOKEN oder PUSHOVER_USER_KEY fehlt, nichts gemeldet"; return 1
    fi
    text="$( { grep -E '^(ABBRUCH|Liegengeblieben|Uebersprungen):' "$WP_BERICHT" || true; grep -v -E '^(ABBRUCH|Liegengeblieben|Uebersprungen):' "$WP_BERICHT" || true; } )"
    if [ "${#text}" -gt 1000 ]; then text="${text:0:960}
… gekuerzt, voller Bericht im Woodpecker-Log"; fi
    aus="$("$skript" -t "Wochenpatch $WP_DATUM: $status" ${CI_PIPELINE_URL:+-u "$CI_PIPELINE_URL" -U "Woodpecker-Lauf"} "$text" 2>&1)" || rc=$?
    if [ "$rc" = 0 ]; then log "Pushover gesendet ($status, ${#text} Zeichen)${aus:+: $aus}"
    else log "FEHLER Pushover: rc=$rc ${aus}"; fi
    return "$rc"
}
# EXIT statt ERR: `die` endet mit exit 1, und ein exit loest ERR nicht aus — die Abbruchmeldung
# waere sonst genau in den Faellen ausgeblieben, fuer die sie da ist.
ende() {
    local rc=$? mrc=0
    if [ "$rc" != 0 ]; then
        [ -z "${OFFEN:-}" ] || bericht "Liegengeblieben:${OFFEN}"
        melden ABGEBROCHEN || mrc=$?
    elif [ "$TEIL" != maven ]; then melden fertig || mrc=$?; fi
    cat "$WP_BERICHT" >&2
    # Ein gelungener Lauf ohne Meldung soll im Woodpecker rot erscheinen, sonst merkt es niemand.
    if [ "$rc" = 0 ] && [ "$mrc" != 0 ]; then exit 4; fi
}
trap ende EXIT

OFFEN=""
if [ "$TEIL" != projectmind ]; then
    # Was bei einem Abbruch liegenbleibt: das Repo, an dem es scheitert, und alle danach.
    OFFEN="$(awk -F'|' 'NF > 1 { printf " %s", $1 }' <<<"$REPOS")"
    vorpruefung
    while IFS='|' read -r repo release; do
        [ -n "$repo" ] || continue
        if [ "$MODUS" = ausrollen ] && [[ "$GESPERRT" == *" $repo "* ]]; then
            bericht "Uebersprungen: $repo, fremde PRs offen"
        else
            maven_repo "$repo" "$release" </dev/null
        fi
        OFFEN="${OFFEN# "$repo"}"
    done <<<"$REPOS"
fi
if [ "$TEIL" != maven ]; then projectmind; fi
