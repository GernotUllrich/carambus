# frozen_string_literal: true

require "test_helper"

# CC-Prüftool (Phase 58) – Oberfläche: Lauf anlegen, nächste Seite anbieten, Seite einfügen ⇒ Befunde, Auswahl,
# Trockenlauf-Bericht. Ablage in einem Temp-Verzeichnis. Die Seite darf die CC nie ansprechen (kein Link/Formular).
class Dev::CcProbesControllerTest < ActionDispatch::IntegrationTest
  DIR = Rails.root.join("test/fixtures/html/cc_tm")

  setup do
    @root = Dir.mktmpdir
    @store = CcProbe::ObservationStore.new(root: @root)
    @region = Region.create!(id: 50_088_600, name: "NBV Probe UI", shortname: "NBVUI", cc_id: 20, public_cc_url_base: "https://ndbv.de/")
    Season.find_by(name: "2026/2027") || Season.create!(id: 50_088_601, name: "2026/2027")
  end

  teardown { FileUtils.remove_entry(@root) }

  def with_store(&) = CcProbe::ObservationStore.stub(:new, @store, &)

  def start_run
    with_store { post dev_cc_probe_path, params: {do: "start", flow: "league", region_id: @region.id} }
    Rack::Utils.parse_query(URI(response.location).query)["run"]
  end

  def assert_no_cc_target
    assert_select "a[href*='ndbv.de']", 0
    assert_select "form[action*='ndbv.de']", 0
  end

  test "Start ⇒ Lauf; Seite nennt die erste benötigte Seite, ohne Link/Formular zur CC" do
    run = start_run
    with_store { get dev_cc_probe_path(run: run) }

    assert_response :success
    assert_select "pre", text: /POST https:\/\/ndbv\.de\/tmpla\.php/
    assert_match "Ligen", response.body
    assert_select "details[open] summary", text: /Anleitung/
    assert_match "Log beibehalten", response.body
    assert_no_cc_target
  end

  test "Übersicht einfügen ⇒ Request-/Response-Befunde, Parser-Befund, Liga-Auswahl; Cookie nicht gespeichert" do
    run = start_run
    curl = "curl 'https://ndbv.de/tmpla.php' -X POST -H 'Content-Type: application/x-www-form-urlencoded' -b 'PHPSESSID=geheim'"
    with_store do
      post dev_cc_probe_path, params: {do: "paste", run: run, curl: curl,
                                       response_headers: "HTTP/1.1 200 OK\nContent-Type: text/html\nSet-Cookie: x=geheim",
                                       body: File.read(DIR.join("tmpla_overview_nbv.html"))}
      follow_redirect!
    end

    assert_response :success
    assert_select "h3", text: "Liga-Übersicht"
    assert_match "✓ gelesen", response.body
    assert_match "erste Beobachtung dieser Seite", response.body
    assert_select "select[name=league] option[value='357']"

    with_store do
      post dev_cc_probe_path, params: {do: "select", run: run, league: "357"}
      follow_redirect!
    end
    assert_select "pre", text: /p=20\|0\|2026\/2027\|357/
    assert_select "details:not([open]) summary", text: /Anleitung/ # nach der ersten Seite zugeklappt
    assert_no_cc_target
    refute_match(/geheim/, Dir.glob("#{@root}/**/*").select { |f| File.file?(f) }.map { |f| File.read(f) }.join)
  end

  test "Liga gewählt und eingefügt ⇒ Trockenlauf-Bericht, zweite Beobachtung ohne Änderung" do
    run = start_run
    overview = File.read(DIR.join("tmpla_overview_nbv.html"))
    with_store do
      post dev_cc_probe_path, params: {do: "paste", run: run, body: overview}
      post dev_cc_probe_path, params: {do: "select", run: run, league: "357"}
      post dev_cc_probe_path, params: {do: "paste", run: run, body: File.read(DIR.join("tmpla_league_nbv_357.html"))}
      follow_redirect!
    end

    assert_select "h2", text: "Was würde sich in Carambus ändern?"
    assert_match "Datenbank nach dem Lauf unverändert", response.body
    assert_match "League", response.body

    second = start_run
    with_store do
      post dev_cc_probe_path, params: {do: "paste", run: second, body: overview}
      follow_redirect!
    end
    assert_match "keine Änderung", response.body
  end

  test "außerhalb von development/test ⇒ 404" do
    Rails.env.stub(:local?, false) { get dev_cc_probe_path }

    assert_response :not_found
  end
end
