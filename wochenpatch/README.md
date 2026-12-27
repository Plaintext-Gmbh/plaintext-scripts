# wochenpatch — woechentlicher Patch-Release aller Anwendungen (Karte 1340)

Auftrag Daniel, 28.09.2026: den an diesem Tag von Hand gefahrenen Ablauf (Renovate-Updates,
bauen, testen, releasen, deployen) jeden Sonntag automatisch per Woodpecker. SonarQube gehoert
nicht dazu.

## Dateien

| Datei | Zweck |
|---|---|
| `lauf.sh` | Ablauf ueber alle Repos, Modus `trocken` (Vorgabe), `pr` oder `ausrollen` |
| `freigabe.sh` | Woodpecker: cron = `ausrollen`, manual nur mit Variable `wochenpatch` |
| `maven-patch.sh` | Patch- und Minor-Updates per versions-maven-plugin (erste Stelle bleibt, Datums-/Kalenderversionen und eigene Versionen `plaintext-*` nie) |
| `owasp-tote-suppressionen.sh` | entfernt gepinnte OWASP-Suppressionen, deren Version nicht mehr auf dem Klassenpfad liegt |
| `projectmind-patch.sh` | `cargo update` + `pnpm update` mit Tests |
| `lib.sh` | Warten auf PR-Pruefungen und push-Laeufe (Woodpecker-API), Release-Version lesen |
| `../.woodpecker/wochenpatch.yml` | der Job (Cron `wochenpatch`, Sonntag 04:07 UTC) |
| `../test-wochenpatch.sh` | Testharnisch ohne Netz (mvn-, gh-, curl-Attrappen, lokale Repos) |

## Auswahl der Updates

Entscheid Daniel, 29.09.2026: **Patch und Minor automatisch, Major nie.**

- Maven: `allowMajorUpdates=false`, `allowMinorUpdates=true`, danach der majorwaechter in
  `maven-patch.sh`: er nimmt jede Aenderung zurueck, deren erste Stelle springt oder deren Schema
  nicht Zahl.Zahl[.Zahl] ist (reine Datumszahl wie `20240101`, Kalenderversion wie `2024.1.0`).
  Vorabversionen (alpha, beta, RC, M, SNAPSHOT) sind ausgeschlossen.
- Fremder Maven-Parent (Spring Boot in root): nur Patch automatisch, ein neueres Minor steht als `HINWEIS` im
  Bericht (Karte 3367), weil es alle Anwendungen auf einmal trifft.
- ProjectMind: `cargo update` und `pnpm update` bleiben in den Bereichen aus `Cargo.toml` bzw.
  `package.json` (`^`: Minor ab 1.0, bei 0.x nur Patch).

## Modi

| Modus | Wirkung |
|---|---|
| `trocken` | Vorflug: klonen, patchen, OWASP, `test-compile`, fremde PRs und offene master-Laeufe ansehen, Bericht je Repo. Kein Push, kein PR, kein Merge, kein Pushover. |
| `pr` | je Repo ein PR `wochenpatch/<datum>`, nichts wird gemergt |
| `ausrollen` | mergen und Releases abwarten, siehe unten. Entscheid Daniel 29.09.2026; der Cron faehrt diesen Modus. |

Von Hand in Woodpecker: *Run pipeline* mit der Variable `wochenpatch = trocken|pr|ausrollen`.
Ohne Variable endet jeder Step sofort gruen (freigabe.sh).

## Was er tut und was nicht (Karte 3010)

Die Anwendungen sind reine Hüllen: `/nosec/version` meldet die root-Version, ein Merge in app, guild oder
schuetu startet PROD nicht neu. Drei Werkzeuge teilen sich die Arbeit:

| Werkzeug | Aufgabe | Wann |
|---|---|---|
| Wochenpatch (hier) | Fremdabhängigkeiten in root, app, guild, schuetu und ProjectMind | So 04:07 UTC |
| `ci-bump-agent` (plaintext-devops) | root-Parent, app-Version, `plaintext-modul-*` | So, Di, Do 03:00 |
| `huellen-ausrollen` (plaintext-config) | neueste root als Hülle auf alle Instanzen, Beleg `/nosec/version` | nach dem bump-agent |

