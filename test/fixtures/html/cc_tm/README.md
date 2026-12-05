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
