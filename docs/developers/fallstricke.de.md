# Fallstricke

Gesammelte Lehren aus der Arbeit am Carambus-Code und an seiner Werkzeugkette — jede eine, die
mindestens einmal Zeit gekostet hat, weil sie **still** zuschlägt: kein Fehler, keine Meldung,
nur ein falsches Ergebnis, das plausibel aussieht.

Diese Seite ist getrackt. Sie kommt per `git pull` in jeden Checkout und steht dort in jeder
Sitzung zur Verfügung — anders als das Gedächtnis eines einzelnen Arbeitsverzeichnisses, das
nur dort sichtbar ist, wo es entstanden ist.

**Jeder Eintrag nennt seinen Beleg** — eine Datei mit Zeilennummer oder ein nachvollziehbares
Verhalten. Ohne Beleg ist eine Regel beim nächsten Leser nicht überprüfbar und wird irgendwann
zum Aberglauben.

Hier stehen nur Lehren über **Code und Werkzeuge**. Betriebliches (Hosts, Zugänge, Datenstände)
gehört nicht in ein öffentliches Repo.

---

## Shell und Werkzeugkette

### Die Agent-Shell ist zsh, nicht bash

Unquotiertes `$VAR` wird in zsh **nicht** in Wörter zerlegt. Eine Schleife über eine Liste läuft
deshalb genau einmal statt *n*-mal — und die Prüfung darüber meldet „bestanden".

```bash
V='a b'; n=0; for x in $V; do n=$((n+1)); done; echo $n   # zsh: 1,  bash: 2
```

**Beleg:** `ps -p $$ -o comm=` liefert `/bin/zsh`.
**Ausweg:** Array bauen (`ARR=(${(f)"$(cmd)"})`) oder explizit `${=VAR}`. Bei Zählungen immer
„N von M" ausgeben und gegen die erwartete Zahl halten.

### `grep` ohne Treffer endet mit Exit 1

Das ist kein Fehler, sondern die Definition: „nichts gefunden". In einem Skript mit
`set -euo pipefail` reicht es aber, um den Lauf **ohne Meldung** zu beenden.

```bash
echo hallo | grep -v hallo   # Exit 1
```

Besonders tückisch in einer Pipeline zum Filtern:
`cmd | grep -v muster | wc -l` liefert mit `pipefail` den Status 1, sobald `grep` nichts
durchlässt — also ausgerechnet im *sauberen* Fall.

**Ausweg:** `awk '!/muster/'` statt `grep -v`; awk kennt „keine Zeile passte" nicht als
Misserfolg. Muss es grep sein: `|| true` an die Pipeline.

### Ein `grep`-Muster mit führendem `-` wird zur Option

`grep -qxF "$s"` mit `s=-Users-...` liest das Argument als Optionsbündel. Der Treffer bleibt dann
für immer aus — und bei einem `-V` im Namen druckt grep seine Versionsnummer mitten in die
Ausgabe.

**Ausweg:** das Muster immer als `grep -e "$s"` übergeben.

### `comm` braucht dieselbe Kollation wie `sort`

`LC_ALL=C sort` allein genügt nicht — `comm` selbst muss ebenfalls unter `LC_ALL=C` laufen.
Sonst vergleicht es nach einer anderen Ordnung als der, in der sortiert wurde, und meldet fast
alles als einseitig.

**Beleg:** dieselben zwei Dateilisten ergaben ohne `LC_ALL=C` beim `comm` **229** einseitige
Einträge, mit `LC_ALL=C` **5**. Die falsche Zahl ist plausibel groß und damit gefährlicher als
ein Absturz.

### BSD-`tar --exclude` ist nicht verankert

Ein Muster trifft auch **nachlaufende** Pfadkomponenten. `--exclude archive` und
`--exclude ./archive` verwerfen beide auch `handoffs/archive/`.

**Beleg:** ein Kopierlauf zählte 156 Dateien, eine frühere Messung 134 — die Differenz war genau
die Zahl der Dateien unterhalb eines *tieferen* `archive/`.
**Ausweg:** vollständig kopieren und danach **verankert** beschneiden (`rm -rf "$ziel/archive"`).
Dasselbe gilt für `diff -x`.

### `git status --porcelain` fasst unverfolgte Verzeichnisse zusammen

Ein unverfolgtes Verzeichnis erscheint als **eine** Zeile, gleichgültig wie viele Dateien darin
liegen. 673 Dateien sahen so wie ein einzelner Eintrag aus — und der wurde für einen bekannten,
harmlosen gehalten.

**Ausweg:** `git status --porcelain -uall`, wann immer die Zahl zählt.

### Ein `case`-Muster in `$( … )` braucht eine führende Klammer

Innerhalb einer Kommandosubstitution kann die schließende Klammer eines `case`-Musters die
Substitution vorzeitig beenden.

```bash
x=$( case "$v" in (*muster*) echo ja ;; esac )   # mit '(' korrekt
```

Dieselbe Zeile funktioniert außerhalb von `$( … )` tadellos — der Fehler fällt deshalb spät auf.

### `timeout(1)` und `flock(1)` gibt es auf macOS nicht

Beide fehlen, auch als `gtimeout`, sofern die GNU-Coreutils nicht installiert sind.

