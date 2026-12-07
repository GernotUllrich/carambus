# frozen_string_literal: true

require "test_helper"

# Plan 56-14: Der Vereinsscrape findet einen bekannten Verein über Kennungen (Listung → cc_id → DBU-Nr.) statt nur
# über den Namen. Bis 2026-12 legte jede Umbenennung und jeder URL-Wechsel der CC einen zweiten Verein an
# (Prod: 7 DBU-Nummern doppelt, z. B. „Ascota Billard“ → „Chemnitzer … e.V“, BSG Osnabrück 126/3389).
class RegionScrapeClubsIdentityTest < ActiveSupport::TestCase
  CC = "https://ident-cc.example/"

  def list(cc_id, shortname)
    "<article><table class='silver'><tr><td><a href='#' onclick='return cp(0,#{cc_id})' title='#{shortname}' " \
      "class='cc_bluelink'>#{shortname}</a></td></tr></table></article>"
  end

  def details(name, dbu)
    "<aside><table class='silver'><tr><td>Verband</td><td>Identverband e.V. (IDV)</td></tr>" \
      "<tr><td>Verein</td><td>#{name}</td></tr><tr><td>DBU-Nr.</td><td>#{dbu}</td></tr></table></aside>"
  end

  setup do
    @region = Region.create!(name: "Identverband e.V.", shortname: "IDV", cc_id: 31, public_cc_url_base: CC)
  end

  def page(cc_id, shortname, name, dbu)
    @pages = {[nil] => list(cc_id, shortname), [cc_id] => details(name, dbu)}
  end

  def scrape
    http = ->(_uri, params) { ["200", @pages.fetch([params[:a]])] }
    client = ClubCloudPublicClient.new(base_url: CC, fed_id: @region.cc_id, http: http, sleeper: ->(_) {})
    ClubCloudPublicClient.stub(:new, client) do
      @region.scrape_clubs(Season.current_season, from_background: true, player_details: false)
    end
  end

  test "Umbenennung bei bekannter Listung: derselbe Verein, alter Name bleibt Synonym" do
    club = Club.create!(name: "Ascota Billard", shortname: "Ascota Billard", region: @region, cc_id: 1539,
      dbu_nr: 1539)
    ClubCcEntry.record!(club, @region, 1539)
    page(1539, "CWSV", "Chemnitzer Freizeit- u. Wohngebietssportverein e.V", 1539)

    assert_no_difference -> { Club.count } do
      scrape
    end

    club.reload
    assert_equal "Chemnitzer Freizeit- u. Wohngebietssportverein e.V", club.name
    assert_equal "CWSV", club.shortname
    assert_includes club.synonyms.split("\n"), "Ascota Billard"
  end

  test "ohne Listung: Treffer über Region + cc_id" do
    club = Club.create!(name: "BSG Osnabrück e.V.", shortname: "BSG Osnabrück", region: @region, cc_id: 3052)
    page(3052, "BSG Osnabrücker Sportclub", "BSG Osnabrücker Sportclub", 3052)

    assert_no_difference -> { Club.count } do
      scrape
    end

    assert_equal club, ClubCcEntry.club_for(@region.id, 3052)
    assert_equal 3052, club.reload.dbu_nr
  end

  test "ohne Listung und cc_id: Treffer über eindeutige DBU-Nr." do
    club = Club.create!(name: "Bühler Snooker- und Billard-Club e.V", shortname: "Bühler SBC", region: @region,
      dbu_nr: 2478)
    page(2478, "BC Acher-Renchtal", "Billard Club Acher-Renchtal 93 e.V.", 2478)

    assert_no_difference -> { Club.count } do
      scrape
    end

    club.reload
    assert_equal "BC Acher-Renchtal", club.shortname
    assert_equal 2478, club.cc_id
  end

  test "mehrdeutige DBU-Nr. wird ignoriert: Synonym-Suche und Neuanlage wie bisher, Nummer nicht doppelt vergeben" do
    a = Club.create!(name: "Deutsche Billard Union e.V.", shortname: "DBU", region: @region, dbu_nr: 3101)
    b = Club.create!(name: "1. Snooker-Club Mayen-Koblenz", shortname: "1. SC Mayen-Koblenz", region: @region,
      dbu_nr: 3101)
    page(8888, "BC Fremd", "Billard-Club Fremd e.V.", 3101)

    assert_difference -> { Club.count }, 1 do
      scrape
    end

    neu = ClubCcEntry.club_for(@region.id, 8888)
    assert_not_includes [a, b], neu
    assert_nil neu.dbu_nr, "eine schon vergebene DBU-Nr. wird nicht ein weiteres Mal gesetzt"
  end

  test "DBU-Nr. eines anderen Vereins wird nicht übernommen" do
    Club.create!(name: "Anderer Verein", shortname: "Anderer", region: @region, dbu_nr: 4005)
    club = Club.create!(name: "BV Bollendorf e.V.", shortname: "BV Bollendorf", region: @region, cc_id: 3147)
    page(3147, "BV Bollendorf", "Billard Verein Bollendorf e.V.", 4005)

    scrape

    assert_nil club.reload.dbu_nr
  end

  test "ohne jede Kennung: Synonym-Treffer wie bisher" do
    club = Club.create!(name: "Billard-Club Alt e.V.", shortname: "BC Alt", region: @region,
      synonyms: "Billard-Club Alt e.V.\nBC Alt")
    page(5555, "BC Alt", "Billard-Club Alt e.V.", 0)

    assert_no_difference -> { Club.count } do
      scrape
    end

    assert_equal club, ClubCcEntry.club_for(@region.id, 5555)
  end
end
