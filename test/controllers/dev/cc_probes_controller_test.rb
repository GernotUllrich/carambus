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

  # --- Plan 58-02: Ablauf Turnier (Dokument-GET) ---

  def tournament_run
    rcc = RegionCc.find_or_initialize_by(context: "nbvui")
    rcc.update!(cc_id: 30, region_id: @region.id)
    season = Season.current_season
    t = Tournament.create!(id: 50_088_610, title: "UI-Pokal", season: season, organizer: @region, organizer_type: "Region",
      discipline: Discipline.first, state: "registration")
    TournamentCc.create!(tournament: t, name: t.title, cc_id: 870, context: "nbvui", season: season.name)
    with_store { post dev_cc_probe_path, params: {do: "start", flow: "tournament", region_id: @region.id} }
    run = Rack::Utils.parse_query(URI(response.location).query)["run"]
    [run, t, "https://ndbv.de/sb_%s.php?p=30--#{season.name}-870----1-100000-"]
  end

  test "Turnier: Auswahl ⇒ Detailseite als GET ohne Content-Type, GET-Anleitung, kein Link zur CC" do
    run, t, url = tournament_run
    with_store do
      post dev_cc_probe_path, params: {do: "select", run: run, tournament: t.id.to_s}
      get dev_cc_probe_path(run: run)
    end

    assert_response :success
    assert_select "select[name=tournament] option[value='#{t.id}']", text: /UI-Pokal/
    assert_select "pre", text: "GET #{format(url, "meisterschaft")}"
    assert_match(/„Doc“ \/ „Dokument“/, response.body)
    assert_no_cc_target
  end

  test "Turnier: Detailseite mit GET-cURL einfügen ⇒ Parameter p ✓, nächste Seite Meldeliste" do
    run, t, url = tournament_run
    detail = "<html><body><aside><table class='silver'><tr><td>Turnier</td><td>UI-Pokal</td></tr></table></aside></body></html>"
    encoded = format(url, "meisterschaft").sub(%r{(\d{4})/(\d{4})}, '\1%2F\2') # Browser kodiert die Saison
    assert_match(/%2F/, encoded)
    curl = "curl '#{encoded}' -H 'accept: text/html'"
    with_store do
      post dev_cc_probe_path, params: {do: "select", run: run, tournament: t.id.to_s}
      post dev_cc_probe_path, params: {do: "paste", run: run, curl: curl, body: detail}
      get dev_cc_probe_path(run: run)
    end

    assert_select "h3", text: "Details"
    assert_select "tr", text: /✓\s*Parameter p/
    assert_select "tr", text: /✗/, count: 0
    assert_select "pre", text: "GET #{format(url, "meldeliste")}"
    assert_no_cc_target
  end
end
