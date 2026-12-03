# ClubCloud-Turnierlisten (sb_meisterschaft.php) — neues Markup

Abgerufen am 2026-12-03 (GET, je eine Anfrage), gekürzt auf das, was der Parser liest:
`sbTournamentState`-Script, Sparten-Reiter (`ul.tabstrip`), Turnierliste (`article table.silver[1]`)
mit 5 Zeilen. Die erste `table.silver` ist ein Platzhalter für die Filtertabelle.

| Datei | Quelle |
|---|---|
| `sb_meisterschaft_list_bvbw.html` | `https://billard-bvbw.de/sb_meisterschaft.php?eps=100000&s=2026/2027` |
| `sb_meisterschaft_list_dbu.html` | `https://billard-union.net/sb_meisterschaft.php?eps=100000&s=2026/2027` |

Seit ~28.11.2026 stehen die Links als `href="#"` mit der Turnier-ID im `onclick`:

- BVBW: `sbMeisterschaftNavigate({"e":892})`, Reiter `{"b":11,"e":"","pno":1}`
- DBU: `sbTournamentSubmit("sb_meisterschaft.php",{"e":656,...})`, Reiter `{"b":6,"pno":1,"e":""}`
- Region-ID: `var sbTournamentState = {"f":"999","s":"2026\/2027",...}`

Die Detail- und Unterseiten antworten weiterhin auf den alten GET
`sb_meisterschaft.php?p=<f>--<saison>-<e>-0--2-1-100000-` (Plan 56-05).
Altformat (NBV u. a.): `test/fixtures/html/tournament_list_nbv_2025_2026.html`.

## Detailseiten (Plan 56-06)

Abgerufen am 2026-12-03 (GET mit `p=`), gekürzt auf `aside section#s_one` mit `div.stanne`
(Desktop) und `div.mone` (mobile Dublette derselben Teilnehmerliste).

| Datei | Quelle | Besonderheit |
|---|---|---|
| `sb_meisterschaft_detail_dbu_775.html` | `billard-union.net/sb_meisterschaft.php?p=10--2026/2027-775-0--2-1-100000-` | 16 Teilnehmer, 8 mit `<i>(Grand Prix)</i>` / `(Titelverteidigerin)` |
| `sb_meisterschaft_detail_bvbw_965.html` | `billard-bvbw.de/sb_meisterschaft.php?p=999--2026/2027-965-0--2-1-100000-` | 33 Teilnehmer |
| `sb_meisterschaft_detail_dbu_656.html` | `billard-union.net/sb_meisterschaft.php?p=10--2026/2027-656-0--2-1-100000-` | Paarturnier, 17 × „Nachname / Nachname" |

Neues Layout: Teilnehmerliste direkt als `div.stanne > table.silver` (Spalte STATUS neu).
Altlayout (NBV, `../tournament_details_nbv_870.html`): verschachtelt `div.stanne > table.silver … table`.
