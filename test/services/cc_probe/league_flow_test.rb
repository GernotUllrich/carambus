# frozen_string_literal: true

require "test_helper"

# Ablauf Liga des CC-Prüftools mit echten NBV-Seiten (test/fixtures/html/cc_tm): der Scraper fragt Seite für Seite,
# der Test „holt" sie; Trockenlauf über den echten Schreibweg, danach ist die DB unverändert. Nie Netz.
class CcProbe::LeagueFlowTest < ActiveSupport::TestCase
  DIR = Rails.root.join("test/fixtures/html/cc_tm")
  URL = "https://ndbv.de/tmpla.php"
  P = League::ClubCloudTmParser

  setup do
    @region = Region.create!(id: 50_088_500, name: "NBV Probe", shortname: "NBVPR", cc_id: 20, public_cc_url_base: "https://ndbv.de/")
    @season = Season.find_by(name: "2026/2027") || Season.create!(id: 50_088_501, name: "2026/2027")
    @pages = {}
    paste("tmpla_overview_nbv.html", {})
  end

  def paste(file, form, status: 200)
    expected = CcProbe::ExpectedRequest.new(method: "POST", url: URL, form: form)
    @pages[expected.key] = {"status" => status, "body" => file.end_with?(".html") ? File.read(DIR.join(file)) : file}
  end

  def run_flow(**selection)
    without_network { CcProbe::LeagueFlow.new(region: @region, pages: @pages, season: @season, **selection).run }
  end

  def without_network(&)
    boom = ->(*) { flunk "Netzzugriff im Prüftool" }
    Net::HTTP.stub(:new, boom) { Net::HTTP.stub(:start, boom, &) }
  end

  test "ohne eingefügte Übersicht: erwartet leeren POST auf tmpla.php mit Hinweis" do
    @pages.clear
    result = run_flow

    assert_equal URL, result.need.expected.url
    assert_equal({}, result.need.expected.form)
    assert_match(/Ligen/, result.need.hint)
    assert_empty result.steps
  end

  test "Übersicht gelesen ⇒ Ligen zur Auswahl, kein Trockenlauf" do
    result = run_flow

    assert_nil result.need
    assert_equal ["Liga-Übersicht"], result.steps.map(&:titel)
    assert_equal 16, result.steps.first.summary["ligen"].size
    assert_equal :league, result.choice_param
    assert_includes result.choices.map(&:wert), "357"
    assert_nil result.dry_run
  end

  test "gewählte Liga fehlt ⇒ erwarteter Request trägt das p aus der Übersicht" do
    result = run_flow(league: "357")

    assert_equal({"p" => "20|0|2026/2027|357"}, result.need.expected.form)
    assert_match(/Oberliga - Pool/, result.need.hint)
  end

  test "komplette Liga: Parser-Befund + Trockenlauf über den echten Schreibweg, DB danach gleich" do
    paste("tmpla_league_nbv_357.html", {"p" => "20|0|2026/2027|357"})
    leagues_before = League.count

    result = run_flow(league: "357")

    assert_nil result.need
    liga = result.steps.last
    assert_equal 8, liga.summary["teams"].size
    assert_equal 56, liga.summary["partien"].size
    dry = result.dry_run
    assert_equal :deep, dry[:result]
    assert_includes dry[:changes].map { |c| [c.model, c.event] }, ["League", "create"]
    assert CcProbe::DryRun.unchanged?(dry)
    assert_equal leagues_before, League.count
  end

  test "Staffel-Liga: zweiter Reiter wird angefragt, danach beide Staffeln im Trockenlauf" do
    paste("tmpla_league_nbv_362.html", {"p" => "20|0|2026/2027|362"})
    first = run_flow(league: "362")
    assert_equal({"p" => "20|0|2026/2027|362|13"}, first.need.expected.form)
    assert_match(/Reiter „B“/, first.need.hint)

    paste("tmpla_league_nbv_362_13.html", {"p" => "20|0|2026/2027|362|13"})
    result = run_flow(league: "362")

    assert_nil result.need
    assert_equal ["Liga-Übersicht", "Liga Kreisklasse - Pool", "Staffel B"], result.steps.map(&:titel)
    created = result.dry_run[:changes].select { |c| c.model == "League" && c.event == "create" }
    assert_equal 2, created.size
  end

  test "Fehlerseite ⇒ Schritt mit Fehler statt Trockenlauf" do
    paste("Forbidden", {"p" => "20|0|2026/2027|357"}, status: 403)
    result = run_flow(league: "357")

    assert_nil result.need
    assert_match(/HTTP 403/, result.steps.last.fehler)
    assert_nil result.dry_run
  end

  test "Rollover: Übersicht mit anderer aktueller Saison ⇒ Hinweis, keine Auswahl" do
    result = without_network do
      CcProbe::LeagueFlow.new(region: @region, pages: @pages, season: Season.new(name: "2027/2028")).run
    end

    assert_match(/Rollover-Guard/, result.hinweise.first)
    assert_empty result.choices
  end

  test "Ladehülle als Liga-Seite ⇒ Parser-Fehler benennt die Ladehülle" do
    paste(CcProbe::ResponseCheckShellTest::SHELL, {"p" => "20|0|2026/2027|357"})
    result = run_flow(league: "357")

    assert_match(/Ladehülle statt Seite/, result.steps.last.fehler)
  end
end