Das root-Release vom Sonntag geht also am Dienstag live. Sofort: `huellen-ausrollen <root-version>` von Hand.

## Ablauf im Modus `ausrollen`

root → app → guild → schuetu → ProjectMind, nacheinander. Je Maven-Repo: PR, Prüfungen grün, Squash-Merge,
push-Lauf des Merge-Commits grün, neues Release-Tag. guild besteht nur noch aus Tests und hat kein Release.
Die Repos hängen nicht voneinander ab, die Reihenfolge begrenzt nur die Last. Die erste rote Prüfung beendet
den Lauf. Er ist wiederaufsetzbar: ein schon gepatchtes Repo meldet «nichts zu patchen».

## Einrichtung in Woodpecker (erledigt 29.09.2026, Karte 1340)

1. `plaintext-scripts` in Woodpecker aktiviert, **Repo-Timeout 360 min**. Karte 2806 setzte es am 07.12.2026 mit
   allen anderen Repos auf 30 min, der Lauf 10/156 (13.12.) wurde deshalb nach 30 min abgebrochen, ohne Meldung.
2. Secrets am Repo, Ereignisse nur `cron` und `manual` (das Repo ist oeffentlich):
   `mvn_deploy_token` (GitHub-PAT, Vault `github.mvn-deploy-pat (daniel-marthaler)`),
   `woodpecker_token` (Vault `woodpecker.api-token`), `pushover_app_token` und
   `pushover_user_key` (Vault `Pushover API (motionEye + plaintext-boot CI)`).
3. Cron `wochenpatch`, `7 4 * * 0`, Zweig `master`, eingeschaltet.
4. Erst danach `.woodpecker/wochenpatch.yml` mit den `from_secret`-Zeilen.

## Vorprüfung und Meldung (Karten 1419, 3010)

- **Vorprüfung vor root:** Der Job liest in allen Repos die offenen PRs. Ein fremder PR sperrt nur sein Repo; es
  wird übersprungen und gemeldet, die übrigen laufen. Bis Karte 3010 hielt er alles an: 7 der 10 Cron-Läufe vom
  18.10. bis 20.12.2026 endeten so. Sind PRs oder Woodpecker nicht lesbar, endet `ausrollen`, ohne etwas zu ändern.
- **Nicht fremd** sind Drafts (Karte 2762), `renovate/`, `dependabot/`, `wochenpatch/` und die Zweige des bump-agent
  (`chore/root-autobump`, `chore/root-bump-`, `chore/modul-bump-`, `chore/groupid-`). Sie bleiben offen.
- **Pushover:** Abbruchgrund, `Liegengeblieben: …` und `Uebersprungen: …` stehen vorn, der Text wird unter 1024 Zeichen
  gekürzt (Grenze der Pushover-API), mit Link auf den Woodpecker-Lauf. Der Versand steht im Log
  (`Pushover gesendet …` oder `FEHLER Pushover: rc=…`). Fehlt Skript oder Token, ist das ein
  Fehler: ein sonst gelungener Lauf endet dann mit Exit 4.

## Bekannte Grenzen

- Der Deploy-Slot (Karte 413) wird nicht belegt und nicht gebraucht: der Lauf startet PROD nicht neu. Vor jedem
  Merge wartet er bis zu 90 min, bis im selben Repo kein Lauf auf `master` offen ist (der bump-agent merged sonntags auch).
- fwtool (seit 28.10.2026 wieder aktiv) und die `plaintext-modul-*`-Repos sind nicht dabei.
- Rotiert das GitHub-PAT, muss auch das Secret `mvn_deploy_token` an plaintext-scripts neu.
- Majors bleiben liegen und stehen weiter im Renovate-Dashboard.