**Ausweg für eine Sperre:** `mkdir` ist atomar — von zwei gleichzeitigen Aufrufen kann nur einer
gewinnen. Dazu eine Altersprüfung, damit eine verwaiste Sperre nicht ewig blockiert.

**Der teure Teil ist nicht das Fehlen, sondern die Tarnung.** Ein fehlender Befehl am Anfang
einer Pipeline liefert leere Ausgabe — und `$?` gehört der *letzten* Stufe, nicht der
gescheiterten:

```bash
timeout 180 bin/rails doctor:scenarios | grep region_server | head
echo $?    # 0 — von head, nicht von timeout
```

Das liest sich wie „der Lauf hat nichts gefunden", obwohl er nie stattgefunden hat.

**Ausweg:** die Existenz vorher prüfen (`command -v timeout`) oder den Befehl einmal ungefiltert
laufen lassen, bevor man einen Filter dahinterhängt.

### POSIX-`awk` kennt `\b` nicht

macOS liefert BWK-awk, nicht GNU-awk. Die Wortgrenze `\b` ist dort undefiniert — das Muster
matcht schlicht nie, ohne Warnung.

```bash
awk '/^[Hh]ost .*\bmini\b/' ~/.ssh/config   # leer, obwohl "Host mini" existiert
```

**Ausweg:** `grep -E` verwenden (kennt `\b`), oder in awk die Grenze ausschreiben:
`/(^|[[:space:]])mini([[:space:]]|$)/`.

### zsh führt ein Kommando gar nicht aus, wenn **irgendein** Glob darin leer bleibt

Mit der zsh-Voreinstellung `NOMATCH` ist ein Glob ohne Treffer ein Fehler des *gesamten*
Kommandos — nicht nur des einen Arguments. Ein `2>/dev/null` verbirgt zusätzlich die Meldung.

```bash
ls -la "$D"/.*.sw? "$D"/*~ 2>/dev/null   # nichts, sobald NUR *~ leer ist
```

