# frozen_string_literal: true

require "test_helper"

# Parser der neuen CC-Liga-Seiten (tm*.php, seit 28./29.11.2026) gegen echte DBU-Antworten
# (test/fixtures/html/cc_tm, Herkunft im README dort). Golden-Daten: Partie cc_id 9220, wie sie der
# alte Parser (sb_spielbericht) in Prod gespeichert hat (Abfrage 2026-11-29).
class League::ClubCloudTmParserTest < ActiveSupport::TestCase
  P = League::ClubCloudTmParser
  DIR = Rails.root.join("test/fixtures/html/cc_tm")

  def html(name) = File.read(DIR.join(name))

  # --- AC-1: Übersicht -------------------------------------------------------------------------------

  test "Übersicht: 18 Ligen mit ID, Name, Kürzel, Staffeln, Teams und Wettbewerb" do
    overview = P.parse_overview(html("tmpla_overview_empty.html"))

    assert_equal 18, overview.leagues.size
    bl3b = overview.leagues.find { |l| l.cc_id == 220 }
    assert_equal "1. Bundesliga - Dreiband", bl3b.name
    assert_equal "BL3B", bl3b.shortname
    assert_equal 1, bl3b.staffeln
    assert_equal 10, bl3b.teams
    assert_equal "Karambol", bl3b.branch
    assert_equal "10|0|2026/2027|220", bl3b.p, "p unverändert aus dem Formular"
    assert_equal "Pool", overview.leagues.find { |l| l.cc_id == 196 }.branch
    assert_equal "2026/2027", overview.seasons.first, "Saison-Selektor für den Rollover-Guard des neuen Wegs"
  end

  # --- 56-04a: Landesverband (NBV) — Kopf „Verband", gespiegelte Ligen mit „Quelle" ------------------

  test "LV-Übersicht: 16 NBV-Ligen, erste Liga ist eine DBU-Spiegelung mit Quelle" do
    overview = P.parse_overview(html("tmpla_overview_nbv.html"))

    assert_equal 16, overview.leagues.size
    olp = overview.leagues.find { |l| l.cc_id == 357 }
    assert_equal ["Oberliga - Pool", "OLP", 1, 8, "Pool", "20|0|2026/2027|357"],
      [olp.name, olp.shortname, olp.staffeln, olp.teams, olp.branch, olp.p]
    assert_equal 2, overview.leagues.find { |l| l.name == "Kreisklasse - Pool" }.staffeln
    assert_equal "2026/2027", overview.seasons.first

    first = overview.first_league
    assert_equal "1. Bundesliga - Pool", first.name
    assert_includes first.source, "Deutsche Billard-Union"
    assert_equal [[], [], []], [first.standings, first.teams, first.parties], "Rumpf einer Spiegelung wird nicht gelesen"
  end

  test "LV-Liga ohne Quelle: Kopf „Verband“, Tabelle, Teams und Partien wie bei der DBU" do
    league = P.parse_league(html("tmpla_league_nbv_357.html"))

    assert_equal ["Oberliga - Pool", "Pool: Mannschaft", "Pool"], [league.name, league.competition, league.branch]
    assert_nil league.source
    assert_equal 8, league.standings.size
    assert_equal 8, league.teams.size
    assert_equal 56, league.parties.size
  end

  test "DBU-Liga (Kopf „Dachverband“) hat keine Quelle" do
    assert_nil P.parse_league(html("tmpla_league_220.html")).source
  end

  # --- AC-1: Liga-Seite ------------------------------------------------------------------------------

  test "Liga-Seite: Kopf, Gesamttabelle und Teams mit Vereins-ID" do
    league = P.parse_league(html("tmpla_league_220.html"))

    assert_equal "1. Bundesliga - Dreiband", league.name
    assert_equal "Karambol: Großes Billard", league.competition
    assert_equal "Karambol", league.branch
    assert_equal 10, league.standings.size
    first = league.standings.first
    assert_equal [1, "Billard Center Weywiesen 1", 6, "27:5"], [first.rank, first.team_name, first.points, first.partien]

    weywiesen = league.teams.find { |t| t.cc_id == 1430 }
    assert_equal "Billard Center Weywiesen 1", weywiesen.name
    assert_equal 3174, weywiesen.club_cc_id
    assert_equal "10-0-2026/2027-220-0-1430", weywiesen.p
    assert_equal 10, league.teams.size
  end

  test "Liga-Seite: Partie 9220 wie in Prod gespeichert (Golden)" do
    party = P.parse_league(html("tmpla_league_220.html")).parties.find { |r| r.report_cc_id == 9220 }

    assert_equal 3, party.day_seqno
    assert_equal "Hinrunde", party.round_name
    assert_equal DateTime.new(2026, 10, 24, 14, 0), party.date, "Wanduhrzeit als UTC wie parse_cc_datetime"
    assert_equal "BC GT Buer 1", party.team_a_name
    assert_equal "1. BC Magdeburg 1", party.team_b_name
    assert_equal 1271, party.club_a_cc_id
    assert_equal "3:5", party.result
    assert_equal "10||2026/2027|220|0|9220", party.report_p
  end

  test "Liga-Seite: Zukunftspartien haben die Berichts-ID, aber kein Ergebnis" do
    parties = P.parse_league(html("tmpla_league_220.html")).parties

    assert_equal 90, parties.size, "10 Teams: je Runde 9 Spieltage × 5 Partien, Hin- und Rückrunde"
    assert_equal 18, parties.count(&:result), "gespielt bis zum Abruf (Fixture)"
    future = parties.find { |r| r.round_name == "Rückrunde" && r.team_a_name == "BC GT Buer 1" && r.day_seqno == 11 }
    assert_nil future.result
    assert future.report_cc_id.positive?
    assert_equal parties.size, parties.map(&:report_cc_id).uniq.size, "Berichts-IDs eindeutig"
  end

  test "Pool-Liga mit Bemerkungsspalte: Spalten verschoben, Memo als Bemerkung" do
    parties = P.parse_overview(html("tmpla_overview_empty.html")).first_league.parties

    babelsberg = parties.find { |r| r.team_a_name == "SV Motor Babelsberg 1" && r.day_seqno == 1 }
    assert_equal ["BV Brotdorf 1", "1:7", DateTime.new(2026, 9, 12, 11, 0)], [babelsberg.team_b_name, babelsberg.result, babelsberg.date]
    assert_nil babelsberg.remarks
    queue = parties.find { |r| r.team_a_name == "BC Queue Hamburg 1" && r.day_seqno == 1 }
    assert_equal ["6:2", "Das perlt."], [queue.result, queue.remarks]
    assert parties.all? { |r| r.report_cc_id.positive? }
  end

  # --- AC-2: Kader -----------------------------------------------------------------------------------

  test "Kader: Verein, Spieler mit DBU-Nr., Status und Rang — ohne Kontaktdaten" do
    team = P.parse_team(html("tmtea_220_1430.html"))

    assert_equal 3174, team.club_cc_id
    assert_equal 12, team.members.size
    wirgs = team.members.find { |m| m.name == "Markus Wirgs" }
    assert_equal [117480, "Kapitän", 11], [wirgs.dbu_nr, wirgs.status, wirgs.rank]
    blomdahl = team.members.find { |m| m.name == "Torbjörn Blomdahl" }
    assert_equal [175809, "Stammspieler", 1], [blomdahl.dbu_nr, blomdahl.status, blomdahl.rank]
    assert_nil team.members.find { |m| m.name == "Uwe Klein" }.status

    assert_equal %i[name dbu_nr status rank], P::Member.members
    refute_match(/0000-0000000|example\.invalid/, team.inspect)
  end

  # --- AC-3: Spielbericht-PDF (Golden 9220) -----------------------------------------------------------

  GOLDEN_9220 = [
    [1, "Spiel 1::Dreiband groß", "Volkan Cetin", "Ömer Karakurt",
      {"Ergebnis:" => "0:1", "Punkte:" => "19:40", "Aufn.:" => "16", "HS:" => "4/10", "GD:" => "1.187/2.500"}],
    [2, "Spiel 2::Dreiband groß", "Ramazan Durdu", "Radek Novak",
      {"Ergebnis:" => "0:1", "Punkte:" => "37:40", "Aufn.:" => "32", "HS:" => "5/7", "GD:" => "1.156/1.250"}],
    [3, "Spiel 3::Dreiband groß", "Stefan Lenting", "Markus Schönhoff",
      {"Ergebnis:" => "1:0", "Punkte:" => "40:14", "Aufn.:" => "31", "HS:" => "7/4", "GD:" => "1.290/0.451"}],
    [4, "Spiel 4::Dreiband groß", "Stefan Dirks", "Hakan Celik",
      {"Ergebnis:" => "1:1", "Punkte:" => "40:40", "Aufn.:" => "40", "HS:" => "7/5", "GD:" => "1.000/1.000"}]
  ].freeze

  test "Spielbericht-PDF: Einzelspiele exakt wie vom alten Parser gespeichert (Golden 9220)" do
    report = P.parse_report_pdf(File.binread(DIR.join("tmrep_220_9220.pdf")))

    actual = report.games.map { |g| [g.seqno, P.legacy_game_name(g), g.player_a, g.player_b, P.legacy_game_result(g)] }
    assert_equal GOLDEN_9220, actual
  end

  test "Spielbericht-PDF: Kopf, Gastgeber und Matchpunkte" do
    report = P.parse_report_pdf(File.binread(DIR.join("tmrep_220_9220.pdf")))

    assert_equal 1010, report.party_no
    assert_equal ["BC GT Buer 1", "1. BC Magdeburg 1", "3:5", "0:2"],
      [report.team_a_name, report.team_b_name, report.result, report.match_points]
    assert_equal DateTime.new(2026, 10, 24, 14, 0), report.date
    assert_equal "BC GT Buer 1", report.host_team_name
    assert_equal ["Billardzentrum Bertlich", "Hoppenwall 7", "45701 Herten"],
      [report.location_name, report.location_street, report.location_town]
    assert_equal ["RUNDE 1"], report.games.map(&:round_name).uniq
  end

  test "Spielbericht: HTML-Hülle statt PDF und unbekannte Disziplin sind Fehler" do
    assert_raises(P::UnexpectedPage) { P.parse_report_pdf(html("tmrep_220_9220.html")) }
    game = P.parse_report_pdf(File.binread(DIR.join("tmrep_220_9220.pdf"))).games.first
    assert_raises(P::UnexpectedPage) { P.legacy_game_name(game.with(discipline: "Unbekannt (xy)")) }
  end

  def report_runs(name)
    PDF::Reader.new(DIR.join(name).to_s).pages.first.runs(merge: true)
      .map { |r| P::Run.new(x: r.x, y: r.y, text: r.text.strip) }.reject { |r| r.text.empty? }
  end

  test "Spielbericht: unbekannte Zeile im Spielblock ist ein Fehler, keine Auslassung" do
    runs = report_runs("tmrep_220_9220.pdf")
    assert_equal 4, P.parse_report_runs(runs).games.size, "Gegenprobe: unverändert lesbar"

    cetin = runs.find { |r| r.text == "Volkan Cetin" }
    [P::Run.new(x: 58, y: cetin.y - 12, text: "Shootout 1:0"), # eigene Zeile unter dem Spiel
      P::Run.new(x: 58, y: cetin.y + 11, text: "Shootout")].each do |extra| # zwischen Rundenkopf und erstem Spiel
      error = assert_raises(P::UnexpectedPage) { P.parse_report_runs(runs + [extra]) }
      assert_match(/unbekannte Zeile im Spielblock/, error.message)
    end
    error = assert_raises(P::UnexpectedPage) { P.parse_report_runs(runs - [cetin]) }
    assert_match(/unvollständig/, error.message, "fehlender Spieler ist kein leeres Spiel")
  end

  # --- 56-03c: alle Sparten, Golden aus Prod (tmrep_golden.yaml) ------------------------------------------

  GOLDEN = YAML.load_file(Rails.root.join("test/fixtures/html/cc_tm/tmrep_golden.yaml"))

  GOLDEN.each do |file, golden|
    test "Spielbericht-PDF #{file}: Einzelspiele exakt wie vom alten Parser gespeichert" do
      report = P.parse_report_pdf(File.binread(DIR.join(file)))

      assert_equal golden["head"],
        [report.party_no, report.team_a_name, report.team_b_name, report.result, report.match_points]
      actual = report.games.map { |g| [g.seqno, P.legacy_game_name(g), g.players_a, g.players_b, P.legacy_game_result(g)] }
      assert_equal golden["games"], actual
    end
  end

  # Nacht 08.12.2026: NBV/BBBV/SBV schreiben die Snooker-Disziplin „15-reds“ (BVB: „Snooker (15reds)“). Der alte Weg
  # speicherte NBV-Snooker als „Snooker (15reds)“ im selben Format (Prod, Liga 9748 „Oberliga - Snooker“, Saison 18):
  # Ergebnis = Frames, Punkte = 1:0/0:1. Kein Golden — Partie 9064 hatte nie PartyGames.
  test "Spielbericht-PDF NBV 9064: Disziplin „15-reds“ ⇒ Snooker (15reds), Frames als Ergebnis" do
    report = P.parse_report_pdf(File.binread(DIR.join("tmrep_nbv_348_9064.pdf")))

    assert_equal ["1. BC Schwerin 1", "PBC The Gamblers 1", "3:3"], [report.team_a_name, report.team_b_name, report.result]
    assert_equal ["Snooker (15reds)"], report.games.map { |g| P.legacy_discipline(g) }.uniq
    assert_equal [1, "Spiel 1::Snooker (15reds)", ["Marian Dubowski"], ["Meik Schulz"], {"Ergebnis:" => "3:0", "Punkte:" => "1:0"}],
      report.games.first.then { |g| [g.seqno, P.legacy_game_name(g), g.players_a, g.players_b, P.legacy_game_result(g)] }
  end

  test "Spielbericht: Doppel mit zwei Spielern je Seite, Einzel-Accessor verbindet sie" do
    game = P.parse_report_pdf(File.binread(DIR.join("tmrep_dbu_206_9210.pdf"))).games.first

    assert_equal "Ivonne Barkhofen / Andre Wansner", game.player_a
    assert_equal [3, 5, 0, 1], [game.score_a, game.score_b, game.points_a, game.points_b]
    assert_nil game.innings_a
  end

  test "Spielbericht: Runden aus dem Rundenkopf, nicht ausgetragene Spiele ohne Spieler" do
    pool = P.parse_report_pdf(File.binread(DIR.join("tmrep_bvw_330_16199.pdf")))
    assert_equal ["RUNDE 1"] * 4 + ["RUNDE 2"] * 4, pool.games.map(&:round_name)

    empty = P.parse_report_pdf(File.binread(DIR.join("tmrep_bvs_145_5371.pdf"))).games.first
    assert_equal [[], [], nil, nil, 1, 1], [empty.players_a, empty.players_b, empty.score_a, empty.points_a, empty.pos_a, empty.pos_b]
  end

  # --- AC-4: unerwartete Seiten (HTML) ---------------------------------------------------------------

  test "Fehlerseite oder falscher Seitentyp wird nie als leer gelesen" do
    assert_raises(P::UnexpectedPage) { P.parse_overview("Forbidden") }
    assert_raises(P::UnexpectedPage) { P.parse_league("<html><body><h3>Wartung</h3></body></html>") }
    assert_raises(P::UnexpectedPage) { P.parse_team(html("tmpla_league_220.html")) }
    assert_raises(P::UnexpectedPage) { P.parse_league(html("tmtea_220_1430.html")) }
  end

  # --- BLMR: gleichnamige Ligen zweier Unterverbände (Wettbewerb „Pool - PBVRW" / „Pool - PBVM") ---------------

  test "LV-Übersicht BLMR: Wettbewerbs-Gruppe unterscheidet die beiden Verbandsligen" do
    overview = P.parse_overview(html("tmpla_overview_blmr.html"))

    vl = overview.leagues.select { |l| l.name == "Verbandsliga" }
    assert_equal [[570, "Pool", "PBVRW"], [591, "Pool", "PBVM"]], vl.map { |l| [l.cc_id, l.branch, l.group] }
    assert_equal "DBU & BLMR", overview.leagues.find { |l| l.cc_id == 587 }.group
    assert_equal ["Mannschaft"], P.parse_overview(html("tmpla_overview_nbv.html")).leagues.map(&:group).uniq.first(1)
  end

  # --- Plan 56-04b: Staffeln -------------------------------------------------------------------------

  test "Liga mit 2 Staffeln: Reiter mit cc_id2 = altem cc_id2, erste Staffel aktiv" do
    league = P.parse_league(html("tmpla_league_nbv_362.html"))

    assert_equal [[12, "A", "20|0|2026/2027|362|12", true], [13, "B", "20|0|2026/2027|362|13", false]],
      league.staffeln.map { |s| [s.cc_id2, s.name, s.p, s.active] }
    assert_equal "Kreisklasse - Pool", league.name
    assert league.parties.any?, "Seite ohne Staffel-Feld zeigt die aktive Staffel A"
  end

  test "Staffel-Seite liest sich wie eine Einzelliga, aktiv ist ihr eigener Reiter" do
    a = P.parse_league(html("tmpla_league_nbv_362.html"))
    b = P.parse_league(html("tmpla_league_nbv_362_13.html"))

    assert_equal 13, b.staffeln.find(&:active).cc_id2
    assert b.standings.any? && b.teams.any? && b.parties.any?
    assert_empty a.teams.map(&:name) & b.teams.map(&:name), "A und B haben verschiedene Teams"
  end

  test "Liga mit 9 Staffeln: Reihenfolge der Reiter, aktiv ist der erste (nicht die kleinste ID)" do
    league = P.parse_league(html("tmpla_league_bvbw_162.html"))

    assert_equal ["Nord 1", "Nord 2", "Ost 1", "Ost 2", "Süd 1", "Süd 2", "Süd 3", "West 1", "West 2"],
      league.staffeln.map(&:name)
    assert_equal [155, 156, 157, 158, 153, 154, 162, 159, 163], league.staffeln.map(&:cc_id2)
    assert_equal 155, league.staffeln.find(&:active).cc_id2
    assert_equal 9, P.parse_overview(html("tmpla_overview_bvbw.html")).leagues.find { |l| l.cc_id == 162 }.staffeln
  end

  # --- Nachtrag 56-04b (Nacht 06.12.): Tabellen-Varianten, an denen die Staffel-Ligen BLVN/BVW scheiterten ----------

  test "Tabelle ohne Wappen-Spalte (BLVN): Spalten über die Kopfzeile, nicht über feste Positionen" do
    league = P.parse_league(html("tmpla_league_blvn_118.html"))

    assert_equal 8, league.standings.size
    first = league.standings.first
    assert_equal [1, "1. PBV Delmenhorst 1", 6, 18, "+22", "35:13"],
      [first.rank, first.team_name, first.played, first.points, first.diff, first.partien]
    assert first.team_cc_id.positive?
    assert_equal ["Nord", "Ost", "West"], league.staffeln.map(&:name)
    assert league.teams.any? && league.parties.any?
  end

  test "Tabelle mit Wappen-Spalte liest sich unverändert" do
    first = P.parse_league(html("tmpla_league_nbv_357.html")).standings.first

    assert_equal [1, "PBC The Gamb", 5, 9, "+16", "28:12"],
      [first.rank, first.team_name.first(12), first.played, first.points, first.diff, first.partien]
  end

  test "„Keine Tabelle verfügbar“ (Saison noch nicht begonnen, BVW): leere Tabelle, Spielplan wird gelesen" do
    league = P.parse_league(html("tmpla_league_bvw_346.html"))

    assert_empty league.standings
    assert_empty league.teams, "Team-Links stehen nur in der Tabelle"
    assert_equal ["A", "B"], league.staffeln.map(&:name)
    assert league.parties.any?
    assert league.parties.all? { |r| r.club_a_cc_id && r.club_b_cc_id }, "Vereine kommen aus den Wappen im Spielplan"
  end

  test "fehlende Tabelle ohne „Keine Tabelle verfügbar“ bleibt ein Fehler" do
    page = html("tmpla_league_bvw_346.html").sub("Keine Tabelle verf&uuml;gbar", "Wartung")

    assert_raises(P::UnexpectedPage) { P.parse_league(page) }
  end

  test "Kopf mit mehr Spalten als die Zeilen (BVS-Karambol: MGD/BEMD) liest alle Zeilen" do
    league = P.parse_league(html("tmpla_league_bvs_141.html"))

    assert_equal 8, league.standings.size
    first = league.standings.first
    assert_equal [1, "BC Quierschied 1", 5, 8, "+18", "29:11"],
      [first.rank, first.team_name, first.played, first.points, first.diff, first.partien]
    assert league.standings.all? { |s| s.team_cc_id.to_i.positive? }
  end

  test "Einzelligen haben keine Staffeln" do
    assert_empty P.parse_league(html("tmpla_league_220.html")).staffeln
    assert_empty P.parse_league(html("tmpla_league_nbv_357.html")).staffeln
  end
end
