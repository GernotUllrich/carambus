# frozen_string_literal: true

require "test_helper"

# Liga-Scrape über die neuen POST-Seiten (tm*.php, Phase 56-03b): Umschalter je Region, Ligen, Teams, Partien,
# Idempotenz, Budget. Antworten aus test/fixtures/html/cc_tm (DBU 2026/2027) über einen Fake-Client.
class LeagueScrapeTmTest < ActiveSupport::TestCase
  DIR = Rails.root.join("test/fixtures/html/cc_tm")
  BASE = 50_088_000
  P = League::ClubCloudTmParser

  # Liefert Übersicht und Liga 220 aus den Fixtures; jede andere Liga-Seite ist eine Fehlerseite.
  class FakeClient
    attr_accessor :budget
    attr_reader :posts

    def initialize(budget)
      @budget = budget
      @posts = []
    end

    def tm_overview
      File.read(DIR.join("tmpla_overview_empty.html"))
    end

    def tm_post(page, p)
      @posts << [page, p]
      @budget[:left] -= 1
      (p == "10|0|2026/2027|220") ? File.read(DIR.join("tmpla_league_220.html")) : "Forbidden"
    end

    def url_for(page, **params) = "https://billard-union.net/#{page}?#{params.to_query}"
  end

  setup do
    @region = Region.create!(id: BASE, name: "DBU tm-Test", shortname: "DBUTM", cc_id: 10,
      public_cc_url_base: "https://billard-union.net/")
    @season = Season.find_by(name: "2026/2027") || Season.create!(id: BASE + 1, name: "2026/2027")
    league_220 = P.parse_league(File.read(DIR.join("tmpla_league_220.html")))
    @clubs = league_220.teams.each_with_index.to_h do |t, i|
      [t.club_cc_id, Club.create!(id: BASE + 10 + i, name: "Verein #{t.club_cc_id}", shortname: "V#{t.club_cc_id}",
        cc_id: t.club_cc_id, region: @region)]
    end
    @club_of_team = league_220.teams.to_h { |t| [t.name, @clubs[t.club_cc_id]] }
  end

  def run_tm(budget = {left: 100, deferred: 0})
    client = FakeClient.new(budget)
    League.scrape_leagues_from_cc_tm(@region, @season, league_details: true, tm_client: client, post_budget: budget)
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

    leagues = League.where(organizer: @region, season: @season)
    assert_equal 18, leagues.count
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
    page = P.parse_league(File.read(DIR.join("tmpla_league_220.html")))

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

  test "Schreibmethode selbst idempotent (ohne Gate): zweiter Durchlauf derselben Seite erzeugt 0 Versionen" do
    run_tm
    page = P.parse_league(File.read(DIR.join("tmpla_league_220.html")))
    scraper = League::ClubCloudScraper.new(league: league_220, league_details: true)

    before = PaperTrail::Version.count
    scraper.scrape_from_tm_page(page, league_url: "https://billard-union.net/tmpla.php?p=10%7C0%7C2026%2F2027%7C220")
    assert_equal 0, PaperTrail::Version.count - before
  end

  # --- AC-4 -----------------------------------------------------------------------------------------

  test "Budget: Ligen ohne Budget werden verschoben; Fehlerseite einer Liga schreibt nichts" do
    budget = {left: 2, deferred: 0}
    client = run_tm(budget)

    assert_equal 2, client.posts.size, "2 POSTs, dann verschoben"
    assert_equal 0, budget[:left]
    assert budget[:deferred].positive?
    assert_equal 0, league_220.parties.count, "Liga 220 kam nicht mehr dran"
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
end