Im Beleg lag unter `.*.sw?` eine Datei — sie blieb unsichtbar, weil das zweite Muster leer war.
Der Fehlschluss („keine Swap-Datei vorhanden") hielt mehrere Minuten.

**Ausweg:** jedes Muster in einem eigenen Aufruf, oder `setopt NULL_GLOB` für den Block, oder
gleich `find <dir> -name '.*.sw?'` — `find` kennt das Problem nicht.

### `xargs` ebnet den Exit-Code des Kindes ein

`xargs` gibt **nicht** den Status des aufgerufenen Programms weiter. Auf macOS (BSD-`xargs`)
wird **jeder** Exit ungleich 0 zu **1** — gemessen:

```
Kind   0  ->  xargs 0
Kind   1  ->  xargs 1
Kind   3  ->  xargs 1
Kind 125  ->  xargs 1
Kind 255  ->  xargs 1
```

GNU-`xargs` bildet stattdessen auf 123/124/125 ab. Die Zahl ist also nicht einmal zwischen den
Plattformen gleich — verlassen kann man sich nur darauf, dass der Originalwert **weg** ist.

⚠️ Auf macOS ist das der ungünstigste Fall: ein Absturz mit 3 kommt als **1** an, und 1 ist
genau der Code, mit dem viele Werkzeuge einen **Fund** melden. Aus „das Werkzeug ist kaputt"
wird so „das Werkzeug hat etwas gefunden".

**Beleg:** der `pre-commit` von `carambus_state` sollte „Geheimnis gefunden" (1) von „Wache
abgestürzt" (3) trennen. Mit `xargs` dazwischen kam beides als 1 an — die Unterscheidung war
wirkungslos, bevor sie geschrieben war.

**Ausweg:** das Programm direkt mit einem Array aufrufen. Für Pfade mit Leerzeichen genügt
`git diff --cached -z` plus eine Leseschleife; das funktioniert auch unter bash 3.2, das macOS
noch mitliefert:

```bash
DATEIEN=()
while IFS= read -r -d '' f; do DATEIEN+=("$f"); done < <(git ... -z ...)
programm "${DATEIEN[@]}"
```

### `tar -T` steigt in Verzeichnisse aus der Liste ab

Eine Dateiliste an `tar` ist keine Auswahl, sondern eine Liste von **Startpunkten**. Steht ein
Verzeichnis darin, packt `tar` dessen gesamten Inhalt ein — jeder Ausschluss, den man vorher
mit `find` gebaut hat, ist damit wirkungslos.

```bash
# FALSCH: find gibt auch '.' aus, tar packt darüber doch alles ein
( cd "$q" && find . -path './archive' -prune -o -print0 | tar -cf - --null -T - )
```

**Beleg:** gemessen 1083 statt 57 Dateien — der Ausschluss sah im Code korrekt aus und war
vollständig wirkungslos.

**Ausweg:** `-mindepth 1` hält `.` aus der Liste, `-n` (`--norecurse`) verbietet `tar` das
Absteigen:

```bash
( cd "$q" && find . -mindepth 1 -path './archive' -prune -o -print0 \
  | tar -cf - --null -n -T - )
```

Das ist zugleich der **verankerte** Ersatz für `tar --exclude`, dessen Muster auf BSD-tar auch
gegen nachlaufende Pfadkomponenten greift (siehe oben): `-path './archive'` trifft nur das
oberste, weil `find` relativ zum Quellverzeichnis läuft.

### Overcommit stasht den Arbeitsbaum vor jedem Hook-Lauf

Bricht der Lauf ab, liegt die Arbeit in `stash@{0}` — und `git status` meldet einen **sauberen**
Baum. Wer das für Erfolg hält, committet nichts und merkt es nicht.

**Ausweg:** `git stash list | wc -l` als Kontrollgröße vor und nach dem Commit; bei Merges
`OVERCOMMIT_DISABLE=1` setzen und Lint sowie Tests von Hand fahren. Niemals blind `stash pop`.

### `hostname -s` ist auf macOS der Netzname, nicht der Rechnername

`hostname` liefert, was DHCP und Reverse-DNS des aktuellen Netzes bereitstellen, und `-s`
schneidet am ersten Punkt ab. Im gewohnten Netz ergibt das einen plausiblen Namen — im fremden
ein IP-Bruchstück:

```bash
# Heimnetz: der Router liefert einen DNS-Namen
hostname       # <rechner>.<router-domain>
hostname -s    # <rechner>           ← plausibel, jahrelang unauffällig

# Fremdes WLAN: der Router liefert nur die DHCP-Adresse
hostname       # 10.0.0.x
hostname -s    # 10                  ← IP-Bruchstück als „Rechnername"
```

Gemessen am 2026-10-25 in `carambus_state`, wo dieser Name die **Identität** des Rechners ist
(Betreff jedes Schnappschusses, Name des Vault-Fingerabdrucks, Grundlage der Richtungsfrage):
der Schnappschuss hieß `state: 10 2026-10-25 03:37`, es entstand ein dritter
Vault-Fingerabdruck `vaults/10.txt` mit 960 Zeilen, und die Richtungszeile meldete **den eigenen
Rechner als fremd** — mit dem Rat, die eigene lebende `.paul` aus dem Repo zu überschreiben.
Kein Fehler, keine Meldung, nur ein Rat, der Arbeit vernichtet.

**Ausweg:** einen statischen Namen setzen, einmal je Rechner — danach liefert `hostname -s` in
jedem Netz denselben Namen:

```bash
sudo scutil --set HostName <name>
```

Netzunabhängig lesbar sind außerdem `scutil --get LocalHostName` und `--get ComputerName`
(letzterer mit Leerzeichen, also vor der Verwendung als Dateiname zu säubern).

⚠️ **Die allgemeine Lehre: Identität nie aus dem Netz ableiten.** Wo ein Name über Besitz,
Richtung oder Dateinamen entscheidet, gehört eine Plausibilitätsprüfung davor — leer oder mit
einer Ziffer beginnend ist kein Rechnername. So macht es jetzt die Funktion `rechnername` in
`carambus_state/bin/carambus-state`: sie weicht auf die `scutil`-Namen aus **und sagt es laut**,
statt stillschweigend weiterzulaufen.

### Eine grüne CI kann null Tests ausgeführt haben

Der GitHub-Workflow `Tests` war mindestens vom 25.10. bis 25.11.2026 grün — und hat in dieser Zeit
**keine einzige Assertion** geprüft. Im Log stand bei jedem Lauf:

```
14 runs, 0 assertions, 0 failures, 14 errors, 0 skips
20 runs, 0 assertions, 0 failures, 20 errors, 0 skips
```

Drei Ursachen lagen übereinander; jede wurde erst sichtbar, als die darüber behoben war:

1. **`system()` verwirft den Exit-Status.** `test:critical` rief `system("bin/rails test …")`
   auf und ignorierte den Rückgabewert (`lib/tasks/test.rake`, bis `22e060fb`) — der Rake-Task
   endete mit 0, egal wie die Tests ausgingen. Dasselbe Muster wie `xargs` oben: der
   Original-Status ist weg, bevor jemand ihn auswerten kann.
2. **Eine gitignorte Config fehlte in der CI.** `config/cable.yml` ist nicht getrackt, und der
   Workflow legte nur `carambus.yml` aus `lib/templates/config/` an. Jeder Test brach daraufhin
   in `ActionCable::TestHelper#before_setup` ab (`undefined method 'fetch' for nil`). Lokal liegt
   die Datei — dort fiel nichts auf.
3. **Die CI lief in der falschen Server-Rolle.** Der `test`-Abschnitt der Vorlage setzte
   `carambus_api_url`; die Tests liefen damit als Local Server statt als Authority. Folge:
   `skip_unless_api_server` übersprang 5 Tests, und `set_paper_trail_whodunnit` lieferte — je
   nach Testreihenfolge — `nil` (nachgestellt mit dem CI-Seed `--seed 59302`, bis `44a15c6d`).

Rot wurde die CI überhaupt erst durch etwas Unbeteiligtes: `ubuntu-latest` wechselte auf 26.04,
wo es Ruby 3.2.1 nicht mehr gibt (`d9debdbb`, Runner seitdem fest `ubuntu-24.04`).

**Ausweg:** Bei einer CI nicht den Haken lesen, sondern die Zeile `runs, … assertions` — **0
Assertions bei grünem Ergebnis ist ein Befund**. In Rake-Tasks Tests nie per nacktem `system()`
starten: `system(…) || abort(…)` oder `sh`. Jede gitignorte Datei, die die Tests brauchen, braucht
eine Vorlage, die der Workflow kopiert — und die Vorlage muss die Rolle haben, in der das Repo in
Produktion läuft.

### `pkill -f` über SSH trifft die eigene Shell

`pkill -f "<muster>"` vergleicht mit der **ganzen Befehlszeile** jedes Prozesses. Wer es per
`ssh host '… ; pkill -f "awk -F" ; …'` aufruft, hat das Muster selbst in der Befehlszeile der
Remote-Shell (`bash -c '…'`) stehen — `pkill` beendet sie mit. Es gibt keine Fehlermeldung, nur
`Exit code 255` von ssh und eine leere Ausgabe; alles nach dem `pkill` lief nie.

**Beleg:** 2026-12-08 zweimal — einmal beim Aufräumen eines hängenden `grep -r` im Prod-Cache, einmal
mit `pkill -u www-data -f "awk -F"` nach einem abgebrochenen Log-Probelauf (beide Male Exit 255,
die folgende Abfrage lief nicht).

**Ausweg:** Prozesse erst listen (`ps -u www-data -o pid,etime,args | grep '[a]wk'` — die Klammer
verhindert, dass `grep` sich selbst findet), dann gezielt per PID beenden. Besser noch: lange
Remote-Abfragen von vornherein mit `timeout 60 …` starten, dann bleibt nichts zum Aufräumen.

---

## Rails und Anwendungscode

### `Game#data` ist überschrieben — Zuweisung ist ein stilles No-op

`app/models/game.rb:95` überschreibt den Lesezugriff und baut den Hash bei jedem Aufruf neu auf.
`game.data["x"] = y` verändert deshalb nur eine weggeworfene Kopie; gespeichert wird nichts, und
es gibt keinen Fehler.

**Ausweg:** `deep_merge_data!` verwenden. Die Methode existiert in zehn Modellen.
**Achtung:** `TableMonitor` hat diese Überschreibung **nicht** — dort verhält sich `data` normal.
Das Gegenbeispiel im selben Projekt ist der Grund, warum die Regel so leicht vergessen wird.

### `League#name` hängt die Staffel an

`app/models/league.rb:304` überschreibt den Lesezugriff: `league.name` liefert
`"#{name} #{staffel_text}"`, nicht die Spalte. Wer `league.name` vergleicht, normalisiert oder
zurückschreibt, verdoppelt die Staffel („Kreisklasse - Pool A A“), ohne Fehler. Auch die
GamePlan-Namen (`"#{league.name} - …"`, `club_cloud_scraper.rb:1020`) enthalten deshalb die Staffel.

**Ausweg:** Für die Spalte `read_attribute(:name)` lesen und `league[:name] = …` schreiben
(so in `League::SeriesUnifier`).

### Ein gelöschtes Team-Seeding schiebt alle Team-Seedings aller Ligen

`app/models/seeding.rb:121` hat `acts_as_list scope: :tournament`. Team-Seedings von Ligen
haben `tournament_id = NULL` und bilden für acts_as_list deshalb **eine** Liste über alle
Regionen (2026-11-24: rund 82 000). Jedes `destroy` rückt deren `position` per `update_all`
nach, also ohne PaperTrail-Version und ohne Replikation. Auf dem Prod-Backup kostete das
etwa 3,6 s je Seeding. Der Bulk-Purge von 1 825 Seedings wäre stundenlang gelaufen und hätte
die Positionen auf der Authority still verschoben. Der Test in `duplicate_purger_test.rb`
(„fremde Team-Seedings rücken nicht nach“) ist ohne Sperre rot.

**Ausweg:** Für Bulk-Löschungen `Seeding.acts_as_list_no_update { … }` verwenden (so in
`League::DuplicatePurger`). `destroy!`, die Kaskaden und die Versionen bleiben dabei erhalten.

### Nebenwirkungen per `update_all` erreichen die Regional-Server nicht

Die Authority löscht mit `destroy`, der Regional-Server wendet die Löschversion mit `delete` an
(`app/models/version.rb`, Zweig `when "destroy"`), also **ohne Callbacks**. Was ein Callback beim
Löschen nebenbei per `update_all` umschreibt, geschieht deshalb nur auf der Authority, und es
entsteht keine Version dafür. Bei acts_as_list belegt: Das Nachrücken der Positionen bleibt auf
den Regional-Servern aus.

Dazu kommt: `scope: :tournament` wird zu `tournament_id` **ohne** `tournament_type`
(`acts_as_list-1.2.6/…/scope_method_definer.rb`, `idify`). Partie *n* und Turnier *n* teilen
sich eine Liste. Auf der Authority sind es 745 solcher IDs (2026-11-24). In einer Setzliste gab
es dort bisher keinen einzigen Gleichstand. Auf einem Regional-Server ist einer aber möglich: Die
Authority löscht ein Seeding einzeln und rückt nach, der Regional-Server nicht. Legt die
Authority danach ein Seeding am Ende an, kann dessen Position auf dem Regional-Server schon
belegt sein. Nachgerückt wird nur, wenn die Löschung nicht über genau den Scope-Schlüssel
kaskadiert (`destroyed_via_scope?`). `Tournament#destroy` und `Party#destroy` rücken also nicht
nach, `LeagueTeam#destroy` und `seedings.destroy_all` schon.

**Ausweg:** Für Bulk-Löschungen `acts_as_list_no_update`. Bei einem Callback, der fremde Zeilen
umschreibt, gleich fragen, wie die Änderung repliziert. Ohne Version repliziert sie gar nicht.

### CableReady `morph` braucht `children_only: true`

Ohne das Flag morpht CableReady das adressierte Element **selbst** und zerstört dabei dessen
`id` — der nächste Aufruf findet den Container nicht mehr.

**Beleg:** `app/reflexes/game_protocol_reflex.rb:457` (Begründung) und `:469` (Verwendung).

### `nil.to_i` ist 0

Ein blinder `to_i`-Vergleich behandelt „kein Wert" wie „Wert 0". Bei Rundenvergleichen heißt das
„kleiner als Runde 1" — ein nicht rundengeführtes Turnier wäre damit vollständig gesperrt.

**Ausweg:** zuerst `present?` bzw. `blank?` prüfen, dann vergleichen.
**Beleg:** `app/controllers/tournament_monitors_controller.rb:356`.

### `where(schluessel: nil)` findet etwas

Ein Lookup mit einem fehlenden Schlüssel schlägt nicht fehl. ActiveRecord macht aus
`where(cc_id: nil)` die Bedingung `cc_id IS NULL`, und `.first` liefert dann irgendeinen Datensatz
ohne diesen Schlüssel. Folgt darauf `club.blank? ⇒ überspringen`, greift die Absicherung nie. Der
Zufallstreffer wird verknüpft und gespeichert, auf der Authority auch repliziert.

**Beleg:** Liga-Scrape über `tm*.php`, Nacht 01./02.12.2026. Die CC führt „Spielfrei“ (Liga mit
ungerader Teamzahl) als Mannschaft ohne Vereinswappen. Daraufhin suchte
`League::ClubCloudScraper#tm_league_team` mit `Club.where(cc_id: nil, region_id: …)`. Ergebnis:
Teams „Spielfrei“ an Platzhalter-Vereinen ohne `cc_id`, samt ihrer Partien. Verborgen blieb es,
weil in der Test-Fixture das Team „BC International 1“ (eigenes Team-Logo statt Wappen) im
Testaufbau einen Verein mit `cc_id` nil bekam. Der Test war nur dank des Fehlers grün.

**Ausweg:** Nur mit vorhandenem Schlüssel suchen (`if key.present?`). Fehlt er, gilt der Datensatz
als nicht auffindbar. Zum Test gehört ein Köder-Datensatz mit `NULL` im Schlüssel. Fix: `52cc4bb1`
(`app/services/league/club_cloud_scraper.rb:52`). Bereinigung: Authority-destroy derselben Teams
und Partien, damit die Löschung repliziert.

### Ein Scraper, der „nicht gelesen“ als „leer“ speichert, löscht Daten

Wird ein Scraper fehlertolerant gemacht, liest er bei einer fehlenden Quelle weiter und lässt den
Wert auf `nil`. Weist er diesen Wert danach trotzdem zu, wird aus „konnte ich nicht lesen“ beim
Speichern „ist leer“. Der bekannte Wert in der Datenbank ist dann weg. Es gibt keinen Fehler und
keine Meldung, nur eine Version `X → nil`. Auf der Authority repliziert diese Version an jeden
Regional-Server.

**Beleg:** DBU-Rescrape 2026-11-25. `League::ClubCloudScraper#parse_linked_teams` liest auf
billard-union.net die DBU-Nr. von `verein-details.php`. Die Seite liefert seit November HTTP 410.
`9bd50979` hatte den Scrape dagegen robust gemacht (`&.css`), die Zuweisung
`club.dbu_nr = team_club_dbu_nr` blieb aber unbedingt. 34 Vereine verloren ihre `dbu_nr`
(Versionen 13955200–13955310), und der stündliche Sync hatte die Löschung schon verteilt, bevor
sie auffiel. Bei den Regional-CCs fiel es nicht auf, weil dort `cc_id` aus dem Link kommt, nicht
von der Seite.

**Ausweg:** Aus einer Quelle, die fehlen kann, nur einen gelesenen Wert übernehmen
(`x = gelesen if gelesen&.positive?` bzw. `.present?`). Zum Test des Fehlerfalls gehört die
Aussage „der alte Wert steht noch“, nicht nur „läuft ohne Exception“. Repariert wird mit neuen
Versionen (`nil → X`), nicht durch Ändern der alten: Die Sync-Clients stehen schon hinter ihnen.
Fix und Reparatur: `244e4af2` (`clubs:restore_dbu_nr` liest die alten Werte aus `object_changes`).

### Eine neue PaperTrail-Version kann ein altes `created_at` tragen

PaperTrail kopiert bei jedem Update das `updated_at` des Records in das `created_at` der
Version. Ändert sich `updated_at` dabei nicht — etwa bei `update_column` gefolgt von
`paper_trail.save_with_version`, wie es die Redelivery-Tasks in `lib/tasks/region_taggings.rake`
tun —, bekommt die brandneue Version das Datum der letzten echten Änderung. Wer nach Datum
zählt, findet sie nicht.

**Beleg:** paper_trail 15.2.0, `lib/paper_trail/record_trail.rb:229–231`. Gemessen am
2026-10-06: `redeliver_dbu_context` schrieb 12 253 Versionen; nach `created_at` „seit Laufbeginn"
gezählt waren es 214, die Version von Turnier 18927 trug den 27.08.

**Ausweg:** neue Versionen über die `id` abgrenzen (der Sync tut das ohnehin, `last_version_id`),
nie über `created_at`.

### `versions.object_changes` ist YAML mit Zeilenumbruch — Zeilen-Regex sieht nur den Anfang

`object_changes` ist YAML-Text, kein JSON (`::jsonb` scheitert). YAML bricht lange Zeichenketten
auf mehrere Zeilen um. Eine SQL-Regex, die den neuen Wert als „die Zeile nach `data:`" liest,
sieht dann nur den Anfang — ein Schlüssel am Ende des Hashs (etwa `club_id`) scheint zu fehlen,
obwohl er gespeichert ist.

**Beleg:** Auswertung 56-05 am 2026-12-03: 343 Seeding-Versionen schienen `club_id` zu entfernen
(`substring(object_changes from E'data:\n-[^\n]*\n(-[^\n]*)')`). Seeding 1162832 zeigte im
Versionstext den Umbruch mitten in `"Mannheimer   BF"`; die Tabelle `seedings` hatte die
`club_id` — über alle 2 502 berührten Seedings ging keine verloren.

**Ausweg:** den Endzustand in der Fachtabelle prüfen, nicht den Versionstext zerlegen; wo der
Versionstext nötig ist, nur auf Vorkommen im ganzen Text prüfen (`object_changes ~ 'club_id'`).

### `scenarios.rake` löscht das Rails-Root ohne Rückfrage

`lib/tasks/scenarios.rake:2538` führt `FileUtils.rm_rf(rails_root)` aus, wenn das Verzeichnis
existiert — aufgerufen aus zwei Stellen weiter unten. Alles, was dort liegt und nicht im Git
ist, ist danach weg.

### Die Geheimnis-Wache sieht nur getrackte Dateien

`lib/burned_secret_guard.rb` sammelt ihre Kandidaten mit `git ls-files` — gitignorierte Pfade
sind damit strukturell außerhalb des Scans, auch wenn dort Geheimnisse liegen.

**Ausweg:** die Wache nimmt Pfade als Argument. Für einen ignorierten Baum:

```bash
find <pfad> -type f -print0 | xargs -0 ruby bin/burned-secret-guard
```

**Und ihre zweite Grenze — die teurere:** sie überspringt Dateien über `MAX_BYTES`, und zwar
**stumm**. Bis zum 2026-09-24 lag die Grenze bei 2 MB; durchgefallen ist dadurch genau
`public/docs/search/search_index.json` (3,7 MB) — der Volltextindex der gesamten Dokumentation,
also ausgerechnet die Datei, über die am 2026-09-20 ein bereits entferntes Passwort zurück in
den Index gelangte. Die Datei stand im Scan und wurde trotzdem nie geprüft.

Die Lehre ist allgemeiner als der Einzelfall: **ein Filter, der aus Effizienzgründen etwas
auslässt, muss sagen, was er auslässt.** Sonst liest man „0 Treffer in 556 Dateien" und hält es
für eine Aussage über 556 Dateien.

**Und ihre dritte Grenze:** sie prüft gegen eine Liste **bekannter verbrannter** Fingerprints. Ein
Geheimnis, das noch niemand gemeldet hat, findet sie nicht. Neuer Inhalt braucht einen
Lesedurchgang, keinen Automatismus.

### `ScenarioCheck` prüft Vorhandensein, nicht Gültigkeit

`app/services/diagnostics/scenario_check.rb:155` bildet die Lücke der Region-Server-Zugänge mit
`region_server_secrets.key?(ctx)` — also über die **Existenz des Schlüssels**, nicht über seinen
Inhalt:

```ruby
gaps = s[:region_server_contexts].reject do |ctx|
  region_server_secrets.key?(ctx.to_s) || region_server_secrets.key?(ctx.to_s.downcase)
end
```

Sobald der Kontext-Knoten in `secrets.yml` existiert, meldet `doctor:scenarios` grün — auch bei
einem leeren Wert, einem Platzhalter oder einem längst rotierten Passwort.

**Beleg:** am 2026-09-24 fehlte der gesamte Teilbaum `shared.region_server`, der `doctor` meldete
korrekt einen Defekt. Nach Eintragen eines Gerüsts mit dem Platzhalter
`TODO-…-EINTRAGEN` meldete er `✅ carambus_api · region_server_contexts: NBV` — die
Diagnose wurde also durch ihre eigene **Teil**erfüllung blind.

Die Lehre ist allgemeiner: **solange ein Wert vollständig fehlt, fällt „vorhanden" mit „gültig"
zusammen.** Erst ein halb ausgefüllter Zustand trennt die beiden — und genau dort hört eine
Präsenzprüfung auf zu tragen.

**Ausweg beim Befüllen:** einen Platzhalter wählen, der auch für das Auge nach einer Lücke
aussieht — `password: ~` (YAML-`null`) statt einer Zeichenkette, die sich bis zur
Authentifizierung wie ein echtes Passwort verhält. Der Nachweis, dass ein Zugang wirklich
funktioniert, bleibt die Anmeldung.

### Ein Deploy bringt das Release, aber nicht die nginx-Konfiguration

`cap production deploy` schreibt `/etc/nginx/sites-available/<szenario>` **nicht** neu. Die
Capistrano-Task, die das täte (`deploy:nginx_config`), wird nur von
`deploy:deploy_templates` aufgerufen (`lib/capistrano/tasks/templates.rake:117`), und die hängt
an keinem Hook in `config/deploy.rb`. Eine Änderung an `templates/nginx/nginx_conf.erb` wirkt
erst nach `rake scenario:sync_nginx_conf[<szenario>]` (`lib/tasks/scenarios.rake:503`) oder
einem gleichwertigen Kopieren von Hand.

Teuer wird das, wenn eine Änderung **in zwei Hälften** zerfällt, die über verschiedene Wege
ausgerollt werden. Plan 17-04 hat die Turnier-App ins Repo geholt: `public/app/` geht mit
jedem Release auf **jeden** Server (`config/deploy.rb:18`). Gesperrt wird sie per nginx, und
zwar überall dort, wo `serve_tournament_app` nicht gesetzt ist
(`templates/nginx/nginx_conf.erb:100`/`:208`, `location ^~ /app/ { return 404; }`). Die erste
Hälfte kam mit dem Deploy, die zweite nicht. Keine Meldung, kein Fehler — `/app/` antwortete
einfach mit 200.

**Beleg:** am 2026-09-25 fehlte der `/app/`-Block in zwei von vier Produktions-Szenarien. Der
Diff zwischen gerendertem Template und Live-Datei bestand genau aus diesem Block (plus zwei
Kommentarzeilen). Nach dem Nachziehen am 2026-09-26: `/app/` 404, alle übrigen Endpunkte
unverändert.

**Ausweg:** nach jeder Änderung am nginx-Template für **jedes** Produktions-Szenario das
Template rendern (wie `generate_nginx_conf`, `lib/tasks/scenarios.rake:1638`) und mit der
Live-Datei unter `/etc` vergleichen. Erst wenn der Diff genau die beabsichtigte Änderung zeigt,
kopieren, dann `nginx -t` und reload. Der Vergleich deckt auch Handänderungen am Server auf,
die das Template noch nicht kennt. Wer sie mit einem blinden `sync_nginx_conf` überschreibt,
verliert sie still.

### In der Turnier-App überschreibt eine zweite gleichnamige Funktion still die erste

`tournament_app/schemes/*/index.html` sind klassische Skripte, keine Module: jede
`function name()` ist global, und bei zwei Deklarationen desselben Namens gewinnt die **spätere** —
ohne Fehler, ohne Warnung. Die Node-Tests extrahieren nur den `PLAN-ENGINE`-Block und sehen die
zweite Deklaration weiter unten nicht; sie bleiben grün, während die Oberfläche bricht.

**Beleg:** Plan 28-04 legte im Engine-Block `koRoundName(run)` an; 28-03 hatte weiter unten schon
`koRoundName(round)`. Im Browser lief die alte mit dem falschen Argument
(`TypeError … reading 'kind'` in `gameLabelBase`), die Node-Tests waren grün.
**Ausweg:** `tournament_app/schemes/plan/ko-pairings.test.mjs` prüft, dass jede Funktion in
`index.html` genau einmal deklariert ist; vor einem neuen Namen `grep -n "function <name>"`.

---

## Methode

### Beide Seiten einer Bedingung testen

Ein Test, der nur den positiven Fall abdeckt, ist von `true` nicht zu unterscheiden. Dieselbe
Lücke hat einen Hinweis in der Oberfläche zweimal hintereinander falsch werden lassen: erst hing
er an einem Zustand statt an einem Ereignis, dann an „wurde geschrieben" statt an „wurde
geändert" — beide Male sah der grüne Test danach gleich aus.

Ebenso bei Werkzeugen: eine Löschfunktion, die im Testfall nichts löscht, beweist nichts, solange
nicht ein Fall existiert, in dem sie löschen **muss**.

### Eine leere Ausgabe ist kein Befund, solange der Befehl nicht belegt ist

Der häufigste falsche Befund ist nicht die falsche Zahl, sondern die **leere Ausgabe** — weil sie
sich nicht von einem echten „nichts gefunden" unterscheiden lässt. An einem einzigen Abend traten
vier verschiedene Ursachen auf, jede mit demselben Erscheinungsbild:

| Ursache | Beleg auf dieser Seite |
|---|---|
| Befehl existiert nicht (`timeout`) | *`timeout(1)` und `flock(1)` gibt es auf macOS nicht* |
| Muster ist im Dialekt undefiniert (`\b` in awk) | *POSIX-`awk` kennt `\b` nicht* |
| Kommando lief nie, weil ein Glob leer war | *zsh führt ein Kommando gar nicht aus …* |
| nach dem falschen Namen gesucht | `pgrep -x vim` — der Prozess hieß `vi` |

Ergänzend dazu der bereits dokumentierte Fall, dass `grep` ohne Treffer ein Skript stumm beendet.

**Ausweg:** eine leere Ausgabe erst glauben, wenn dieselbe Frage über einen **zweiten, anders
gebauten** Weg gestellt wurde. Im Beleg oben lieferte jedes Mal ein anderes Werkzeug die
Auflösung: `ssh -G` gegen `awk`, `find` gegen `ls`, `lsof` gegen `pgrep`.

**Und die Faustregel, warum das funktioniert:** eine Suche über etwas **Bekanntes** schlägt eine
Suche über etwas **Vermutetes**. `pgrep` verlangt einen geratenen Prozessnamen; `lsof` bekommt
den Pfad, den man bereits in der Hand hält.

### Eine Waisen-Abfrage zählt leere Verweise mit

`NOT EXISTS (SELECT 1 FROM parties p WHERE p.id = s.tournament_id)` ist auch wahr, wenn
`s.tournament_id` NULL ist, denn `NULL = x` ist nie wahr. Nach dem Dubletten-Purge vom
2026-11-24 meldete die Prüfung deshalb „435 Partie-Seedings ohne Partie“. Tatsächlich waren es
BLVSA-Mannschaftskader aus 2022 bis 2024 mit `tournament_type = 'Party'` und ohne `tournament_id`.
Dort fehlte nichts. Auch der Abgleich mit den Löschversionen des Laufs (0 Treffer) hat das nicht
aufgedeckt, sondern nur belegt, dass es kein neuer Schaden war. Aufgefallen ist es erst beim
Blick auf die Datensätze selbst.

**Ausweg:** In jeder Waisen-Abfrage `AND s.ref IS NOT NULL` ergänzen. Bevor man Waisen meldet,
ein paar davon ansehen, nicht nur zählen.

### Zwei abweichende Zählungen desselben Dings sind ein Befund

Kein Rundungsfehler, keine Ungenauigkeit — ein Hinweis auf einen Fehler in einer der beiden
Messungen. Der `tar`-Fehler oben wurde ausschließlich dadurch sichtbar.

### Die Herkunft einer Zahl prüfen, bevor man die Differenz deutet

Weicht eine Messung von einer dokumentierten Zahl ab, ist die erste Frage nicht „warum die
Differenz?", sondern „wie wurde die dokumentierte Zahl ermittelt?". Misst sie einen Bestand oder
eine Veränderung? Zählt sie dasselbe mit?

**Beleg:** 580 Dateien schienen nur auf einem Rechner zu existieren. Nach drei Korrekturen an der
Messung blieben 15 — die übrigen lagen längst am Ziel, nur in einem Verzeichnis, das die
Erhebung bewusst ausgeschlossen hatte.

### Wer einen Bestands-Task durch Schreibzeit-Logik ersetzt, muss jeden Schreibpfad finden

Ein Task, der den **Bestand** nachträglich korrigiert, deckt alle Wege ab, auf denen Daten
entstehen — er fragt nicht, woher sie kommen. Wird er durch Logik ersetzt, die **beim Schreiben**
greift, muss jeder Schreibpfad sie einzeln bekommen. Fehlt einer, scheitert nichts: der Task
läuft einfach nicht mehr, und die Lücke wächst mit jedem neuen Datensatz.

**Beleg:** `global_context` für DBU-Veranstaltungen setzte bis Juli 2025 nur
`region_taggings:update_all_region_id`, von Hand gestartet, nie per Zeitplan. Beim Umbau
(05.–19.07.2025) bekam der Liga-Scraper die Regel (`900934ab`, heute
`app/services/league/club_cloud_scraper.rb:47`) — aber nur für die Kinder, nicht für die
Ligazeile selbst. Der Turnier-Scraper (`238fc326`) bekam sie gar nicht. Das letzte DBU-Turnier mit
`true` entstand am 06.07.2025, das erste mit `false` am 18.07.2025. Bis zum Fund am 2026-10-06
erreichten 182 Turniere und 9 Ligen keinen Regional-Server.

Verdeckt hat das ein **zweiter Fehler**: nbv zog bis zum 2026-09-19 ungefiltert (`context: nbv`
traf keine Region) und hatte die Turniere deshalb trotzdem. Ein System, das „funktioniert", taugt
nicht als Gegenprobe, solange nicht klar ist, **warum** es funktioniert.

**Ausweg:** die Regel an die Stelle legen, durch die **alle** Pfade laufen, statt an jeden Pfad
einzeln — hier der Versions-Stempel in `LocalProtector` (`dbu_organic?`). Und vor dem Abschalten
des alten Tasks messen, ob neue Datensätze das Merkmal noch tragen: ein Vergleich „angelegt vor
gegen nach dem Umbau" hätte die scharfe Grenze am ersten Tag gezeigt.
