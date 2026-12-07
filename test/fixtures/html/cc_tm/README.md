# ClubCloud-Ligaseiten `tm*.php` (Stand 2026-11-29)

Echte Antworten der DBU-ClubCloud (`billard-union.net`, Verband `f=10`, Saison 2026/2027) nach dem Umbau der
Liga-Seiten: `sb_spielplan.php` liefert seit 28./29.11.2026 HTTP 403, Ersatz sind POST-Seiten. Abgerufen
vom Betreiber-Anschluss mit curl (Standard-User-Agent), 9 POSTs im Abstand von 3 s, kein 429. Jede HTML-Datei
nennt in der ersten Zeile URL, POST-Felder, HTTP-Code und Zeitpunkt. Inhalt sonst unverändert — Ausnahme:
private Kontaktdaten eines Spielers in `tmtea_220_1430.html` sind durch Platzhalter ersetzt.

| Datei | POST | Inhalt |
|---|---|---|
| `tmpla_overview_empty.html` | `tmpla.php` (leer) | Liga-Liste (18 Ligen) + Detail der ersten Liga (196); identisch mit `f=10&b=&s=2026/2027` |
| `tmpla_league_220.html` | `tmpla.php p=10\|0\|2026/2027\|220` | Liga 1. Bundesliga Dreiband: Kopf, Tabelle, Spielplan mit Ergebnissen + Berichts-IDs; identisch mit `…\|220\|0` |
| `tmlearan_220.html` | `tmlearan.php p=10\|0\|2026/2027\|220\|0` | Spieler-Rangliste der Liga (Begegnungen, Quote) |
| `tmteapla_220_1430.html` | `tmteapla.php p=10-0-2026/2027-220-0-1430` | Team-Spielplan Billard Center Weywiesen 1 |
| `tmtea_220_1430.html` | `tmtea.php p=10-0-2026/2027-220-0-1430` | Mannschaft: Verein (`cbdet a=`), Spieler mit `cbmemsta m=<DBU-Nr.>` |
| `tmrep_220_9220.html` | `tmrep.php p=10\|\|2026/2027\|220\|0\|9220` | Hülle des Spielberichts — Inhalt lädt per JS als PDF |
| `tmrep_220_9220.pdf` | `tmrep.php p=…\|9220&pdf=1` | Spielbericht als PDF (Text extrahierbar) — abgerufen 2026-11-29, HTTP 200 `application/pdf` |

## Landesverband NBV (Stand 2026-11-30)

`ndbv.de`, Verband `f=20`, Saison 2026/2027. Kopf der Liga-Seiten heißt „Verband“ (nicht „Dachverband“);
von der DBU gespiegelte Ligen tragen eigene NBV-cc_ids und eine Kopfzeile „Quelle“. 2 POSTs, kein 429;
keine Kontaktdaten enthalten (geprüft).

| Datei | POST | Inhalt |
|---|---|---|
| `tmpla_overview_nbv.html` | `tmpla.php` (leer) | Liga-Liste (16 Ligen) + Detail der ersten Liga (354, 1. Bundesliga - Pool) mit „Quelle“ DBU |
| `tmpla_league_nbv_357.html` | `tmpla.php p=20\|0\|2026/2027\|357` | NBV-eigene Liga Oberliga - Pool (ohne Quelle) |

## Ligen mit Staffeln (Stand 2026-12-06, Plan 56-04b)

Abgerufen vom Betreiber-Anschluss (curl-Standard-UA, 3 s Abstand), 4 POSTs, kein 429; keine Kontaktdaten
(geprüft: nur CSS-Treffer `mobile-container`/`@media`).

| Datei | POST | Inhalt |
|---|---|---|
| `tmpla_league_nbv_362.html` | `ndbv.de/tmpla.php p=20\|0\|2026/2027\|362` | Kreisklasse - Pool, 2 Staffeln; zeigt Staffel A |
| `tmpla_league_nbv_362_13.html` | `p=20\|0\|2026/2027\|362\|13` | dieselbe Liga, Staffel B |
| `tmpla_overview_bvbw.html` | `billard-bvbw.de/tmpla.php` (leer) | BVBW-Liga-Liste (`f=999`), Bezirksliga 162 mit 9 Staffeln |
| `tmpla_league_bvbw_162.html` | `p=999\|0\|2026/2027\|162` | Bezirksliga, 9 Staffeln; zeigt Nord 1 |

Befund:

- Der Kopf der Liga-Seite hat eine Zeile **„Staffel“** mit `ul.tabstrip`. Jeder Reiter ist ein `button form=…`, das
  zugehörige versteckte Formular trägt `p=<f>|0|<Saison>|<Liga>|<Staffel>`. Der aktive Reiter hat
  `li.aktiverReiter`.
- Die **Staffel-ID** (5. Feld) ist **identisch mit `cc_id2` des alten GET-Wegs**: NBV 12/13 und BVBW 153–163,
  abgeglichen mit Prod.
- Ohne Staffel-Feld zeigt die Seite den **ersten Reiter in Anzeigereihenfolge**, nicht die kleinste ID
  (BVBW: Nord 1 = 155).
- Reitertexte sind die CC-Kurzform („A“, „Nord 1“). Carambus führt teils ausgeschriebene Namen
  (`League.staffel_key`/`expand_staffel`).
- Berichts- und Team-Formulare der Staffel-Seite tragen die Staffel-ID ebenfalls (`…|362|12|9481`,
  `20-0-2026/2027-362-12-1713`).

## Tabellen-Varianten (Stand 2026-12-06, Nachtrag 56-04b)

Am 06.12. öffentlich per POST abgerufen (curl, 2 POSTs). Keine Kontaktdaten, nur CSS-Treffer `@media`/`@keyframes`.
In der Nacht 06.12. scheiterten daran 10 Staffel-Ligen (BLVN 5, BVW 5).

