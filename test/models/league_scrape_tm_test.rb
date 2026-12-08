# frozen_string_literal: true

require "test_helper"

# Liga-Scrape über die neuen POST-Seiten (tm*.php, Phase 56-03b): Umschalter je Region, Ligen, Teams, Partien,
# Idempotenz, Budget. Antworten aus test/fixtures/html/cc_tm (DBU 2026/2027) über einen Fake-Client.
class LeagueScrapeTmTest < ActiveSupport::TestCase
  DIR = Rails.root.join("test/fixtures/html/cc_tm")
  BASE = 50_088_000
  P = League::ClubCloudTmParser
  RAW_220 = File.read(DIR.join("tmpla_league_220.html"))
  # „BC International 1" führt in der CC ein eigenes Team-Logo statt eines Vereinswappens (keine Wappen-ID).
  # Die allgemeinen Tests brauchen alle 10 Teams auflösbar ⇒ Wappen 11076 (Verein in Prod) eingesetzt;
  # der echte Fall (Logo ohne Wappen) hat einen eigenen Test.
  LEAGUE_220 = RAW_220.gsub(%r{images/team/1426\.jpg[^']*' title=''}, "images/wappen/11076.gif' title='Wappen BC International 1'")

  # Liefert Übersicht und Liga-Seiten aus den Fixtures (Standard: DBU, Liga 220); jede andere Liga-Seite ist eine
  # Fehlerseite. `pages`: p => Dateiname oder HTML-String.
  class FakeClient
    attr_accessor :budget
    attr_reader :posts

    def initialize(budget, overview: "tmpla_overview_empty.html", pages: {"10|0|2026/2027|220" => LEAGUE_220}, reports: {},
      rate_limited: [])
      @budget = budget
      @overview = overview
      @pages = pages
      @reports = reports
      @rate_limited = rate_limited # Seiten, die (nach allen Wiederholungen) mit HTTP 429 enden
      @posts = []
    end

    # 56-03d: Spielbericht-PDF; unbekannter Bericht ⇒ Fehlerseite (kein PDF).
    def tm_report_pdf(p)
      @posts << ["tmrep.php", p]
      @budget[:left] -= 1
      raise ClubCloudPublicClient::RateLimited, "HTTP 429 für POST tmrep.php" if @rate_limited.include?("tmrep.php")
      @reports[p] ? File.binread(DIR.join(@reports[p])) : "Forbidden"
    end

    def tm_overview
      File.read(DIR.join(@overview))
    end

    def tm_post(page, p)
      @posts << [page, p]
      @budget[:left] -= 1
      raise ClubCloudPublicClient::RateLimited, "HTTP 429 für POST #{page}" if @rate_limited.include?(page)

      body = @pages[p]
      return "Forbidden" unless body

      body.end_with?(".html") ? File.read(DIR.join(body)) : body
    end

    def url_for(page, **params) = "https://billard-union.net/#{page}?#{params.to_query}"
  end

  setup do
    @region = Region.create!(id: BASE, name: "DBU tm-Test", shortname: "DBUTM", cc_id: 10,
      public_cc_url_base: "https://billard-union.net/")
    @season = Season.find_by(name: "2026/2027") || Season.create!(id: BASE + 1, name: "2026/2027")
    league_220 = P.parse_league(LEAGUE_220)
    @clubs = league_220.teams.each_with_index.to_h do |t, i|
      [t.club_cc_id, Club.create!(id: BASE + 10 + i, name: "Verein #{t.club_cc_id}", shortname: "V#{t.club_cc_id}",
        cc_id: t.club_cc_id, region: @region)]
    end
    @club_of_team = league_220.teams.to_h { |t| [t.name, @clubs[t.club_cc_id]] }
  end

  def run_tm(budget = {left: 100, deferred: 0}, region: @region, details: true, report_budget: nil,
    cache: ActiveSupport::Cache::MemoryStore.new, **client_opts)
    client = FakeClient.new(budget, **client_opts)
    League.scrape_leagues_from_cc_tm(region, @season, league_details: details, tm_client: client, post_budget: budget,
      report_budget: report_budget, report_failure_cache: cache)
    client
  end

  def league_220 = League.find_by(cc_id: 220, organizer: @region, season: @season)

  # --- AC-1 -----------------------------------------------------------------------------------------

  test "Umschalter: sb_spielplan.php 403 ⇒ POST-Weg, 200 ⇒ alter GET-Weg" do
    stub_request(:get, "https://billard-union.net/sb_spielplan.php").to_return(status: 403, body: "Forbidden")
    assert @region.cc_tm_league_pages?

    other = Region.create!(id: BASE + 2, name: "NBV tm-Test", shortname: "NBVTM", cc_id: 20, public_cc_url_base: "https://ndbv.test/")
    stub_request(:get, "https://ndbv.test/sb_spielplan.php").to_return(status: 200, body: "<select name='s'><option value='2026/2027'></select>")
    refute other.cc_tm_league_pages?

    gone = Region.create!(id: BASE + 3, name: "404 tm-Test", shortname: "X404", cc_id: 30, public_cc_url_base: "https://x404.test/")
    stub_request(:get, "https://x404.test/sb_spielplan.php").to_return(status: 404, body: "")
    refute gone.cc_tm_league_pages?, "404 ist kein Umbau — alter Weg, Guard sperrt fail-closed"
  end

  # --- AC-2 -----------------------------------------------------------------------------------------

  test "Ligen, Teams und Partien aus den tm-Seiten" do
    run_tm

    # Angelegt wird nur, was eine lesbare Detailseite hat (56-04a): 196 (erste Liga der Übersicht) und 220;
    # die übrigen 16 liefern im Fake eine Fehlerseite.
    leagues = League.where(organizer: @region, season: @season)
    assert_equal [196, 220], leagues.pluck(:cc_id).sort
    l = league_220
    assert_equal ["BL3B", "Karambol"], [l.shortname, l.discipline&.name]
    assert_equal 10, l.league_teams.count
    weywiesen = l.league_teams.find_by(name: "Billard Center Weywiesen 1")
    assert_equal [1430, @clubs[3174].id], [weywiesen.cc_id, weywiesen.club_id]

    assert_equal 90, l.parties.count
    assert_equal 18, l.parties.count { |p| p.data["result"].present? }
    party = l.parties.find_by(cc_id: 9220)
    assert_equal [3, "Hinrunde", "BC GT Buer 1", "1. BC Magdeburg 1", "3:5"],
      [party.day_seqno, party.round_name, party.league_team_a.name, party.league_team_b.name, party.data["result"]]
    assert_equal Time.utc(2026, 10, 24, 14, 0), party.date
    assert_equal party.league_team_a, party.host_league_team

    assert_equal 0, l.league_teams.where(region_id: nil).count + l.parties.where(region_id: nil).count
    assert PaperTrail::Version.where(item_type: "Party", item_id: party.id).all? { |v| v.region_id == @region.id }
    # Pool-Liga 196 (aus der Übersicht): Vereine unbekannt ⇒ Teams und Partien übersprungen, kein Abbruch
    assert_equal 0, League.find_by(cc_id: 196, organizer: @region, season: @season).parties.count
  end

  test "Bestehendes Team ohne auffindbaren Verein wird per Name genutzt; Lücken verhindern den Gate-Commit" do
    l = League.create!(id: BASE + 20, name: "1. Bundesliga - Dreiband", shortname: "BL3B", cc_id: 220, organizer: @region, season: @season)
    fremd = Club.create!(id: BASE + 21, name: "Fremdverband-Verein", shortname: "FV", cc_id: 999_999, region_id: regions(:nbv).id)
    team = l.league_teams.create!(id: BASE + 22, name: "BC GT Buer 1", club: fremd)
    @club_of_team["BC GT Buer 1"].destroy

    run_tm
    assert l.parties.where(league_team_a: team).exists?, "Team per Name gefunden, obwohl der Wappen-Verein fehlt"
    assert ScrapeFingerprint.where(scope: "standings", fingerprintable: l).exists?

    # Ein Team, das weder per Name noch per Verein auffindbar ist ⇒ Partien übersprungen ⇒ kein Gate-Commit
    l196 = League.find_by(cc_id: 196, organizer: @region, season: @season)
    refute ScrapeFingerprint.where(scope: "standings", fingerprintable: l196).exists?
  end

  test "DBU: neues Team über die DBU-Nr. des Vereins (Wappen-ID), Verein in einem Landesverband" do
    dbu_region = Region.find_by(id: League::DBU_ID)
    skip "DBU-Region (League::DBU_ID) nicht in den Fixtures" unless dbu_region
    l = League.create!(id: BASE + 30, name: "1. Bundesliga - Dreiband", shortname: "BL3B", cc_id: 220, organizer: dbu_region, season: @season)
    lv = Club.create!(id: BASE + 31, name: "Weywiesen (LV)", shortname: "BCW", dbu_nr: 3174, region_id: regions(:nbv).id)
    page = P.parse_league(LEAGUE_220)

    League::ClubCloudScraper.new(league: l, league_details: true).scrape_from_tm_page(page)
    assert_equal lv.id, l.league_teams.find_by(name: "Billard Center Weywiesen 1")&.club_id
  end

  # --- AC-3 -----------------------------------------------------------------------------------------

  test "Bestehende Partie im Altformat wird wiedergefunden; zweiter Lauf erzeugt 0 Versionen, Gate überspringt" do
    l = League.create!(id: BASE + 5, name: "1. Bundesliga - Dreiband", shortname: "BL3B", cc_id: 220, organizer: @region, season: @season)
    buer = l.league_teams.create!(id: BASE + 6, name: "BC GT Buer 1", club: @club_of_team["BC GT Buer 1"])
    mag = l.league_teams.create!(id: BASE + 7, name: "1. BC Magdeburg 1", club: @club_of_team["1. BC Magdeburg 1"])
    old = l.parties.create!(id: BASE + 8, cc_id: 9220, day_seqno: 3, round_name: "Hinrunde", league_team_a: buer,
      league_team_b: mag, host_league_team: buer, data: {"result" => "3:5"}, date: Time.utc(2026, 10, 24, 14),
      source_url: "https://billard-union.net/sb_spielplan.php?p=10--2026/2027-220")

    run_tm
    assert_equal 1, l.parties.where(cc_id: 9220).count, "keine Dublette"
    assert_equal old.id, l.parties.find_by(cc_id: 9220).id

    before = PaperTrail::Version.count
    client = run_tm
    assert_equal 0, PaperTrail::Version.count - before, "Folgelauf ohne Quelländerung"
    assert_equal [["tmpla.php", "10|0|2026/2027|220"]], client.posts.select { |_, p| p.end_with?("|220") }
  end

  test "Heim/Gast in der CC getauscht: Partie ohne Bericht wird umgedreht statt dupliziert" do
    l = League.create!(id: BASE + 50, name: "1. Bundesliga - Dreiband", shortname: "BL3B", cc_id: 220, organizer: @region, season: @season)
    buer = l.league_teams.create!(id: BASE + 51, name: "BC GT Buer 1", club: @club_of_team["BC GT Buer 1"])
    mag = l.league_teams.create!(id: BASE + 52, name: "1. BC Magdeburg 1", club: @club_of_team["1. BC Magdeburg 1"])
    # Bestand: Spieltag 3 Hinrunde als Magdeburg – Buer, noch ohne Bericht; die CC führt Buer – Magdeburg (9220)
    old = l.parties.create!(id: BASE + 53, day_seqno: 3, round_name: "Hinrunde", league_team_a: mag,
      league_team_b: buer, host_league_team: mag, data: {"result" => ":"})
    # Mit Bericht (cc_id gesetzt) wird nie umgedreht — anderes Paar, anderer Spieltag, als Kontrolle
    kept = l.parties.create!(id: BASE + 54, cc_id: 1, day_seqno: 99, round_name: "Hinrunde", league_team_a: mag,
      league_team_b: buer, host_league_team: mag)

    run_tm
    assert_equal 1, l.parties.where(day_seqno: 3, round_name: "Hinrunde").where(league_team_a: [buer, mag], league_team_b: [buer, mag]).count,
      "keine Dublette"
    old.reload
    assert_equal [buer, mag, buer, 9220, "3:5"], [old.league_team_a, old.league_team_b, old.host_league_team, old.cc_id, old.data["result"]]
    assert_equal [mag, buer], [kept.reload.league_team_a, kept.league_team_b]
  end

  test "Schreibmethode selbst idempotent (ohne Gate): zweiter Durchlauf derselben Seite erzeugt 0 Versionen" do
    run_tm
    page = P.parse_league(LEAGUE_220)
    scraper = League::ClubCloudScraper.new(league: league_220, league_details: true)

    before = PaperTrail::Version.count
    scraper.scrape_from_tm_page(page, league_url: "https://billard-union.net/tmpla.php?p=10%7C0%7C2026%2F2027%7C220")
    assert_equal 0, PaperTrail::Version.count - before
  end

  # --- 56-04a: Landesverband, Quelle-Ligen, Freilos ----------------------------------------------------

  NBV_357 = "20|0|2026/2027|357"

  def nbv_region
    Region.create!(id: BASE + 40, name: "NBV tm-Test", shortname: "NBVTM", cc_id: 20, public_cc_url_base: "https://ndbv.test/")
  end

  test "LV: Liga mit Quelle (354, DBU-Spiegelung) wird nicht angelegt, eigene Liga 357 schon" do
    nbv = nbv_region
    client = run_tm(region: nbv, overview: "tmpla_overview_nbv.html", pages: {NBV_357 => "tmpla_league_nbv_357.html"})

    assert_nil League.find_by(cc_id: 354, organizer: nbv, season: @season), "Spiegelung nicht übernommen"
    l357 = League.find_by(cc_id: 357, organizer: nbv, season: @season)
    assert l357, "LV-eigene Liga angelegt"
    assert_equal ["OLP", nbv.id], [l357.shortname, l357.region_id]
    assert_includes l357.source_url, "tmpla.php"
    assert_equal [357], League.where(organizer: nbv, season: @season).pluck(:cc_id), "Fehlerseiten legen nichts an"
    refute client.posts.any? { |_, p| p.end_with?("|354") }, "354 kommt aus der Übersicht, kein eigener POST"
    assert client.posts.any? { |_, p| p.end_with?("|362") }, "Kreisklasse (2 Staffeln) wird seit 56-04b abgerufen"
    assert_nil League.find_by(cc_id: 362, organizer: nbv, season: @season), "Fehlerseite der Staffel-Liga legt nichts an"
  end

  test "LV, nur Liste (ohne Detailseiten): keine neuen Ligen, bestehende werden gepflegt" do
    nbv = nbv_region
    existing = League.create!(id: BASE + 41, name: "Oberliga - Pool", shortname: "OL", cc_id: 357, organizer: nbv, season: @season)

    client = run_tm(region: nbv, details: false, overview: "tmpla_overview_nbv.html")
    assert_empty client.posts
    assert_equal [existing.id], League.where(organizer: nbv, season: @season).pluck(:id)
    assert_equal "OLP", existing.reload.shortname
  end

  test "Freilos-Partie: keine Party, nicht übersprungen ⇒ Gate committet" do
    doc = Nokogiri::HTML(LEAGUE_220)
    row = doc.css("tr").find { |tr| tr.css("> td").size >= 8 && tr.css("> td")[6].text.strip == "1. BC Magdeburg 1" }
    row.css("> td")[6].content = "FREILOS"
    row.css("> td")[5].inner_html = ""

    run_tm(pages: {"10|0|2026/2027|220" => doc.to_html})
    l = league_220
    assert_nil l.league_teams.find_by(name: "FREILOS"), "kein Pseudo-Team"
    assert_equal 89, l.parties.count, "Freilos-Zeile ohne Party"
    assert ScrapeFingerprint.where(scope: "standings", fingerprintable: l).exists?, "Gate committet"
  end

  test "Freilos zählt nicht als übersprungen, ein unbekanntes Team weiterhin (Gate bleibt offen)" do
    run_tm
    page = P.parse_league(LEAGUE_220)
    bye = page.parties.first.with(team_b_name: "FREILOS", club_b_cc_id: 9000)
    unknown = page.parties.second.with(team_b_name: "Landesauswahl X", club_b_cc_id: 101)
    page = page.with(parties: [bye, unknown] + page.parties.drop(2))

    stats = League::ClubCloudScraper.new(league: league_220, league_details: true).scrape_from_tm_page(page)
    assert_equal [1, 1], [stats[:byes], stats[:skipped]]
  end

  # Nacht 01./02.12.: „Spielfrei" (Liga mit ungerader Teamzahl) wurde als Team angelegt — mit Wappen-ID
  # (101/110/12005) fehlte der Verein ⇒ Gate nie committet; ohne Wappen-ID matchte der Vereinslookup
  # `cc_id IS NULL` ⇒ Team an einem beliebigen Verein ohne cc_id (Prod: Platzhalter 969, „XXXX - PBC Bork").
  test "Spielfrei wie Freilos: kein Team, keine Party, nicht übersprungen — mit und ohne Wappen-ID" do
    run_tm
    Club.create!(id: BASE + 60, name: "", shortname: "", cc_id: nil, region: @region) # Köder: Verein ohne cc_id
    page = P.parse_league(LEAGUE_220)
    with_crest = page.parties.first.with(team_b_name: "Spielfrei", club_b_cc_id: 101)
    without_crest = page.parties.second.with(team_a_name: "spielfrei ", club_a_cc_id: nil)
    page = page.with(parties: [with_crest, without_crest] + page.parties.drop(2))

    stats = League::ClubCloudScraper.new(league: league_220, league_details: true).scrape_from_tm_page(page)
    assert_equal [2, 0], [stats[:byes], stats[:skipped]]
    assert_empty league_220.league_teams.where("name ILIKE ?", "%spielfrei%")
  end

  test "Neues Team ohne Wappen-ID: kein Treffer auf einen Verein mit cc_id NULL" do
    run_tm
    Club.create!(id: BASE + 61, name: "", shortname: "", cc_id: nil, region: @region)
    page = P.parse_league(LEAGUE_220)
    page = page.with(parties: [page.parties.first.with(team_b_name: "Ohne Wappen 1", club_b_cc_id: nil)])

    stats = League::ClubCloudScraper.new(league: league_220, league_details: true).scrape_from_tm_page(page)
    assert_nil league_220.league_teams.find_by(name: "Ohne Wappen 1"), "kein Team an einem Zufallsverein"
    assert_equal 1, stats[:skipped]
  end

  test "Echte CC-Seite: Team mit eigenem Logo (ohne Wappen) — neu übersprungen, bestehend per Name genutzt" do
    l = League.create!(id: BASE + 70, name: "1. Bundesliga - Dreiband", shortname: "BL3B", cc_id: 220, organizer: @region, season: @season)
    page = P.parse_league(RAW_220)
    assert_nil page.teams.find { |t| t.name == "BC International 1" }.club_cc_id

    stats = League::ClubCloudScraper.new(league: l, league_details: true).scrape_from_tm_page(page)
    assert_nil l.league_teams.find_by(name: "BC International 1")
    assert_equal 18, stats[:skipped], "9 Gegner × Hin/Rück ⇒ Gate bleibt offen"

    intl = Club.create!(id: BASE + 71, name: "Billard-Club International e.V.", shortname: "BCI", cc_id: 11_076, region: @region)
    l.league_teams.create!(id: BASE + 72, name: "BC International 1", club: intl)
    stats = League::ClubCloudScraper.new(league: l, league_details: true).scrape_from_tm_page(page)
    assert_equal 0, stats[:skipped]
  end

  # --- AC-4 -----------------------------------------------------------------------------------------

  test "Budget: Ligen ohne Budget werden verschoben; Fehlerseite einer Liga schreibt nichts" do
    budget = {left: 2, deferred: 0}
    client = run_tm(budget)

    assert_equal 2, client.posts.size, "2 POSTs, dann verschoben"
    assert_equal 0, budget[:left]
    assert budget[:deferred].positive?
    assert_nil league_220, "Liga 220 kam nicht mehr dran — verschoben und (56-04a) auch nicht angelegt"
    # Die beiden abgerufenen Ligen lieferten 'Forbidden' ⇒ UnexpectedPage ⇒ keine Partien, kein Fingerprint
    refute ScrapeFingerprint.where(scope: "standings", fingerprintable: League.where(cc_id: [197, 198], organizer: @region).to_a).exists?
  end

  test "Unlesbare Übersicht: Region übersprungen, kein Fehler nach oben" do
    client = FakeClient.new({left: 10, deferred: 0})
    def client.tm_overview = "Forbidden"

    assert_nothing_raised do
      League.scrape_leagues_from_cc_tm(@region, @season, league_details: true, tm_client: client, post_budget: client.budget)
    end
    assert_equal 0, League.where(organizer: @region, season: @season).count
  end

  # --- BLMR: zwei „Verbandsliga"/„Landesliga" (PBVRW 570/571, PBVM 591/592) — Prod: beide in EINEM Record ------------
  BLMR_PAGES = %w[570 571 591 592].to_h { |id| ["13-0-2026/2027-#{id}", "tmpla_league_nbv_357.html"] }.freeze

  def blmr_region
    Region.create!(id: BASE + 50, name: "BLMR tm-Test", shortname: "BLMRTM", cc_id: 13, public_cc_url_base: "https://blmr.test/")
  end

  def blmr_leagues(region)
    League.where(organizer: region, season: @season, cc_id: [570, 571, 591, 592]).order(:cc_id)
      .pluck(:cc_id, :name, :staffel_text)
  end

  test "BLMR: gleichnamige Ligen zweier Wettbewerbs-Gruppen werden getrennte Ligen; zweiter Lauf ändert keine cc_id" do
    blmr = blmr_region
    run_tm(region: blmr, overview: "tmpla_overview_blmr.html", pages: BLMR_PAGES)
    expected = [[570, "Verbandsliga", "PBVRW"], [571, "Landesliga", "PBVRW"],
      [591, "Verbandsliga", "PBVM"], [592, "Landesliga", "PBVM"]]
    assert_equal expected, blmr_leagues(blmr)

    ids = League.where(organizer: blmr, season: @season).pluck(:id)
    v0 = PaperTrail::Version.where(item_type: "League").count
    run_tm(region: blmr, overview: "tmpla_overview_blmr.html", pages: BLMR_PAGES)
    assert_equal expected, blmr_leagues(blmr)
    assert_equal ids.sort, League.where(organizer: blmr, season: @season).pluck(:id).sort, "keine neuen Ligen"
    assert_equal v0, PaperTrail::Version.where(item_type: "League").count, "kein cc_id-Ping-Pong"
  end

  test "BLMR: eindeutige Ligennamen bekommen keine Staffel aus der Wettbewerbs-Gruppe" do
    blmr = blmr_region
    run_tm(region: blmr, overview: "tmpla_overview_blmr.html", pages: BLMR_PAGES.merge("13-0-2026/2027-587" => "tmpla_league_nbv_357.html"))
    assert_nil League.find_by(organizer: blmr, season: @season, cc_id: 587).staffel_text, "Oberliga gibt es nur einmal"
  end

  # --- Plan 56-04b: Ligen mit mehreren Staffeln (NBV Kreisklasse - Pool 362: A = 12, B = 13) -----------------------
  NBV_362 = "20|0|2026/2027|362"
  STAFFEL_PAGES = {NBV_362 => "tmpla_league_nbv_362.html", "#{NBV_362}|13" => "tmpla_league_nbv_362_13.html"}.freeze

  def staffel_setup
    nbv = nbv_region
    [P.parse_league(File.read(DIR.join("tmpla_league_nbv_362.html"))),
      P.parse_league(File.read(DIR.join("tmpla_league_nbv_362_13.html")))].flat_map(&:teams).map(&:club_cc_id).uniq
      .each_with_index do |cc, i|
        Club.create!(id: BASE + 60 + i, name: "NBV-Verein #{cc}", shortname: "N#{cc}", cc_id: cc, region: nbv)
      end
    leagues = {12 => "A", 13 => "B"}.map.with_index do |(id2, st), i|
      League.create!(id: BASE + 70 + i, name: "Kreisklasse - Pool", shortname: "EKKP", cc_id: 362, cc_id2: id2, discipline: Branch.find_by_name("Pool"),
        staffel_text: st, organizer: nbv, season: @season)
    end
    [nbv, leagues]
  end

  def staffel_ids(nbv) = League.where(organizer: nbv, season: @season, cc_id: 362).order(:id).pluck(:id)

  test "Staffeln: jede Staffel füllt ihre vorhandene Liga (cc_id2), keine neuen Ligen, zweiter Lauf 0 Versionen" do
    nbv, (a, b) = staffel_setup
    client = run_tm(region: nbv, overview: "tmpla_overview_nbv.html", pages: STAFFEL_PAGES)

    assert_equal [a.id, b.id], staffel_ids(nbv)
    assert_equal 1, client.posts.count { |_, p| p == "#{NBV_362}|13" }, "Staffel A kommt von der Liga-Seite, nur B extra"
    refute client.posts.any? { |_, p| p == "#{NBV_362}|12" }
    teams_a = P.parse_league(File.read(DIR.join("tmpla_league_nbv_362.html"))).teams.map(&:name).sort
    assert_equal teams_a, a.reload.league_teams.pluck(:name).sort
    assert b.reload.parties.any? && a.parties.any?
    assert_empty a.league_teams.pluck(:id) & b.league_teams.pluck(:id)
    assert ScrapeFingerprint.where(scope: "standings", fingerprintable: [a, b]).count == 2, "je Staffel ein Gate"

    v0 = PaperTrail::Version.count
    run_tm(region: nbv, overview: "tmpla_overview_nbv.html", pages: STAFFEL_PAGES)
    assert_equal v0, PaperTrail::Version.count
    assert_equal [a.id, b.id], staffel_ids(nbv)
  end

  test "Staffeln: Altbestand ohne cc_id2 wird über den Staffelnamen gefunden und bekommt cc_id2" do
    nbv, (a, b) = staffel_setup
    a.update_columns(cc_id2: nil) # zwei Staffeln ohne cc_id2 verbietet die Eindeutigkeit (cc_id + cc_id2)
    run_tm(region: nbv, overview: "tmpla_overview_nbv.html", pages: STAFFEL_PAGES)

    assert_equal [a.id, b.id], staffel_ids(nbv)
    assert_equal [[12, "A"], [13, "B"]], [a.reload, b.reload].map { |l| [l.cc_id2, l.staffel_text] }
  end

  test "Staffeln: Budget reicht nur für die Liga-Seite ⇒ Staffel A gescrapt, B verschoben" do
    nbv, (a, b) = staffel_setup
    # Übersicht NBV: erste Liga (354) ohne POST; Kreisklasse 362 ist die 9. Liga — nur sie bekommt hier Seiten
    budget = {left: 100, deferred: 0}
    client = FakeClient.new(budget, overview: "tmpla_overview_nbv.html", pages: STAFFEL_PAGES)
    def client.tm_post(page, p)
      @budget[:left] = 0 if p == "20|0|2026/2027|362"
      super.tap { @budget[:left] = [@budget[:left], 0].max }
    end
    League.scrape_leagues_from_cc_tm(nbv, @season, league_details: true, tm_client: client, post_budget: budget)

    assert ScrapeFingerprint.where(scope: "standings", fingerprintable: a).exists?
    refute ScrapeFingerprint.where(scope: "standings", fingerprintable: b).exists?
    assert_empty b.reload.parties
    refute client.posts.any? { |_, p| p == "#{NBV_362}|13" }
    assert budget[:deferred].positive?
  end

  test "Staffeln: Reiterzahl weicht von der Übersicht ab ⇒ nichts geschrieben" do
    nbv, (a, b) = staffel_setup
    run_tm(region: nbv, overview: "tmpla_overview_nbv.html", pages: {NBV_362 => "tmpla_league_nbv_357.html"})

    assert_equal [a.id, b.id], staffel_ids(nbv)
    assert_empty a.reload.parties
    refute ScrapeFingerprint.where(scope: "standings", fingerprintable: [a, b]).exists?
  end

  # --- 56-03d: Einzelspiele aus dem PDF-Spielbericht ------------------------------------------------------

  REPORT_9220 = "10||2026/2027|220|0|9220"
  # Golden 9220 wie in test/services/league/club_cloud_tm_parser_test.rb (Prod, alter Weg).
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
  HOME_9220 = ["Volkan Cetin", "Ramazan Durdu", "Stefan Lenting", "Stefan Dirks"].freeze
  GUEST_9220 = ["Ömer Karakurt", "Radek Novak", "Markus Schönhoff", "Hakan Celik"].freeze

  # Spieler der Partie 9220 mit Saison-Teilnahme beim Verein ihres Teams; skip: Namen ohne Teilnahme.
  def players_9220(skip: [])
    {"BC GT Buer 1" => HOME_9220, "1. BC Magdeburg 1" => GUEST_9220}.flat_map do |team, names|
      names.map.with_index do |name, i|
        first, last = name.split(" ", 2)
        player = Player.create!(id: BASE + 200 + (team.start_with?("BC") ? 0 : 10) + i, firstname: first, lastname: last)
        unless skip.include?(name)
          SeasonParticipation.create!(id: BASE + 300 + player.id - BASE, player: player, season: @season,
            club: @club_of_team[team])
        end
        [name, player]
      end
    end.to_h
  end

  def dreiband
    Discipline.find_by(name: "Dreiband groß") || Discipline.create!(id: BASE + 50, name: "Dreiband groß")
  end

  def party_9220 = league_220.parties.find_by(cc_id: 9220)

  test "Einzelspiele: Bericht 9220 ⇒ 4 PartyGames wie der alte Weg (Golden), Versionen mit region_id" do
    players = players_9220
    discipline = dreiband
    client = run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"})

    games = party_9220.party_games.order(:seqno)
    assert_equal [1, 2, 3, 4], games.map(&:seqno)
    assert_equal GOLDEN_9220.map { |g| [g[0], g[1], players[g[2]].id, players[g[3]].id, g[4]] },
      games.map { |g| [g.seqno, g.name, g.player_a_id, g.player_b_id, g.data["result"]] }
    assert games.all? { |g| g.discipline_id == discipline.id && g.region_id == @region.id }
    assert PaperTrail::Version.where(item_type: "PartyGame", item_id: games.map(&:id)).all? { |v| v.region_id == @region.id }
    assert_equal 1, client.posts.count { |page, p| page == "tmrep.php" && p == REPORT_9220 }
  end

  test "Einzelspiele: zweiter Lauf holt keinen Bericht und erzeugt 0 Versionen; Partie ohne Ergebnis nie" do
    players_9220
    dreiband
    run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"})

    before = PaperTrail::Version.count
    client = run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"})
    assert_equal 0, PaperTrail::Version.count - before
    refute client.posts.any? { |page, p| page == "tmrep.php" && p == REPORT_9220 }, "Bericht nur einmal"
    future = league_220.parties.select { |pa| pa.data["result"].blank? }.map(&:cc_id)
    assert future.any?
    refute client.posts.any? { |page, p| page == "tmrep.php" && future.include?(p.split("|").last.to_i) }
  end

  test "Einzelspiele: Spieler ohne Saison-Teilnahme über den Kader (tmtea) per DBU-Nr.; kein Player angelegt" do
    players = players_9220(skip: ["Volkan Cetin"])
    players["Volkan Cetin"].update!(dbu_nr: 117_480)
    dreiband
    buer_p = P.parse_league(LEAGUE_220).teams.find { |t| t.name == "BC GT Buer 1" }.p
    kader = File.read(DIR.join("tmtea_220_1430.html")).gsub("Markus Wirgs", "Volkan Cetin")
    count = Player.count
    client = run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"},
      pages: {"10|0|2026/2027|220" => LEAGUE_220, buer_p => kader})

    assert_equal players["Volkan Cetin"].id, party_9220.party_games.find_by(seqno: 1).player_a_id
    assert_equal 1, client.posts.count { |page, _| page == "tmtea.php" }, "Kader nur für das Team mit Lücke"
    assert_equal count, Player.count
  end

  test "Einzelspiele: Kader ohne DBU-Nr. ⇒ keine Suche nach dbu_nr nil, Partie ungeschrieben" do
    players = players_9220(skip: ["Volkan Cetin"])
    dreiband
    buer_p = P.parse_league(LEAGUE_220).teams.find { |t| t.name == "BC GT Buer 1" }.p
    kader = File.read(DIR.join("tmtea_220_1430.html")).gsub("Markus Wirgs", "Volkan Cetin")
      .gsub('name="m" value="117480"', 'name="m" value=""')
    # Genau ein fremder Spieler ohne Nummer: ohne Guard wäre er der Treffer für where(dbu_nr: nil).
    players["Volkan Cetin"].update!(dbu_nr: 555)
    Player.where(dbu_nr: nil).find_each.with_index { |pl, i| pl.update_columns(dbu_nr: 900_000 + i) }
    Player.create!(id: BASE + 299, firstname: "Fremd", lastname: "Ohne Nummer")
    run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"}, pages: {"10|0|2026/2027|220" => LEAGUE_220, buer_p => kader})

    assert_empty party_9220.party_games
  end

  test "Einzelspiele: ein unauflösbarer Spieler ⇒ ganze Partie ungeschrieben, kein Player angelegt" do
    players_9220(skip: ["Hakan Celik"])
    dreiband
    count = Player.count
    run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"}) # Kader liefert Fehlerseite

    assert_empty party_9220.party_games
    assert_equal count, Player.count
  end

  test "Einzelspiele: Ergebnis passt nicht, Fehlerseite oder fehlende Disziplin ⇒ nichts geschrieben, 7 Tage gesperrt" do
    players_9220
    cache = ActiveSupport::Cache::MemoryStore.new
    run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"}, cache: cache) # Disziplin „Dreiband groß“ fehlt
    assert_empty party_9220.party_games
    assert cache.exist?("tm_report_failed:#{party_9220.id}")

    dreiband
    client = run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"}, cache: cache)
    refute client.posts.any? { |page, p| page == "tmrep.php" && p == REPORT_9220 }, "gesperrt"

    party_9220.update!(data: {"result" => "4:4"})
    run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"})
    assert_empty party_9220.reload.party_games, "Ergebnis der Partie weicht vom Bericht ab"
  end

  # Nacht 08.12.2026: 12 Berichte nach HTTP 429 für 7 Tage gesperrt, 38 Pausen à 30 s (~19 min). 429 = zu dicht
  # abgerufen, nicht „Seite unlesbar“: Bericht verschoben, Region holt keine weiteren Berichte, keine Sperre.
  test "Einzelspiele: HTTP 429 beim Bericht ⇒ deferred ohne Sperre, Region holt keine weiteren Berichte" do
    rows = P.parse_league(LEAGUE_220).parties.count { |r| r.report_cc_id.to_i.positive? && r.report_p.present? && r.result.present? }
    assert_operator rows, :>, 1, "Fixture braucht mehrere Berichte"
    cache = ActiveSupport::Cache::MemoryStore.new
    report_budget = {left: 50, deferred: 0}
    client = run_tm(report_budget: report_budget, cache: cache, rate_limited: %w[tmrep.php])

    assert_equal 1, client.posts.count { |page, _| page == "tmrep.php" }, "nach dem ersten 429 kein weiterer Bericht"
    refute cache.exist?("tm_report_failed:#{party_9220.id}")
    assert_empty league_220.parties.filter_map { |pa| pa.id if cache.exist?("tm_report_failed:#{pa.id}") }
    assert_equal 0, report_budget[:left]
    assert_operator report_budget[:deferred], :>=, rows
  end

  test "Einzelspiele: HTTP 429 beim Kader ⇒ deferred, nicht unresolved gesperrt" do
    players_9220(skip: ["Volkan Cetin"])
    dreiband
    cache = ActiveSupport::Cache::MemoryStore.new
    client = run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"}, cache: cache, rate_limited: %w[tmtea.php])

    assert_empty party_9220.party_games
    refute cache.exist?("tm_report_failed:#{party_9220.id}")
    assert_equal 1, client.posts.count { |page, _| page == "tmtea.php" }
  end

  test "Einzelspiele: Gate überspringt die Liga, fehlender Bericht wird trotzdem geholt" do
    run_tm
    assert_empty party_9220.party_games
    players_9220
    dreiband
    run_tm(reports: {REPORT_9220 => "tmrep_220_9220.pdf"})
    assert_equal 4, party_9220.party_games.count
  end

  test "Einzelspiele: Berichts-Budget getrennt vom Liga-Budget; leeres Budget ⇒ deferred, nichts geholt" do
    players_9220
    dreiband
    client = run_tm(report_budget: {left: 0, deferred: 0}, reports: {REPORT_9220 => "tmrep_220_9220.pdf"})
    assert_empty party_9220.party_games
    refute client.posts.any? { |page, _| page == "tmrep.php" }

    budget = {left: 1, deferred: 0}
    run_tm(report_budget: budget, reports: {REPORT_9220 => "tmrep_220_9220.pdf"})
    assert_equal 0, budget[:left]
    assert budget[:deferred].positive?, "übrige 17 Berichte verschoben"
  end

  # Liga mit einer Partie, deren Bericht direkt verarbeitet wird (ohne Übersicht/Liga-POST).
  def report_league(cc_id, home, guest, result, report_cc_id)
    l = League.create!(id: BASE + 60 + cc_id % 10, name: "Liga #{cc_id}", shortname: "L#{cc_id}", cc_id: cc_id, organizer: @region, season: @season)
    club = @clubs.values.first
    a = l.league_teams.create!(name: home, club: club)
    b = l.league_teams.create!(name: guest, club: club)
    l.parties.create!(cc_id: report_cc_id, day_seqno: 1, round_name: "Hinrunde", league_team_a: a, league_team_b: b,
      host_league_team: a, data: {"result" => result})
    row = P::PartyRow.new(round_name: "Hinrunde", day_seqno: 1, date: nil, team_a_name: home, team_b_name: guest,
      club_a_cc_id: nil, club_b_cc_id: nil, result: result, report_cc_id: report_cc_id,
      report_p: "10||2026/2027|#{cc_id}|0|#{report_cc_id}", remarks: nil)
    page = P::LeaguePage.new(name: l.name, competition: nil, branch: nil, standings: [], teams: [], parties: [row],
      source: nil, staffeln: [])
    [l, page, club]
  end

  def season_player(name, club, id)
    first, last = name.split(" ", 2)
    Player.create!(id: id, firstname: first, lastname: last).tap do |pl|
      SeasonParticipation.create!(id: id + 1000, player: pl, season: @season, club: club)
    end
  end

  test "Einzelspiele: Doppel ⇒ Team aus beiden Spielern, Folgelauf findet dasselbe Team" do
    l, page, club = report_league(206, "Barkhofen / Wansner", "Stadler / Stadler", "3:5", 9210)
    ids = ["Ivonne Barkhofen", "Andre Wansner", "Chantal Stadler", "Dennis Stadler"].each_with_index
      .to_h { |n, i| [n, season_player(n, club, BASE + 400 + i).id] }
    Discipline.find_by(name: "8-Ball Doppel") || Discipline.create!(id: BASE + 51, name: "8-Ball Doppel")
    client = FakeClient.new({left: 5, deferred: 0}, reports: {"10||2026/2027|206|0|9210" => "tmrep_dbu_206_9210.pdf"})

    stats = League::ClubCloudScraper.new(league: l).scrape_reports_from_tm_page(page, client: client,
      cache: ActiveSupport::Cache::MemoryStore.new)
    assert_equal 1, stats[:written]
    game = l.parties.first.party_games.sole
    team_a = Player.find(game.player_a_id)
    assert_equal "Team", team_a.type
    assert_equal [ids["Andre Wansner"], ids["Ivonne Barkhofen"]].sort, Player.find(game.player_a_id).data["players"].map { |x| x["player_id"] }.sort
    assert_equal({"Ergebnis:" => "3:5", "Punkte:" => "0:1"}, game.data["result"])

    teams = Team.count
    game.destroy!
    League::ClubCloudScraper.new(league: l).scrape_reports_from_tm_page(page, client: client,
      cache: ActiveSupport::Cache::MemoryStore.new)
    assert_equal teams, Team.count, "find_team statt neuem Team"
    assert_equal team_a.id, l.parties.first.party_games.sole.player_a_id
  end

  test "Einzelspiele: nicht ausgetragene Spiele ⇒ PartyGame ohne Spieler mit 0:0" do
    l, page, club = report_league(145, "BC Großrosseln 1", "C.d.B. Saargemünd 1", "2:6", 5371)
    ["Serge Ippolito", "Nicolas Perrin", "Christian Oswald", "Luigi Gei", "Béné Infantino", "Thomas Calisse",
      "Jürgen Scherer", "Joel Bonnefoy"].each_with_index { |n, i| season_player(n, club, BASE + 420 + i) }
    Discipline.find_by(name: "Cadre 38/2") || Discipline.create!(id: BASE + 52, name: "Cadre 38/2")
    Discipline.find_by(name: "Freie Partie klein") || Discipline.create!(id: BASE + 53, name: "Freie Partie klein")
    client = FakeClient.new({left: 5, deferred: 0}, reports: {"10||2026/2027|145|0|5371" => "tmrep_bvs_145_5371.pdf"})

    League::ClubCloudScraper.new(league: l).scrape_reports_from_tm_page(page, client: client,
      cache: ActiveSupport::Cache::MemoryStore.new)
    games = l.parties.first.party_games.order(:seqno)
    assert_equal 8, games.size
    assert_equal [[nil, nil, {"Ergebnis:" => "0:0", "Punkte:" => "0:0"}]] * 4,
      games.first(4).map { |g| [g.player_a_id, g.player_b_id, g.data["result"]] }
    assert games.last(4).all? { |g| g.player_a_id && g.player_b_id }
  end

  test "Einzelspiele: Teamname mit doppeltem Leerzeichen (HTML) passt zum PDF (BVS-Befund Dev-Probe)" do
    l, page, club = report_league(206, "Barkhofen /  Wansner", "Stadler / Stadler", "3:5", 9210)
    ["Ivonne Barkhofen", "Andre Wansner", "Chantal Stadler", "Dennis Stadler"].each_with_index { |n, i| season_player(n, club, BASE + 440 + i) }
    Discipline.find_by(name: "8-Ball Doppel") || Discipline.create!(id: BASE + 51, name: "8-Ball Doppel")
    client = FakeClient.new({left: 5, deferred: 0}, reports: {"10||2026/2027|206|0|9210" => "tmrep_dbu_206_9210.pdf"})

    stats = League::ClubCloudScraper.new(league: l).scrape_reports_from_tm_page(page, client: client,
      cache: ActiveSupport::Cache::MemoryStore.new)
    assert_equal({reports: 1, written: 1}, stats.to_h.symbolize_keys)
  end
end