| Datei | POST | Inhalt |
|---|---|---|
| `tmpla_league_blvn_118.html` | `billard-niedersachsen.de/tmpla.php p=19\|0\|2026/2027\|118` | Verbandsliga (Pool), 3 Staffeln; Tabelle **ohne Wappen-Spalte** (9 statt 10 Spalten) |
| `tmpla_league_bvs_141.html` | `billard-ergebnisse.de/tmpla.php p=23\|0\|2026/2027\|141` | BVS Verbandsliga Dreiband; Kopf mit **„MGD³“/„BEMD“**, die in den Datenzeilen fehlen (13 Kopf- vs. 11 Datenzellen) |
| `tmpla_league_bvw_346.html` | `westfalenbillard.net/tmpla.php p=12\|0\|2026/2027\|346` | Kreisliga (Dreiband), 2 Staffeln; **„Keine Tabelle verfügbar“** (Saison beginnt im Januar 2027) |

Befund:

- Der Tabellenkopf passt bis „Partien“ 1:1 auf die Datenzellen; danach kann er mehr Spalten haben als die Zeilen
  (BVS-Karambol: „MGD³“/„BEMD“). Mit Wappen steht ein leerer Kopf vor „Mannschaft“ (DBU, NBV,
  BVBW), ohne Wappen fehlt er (BLVN). Der Parser ordnet die Spalten deshalb über den Kopf zu.
- Ohne Tabelle fehlen auch die Team-Links (`tmteapla`). Teams und Vereine kommen dann aus dem Spielplan (Name +
  Wappen), nur die Team-`cc_id` fehlt.

## Spielberichte aller Sparten (Stand 2026-12-07, Plan 56-03c)

Öffentlich per POST abgerufen (`ClubCloudPublicClient`, 2 s Abstand), 20 POSTs, kein 429: je Region die
Übersicht, je Liga/Staffel die Liga-Seite (daraus der `tmrep`-p-Wert, nie gebaut), je Partie `tmrep.php p=…&pdf=1`.
Keine Kontaktdaten (Textprüfung auf Tel./Mobil/Fax/@ leer); die PDFs nennen Spieler, Spielstätte und den Erfasser.

Ausgewählt sind Partien **vor dem Umbau (28.11.)**, für die der alte GET-Weg PartyGames in Prod gespeichert hat. Golden:
`tmrep_golden.yaml` (Endung `.yaml`, damit `fixtures :all` sie nicht als Tabelle lädt), Prod-Abfrage vom 07.12.

| Datei | Region · Liga | Sparte / Disziplinen |
|---|---|---|
| `tmrep_bvb_531_31771.pdf` | BVB · Oberliga - Snooker | Snooker (15reds), Frame-Zeilen |
| `tmrep_bvs_141_5236.pdf` | BVS · Verbandsliga Dreiband | Dreiband (gr) |
| `tmrep_bvs_145_5371.pdf` | BVS · Oberliga Zweikampf | Cadre 38/2 **nicht ausgetragen** (keine Spieler), Freie Partie (kl) |
| `tmrep_bvs_147_5471.pdf` | BVS · Saarlandpokal Dreiband TB, Staffel 1 | Dreiband (kl) |
| `tmrep_bvw_354_15101.pdf` | BVW · Oberliga Mehrkampf | Freie Partie/Einband (kl), Cadre 35/2, 52/2, Vorgabe „(x8)“ |
| `tmrep_bvw_330_16199.pdf` | BVW · Nordwest Kreisliga, Staffel 166 | 14/1e, 8-/9-/10-Ball, zwei Runden |
| `tmrep_bvw_380_16631.pdf` | BVW · Biathlon (Kegel) | Biathlon, „Biatholon Doppel“ (CC-Schreibweise), umbrechender Teamname |
| `tmrep_dbu_206_9210.pdf` | DBU · 8-Ball Mixed Pokal | 8-Ball Doppel (Paare als Teams) |

Befunde:

- **Layout über Koordinaten, nicht über `page.text`:** Die Textzeilen verrutschen je nach Namenslänge (Disziplin
  eine Zeile über den Spielern, Doppel-Namen ±7 pt um die Spielzeile, Teamname bricht in die Kopfzeile um). Spalten
  stehen fest: Spiel-Nr. x≈38, Disziplin 58, (H n) 132, Stand ~284–292, Gast ab „Gast“ (327), (G n) 468, Punkte 522.
- **„Ergebnis:“/„Punkte:“ je Sparte:** mit Aufnahmen-Zeile (Karambol, 14.1) Ergebnis = Sieg aus der Punkte-Spalte
  (2:0 ⇒ 1:0), Punkte = Bälle; ohne (8/9/10-Ball, Snooker) Ergebnis = Racks/Frames, Punkte = Punkte-Spalte.
  Biathlon ohne „Aufn.:“. Nicht ausgetragen: beides „0:0“, keine Spieler.
- Frame-Ergebnisse (Snooker) und „DURCHSCHNITTE“ hat der alte Weg nicht in `data` geführt — der Parser liest sie nicht.
- Doppel: Prod hielt für BVW 16631 Spiel 5 nur je den ersten Spieler, für DBU 9210 ein Team — Zuordnung in 56-03d.
- Die nummerierten Namen („1. 15-Reds“), „14.1“ und 9-/10-Ball-Doppel in Prod stammen nur von BBV (NuLiga), nicht aus der CC.
- **Offen (keine Fixture):** Shootout/Mehrrunden-Entscheidung, Pool-Doppel außer 8-Ball, Berichte über mehrere Seiten
  (Parser hängt Folgeseiten mit y-Versatz an, ungetestet). Unbekanntes ⇒ `UnexpectedPage`.
