# frozen_string_literal: true

require "test_helper"

# Rollover-Guard (CC-Incident 2026-07-16): ClubCloud liefert bei einer Saison, die der Tenant noch
# nicht im Saison-Selektor anbietet, Daten einer ANDEREN Saison — die Links tragen trotzdem die
# angefragte Saison, der season_name-Filter im Scrape schützt also nicht. Der Guard prüft den
# Saison-Selektor (select name="s" in sb_spielplan.php) und überspringt Region/Saison sonst.
class RegionCcSeasonGuardTest < ActiveSupport::TestCase
  SELECTOR_HTML = <<~HTML
    <html><body><table><tbody><tr class="odd"><td width="100%"><strong>Saison</strong><br>
    <select size="1" name="s" onchange="refreshPage()">
      <option value="2026/2027" selected="">2026/2027</option>
      <option value="2025/2026">2025/2026</option>
      <option value="2024/2025">2024/2025</option>
    </select></td></tr></tbody></table></body></html>
  HTML

  SELECTOR_HTML_OLD = <<~HTML
    <html><body><select size="1" name="s">
      <option value="2025/2026" selected="">2025/2026</option>
      <option value="2024/2025">2024/2025</option>
    </select></body></html>
  HTML

  def build_region(url = "https://cc-guard.example/")
    Region.new(shortname: "XXX", name: "Guard-Test", public_cc_url_base: url)
  end

  test "cc_season_available? true wenn Selektor die Saison enthält" do
    stub_request(:get, "https://cc-guard.example/sb_spielplan.php")
      .to_return(status: 200, body: SELECTOR_HTML)
    region = build_region
    assert region.cc_season_available?(Season.new(name: "2026/2027"))
    assert region.cc_season_available?(Season.new(name: "2025/2026"))
  end

  test "cc_season_available? false wenn Selektor die Saison NICHT enthält (Rollover-Fall)" do
    stub_request(:get, "https://cc-guard.example/sb_spielplan.php")
      .to_return(status: 200, body: SELECTOR_HTML_OLD)
    refute build_region.cc_season_available?(Season.new(name: "2026/2027")),
      "Saison fehlt im Selektor → Region darf nicht gescrapt werden"
  end

  test "fail-closed: HTTP-Fehler, fehlender Selektor oder fehlende CC-URL → false" do
    stub_request(:get, "https://cc-guard.example/sb_spielplan.php").to_timeout
    refute build_region.cc_season_available?(Season.new(name: "2026/2027")), "Timeout muss fail-closed sein"

    stub_request(:get, "https://cc-guard.example/sb_spielplan.php")
      .to_return(status: 200, body: "<html><body>kein Selektor</body></html>")
    refute build_region.cc_season_available?(Season.new(name: "2026/2027")), "ohne Selektor fail-closed"

    refute build_region(nil).cc_season_available?(Season.new(name: "2026/2027")), "ohne CC-URL fail-closed"
  end

  test "HTTP 403 auf sb_spielplan.php: fail-closed, Log nennt den Seitenumbau statt Rollover" do
    stub_request(:get, "https://cc-guard.example/sb_spielplan.php").to_return(status: 403, body: "Forbidden")
    region = build_region
    season = Season.new(name: "2026/2027")

    refute region.cc_season_available?(season)
    assert_match(/HTTP 403 — CC-Seite umgebaut/, region.cc_season_guard_reason(season))
  end

  test "Rollover-Fall (200, Saison fehlt) behält die alte Begründung" do
    stub_request(:get, "https://cc-guard.example/sb_spielplan.php").to_return(status: 200, body: SELECTOR_HTML_OLD)
    region = build_region
    season = Season.new(name: "2026/2027")

    refute region.cc_season_available?(season)
    assert_equal "Saison 2026/2027 nicht im CC-Saison-Selektor (sb_spielplan.php)", region.cc_season_guard_reason(season)
  end

  test "Selektor wird memoisiert (nur ein Fetch je Region-Instanz)" do
    stub = stub_request(:get, "https://cc-guard.example/sb_spielplan.php")
      .to_return(status: 200, body: SELECTOR_HTML)
    region = build_region
    region.cc_season_available?(Season.new(name: "2026/2027"))
    region.cc_season_available?(Season.new(name: "2025/2026"))
    assert_requested stub, times: 1
  end

  test "scrape_leagues_from_cc überspringt Region ohne Saison im Selektor (kein Liga-Fetch)" do
    stub_request(:get, "https://cc-guard.example/sb_spielplan.php")
      .to_return(status: 200, body: SELECTOR_HTML_OLD)
    # NUR die Selektor-URL ist gestubbt — würde weiter gescrapt, schlüge WebMock auf der Liga-URL fehl.
    assert_nothing_raised do
      League.scrape_leagues_from_cc(build_region, Season.new(name: "2026/2027"))
    end
  end

  test "scrape_single_tournament_public überspringt Region ohne Saison im Turnier-Selektor (kein Turnier-Fetch)" do
    # NUR sb_meisterschaft.php gestubbt — fragte der Turnier-Guard noch sb_spielplan.php ab, schlüge WebMock fehl
    # (im rescue des Selektors gefangen → nil); darum zusätzlich assert_not_requested.
    stub = stub_request(:get, "https://cc-guard.example/sb_meisterschaft.php")
      .to_return(status: 200, body: SELECTOR_HTML_OLD)
    region = build_region
    assert_nothing_raised do
      region.scrape_single_tournament_public(Season.new(name: "2026/2027"))
    end
    assert_requested stub, times: 1
    assert_not_requested :get, "https://cc-guard.example/sb_spielplan.php"
    assert_match(/nicht im CC-Saison-Selektor \(sb_meisterschaft\.php\)/,
      region.cc_season_guard_reason(Season.new(name: "2026/2027"), page: "sb_meisterschaft.php"))
  end

  # Realer Zustand vom 29.11.2026 (DBU/BVBW): Liga-Seite gesperrt, Turnier-Seite intakt.
  test "Liga-Seite 403, Turnier-Seite 200: Turnier-Scrape läuft, Liga-Scrape wechselt auf den POST-Weg" do
    stub_request(:get, "https://cc-guard.example/sb_spielplan.php").to_return(status: 403, body: "Forbidden")
    stub_request(:get, "https://cc-guard.example/sb_meisterschaft.php").to_return(status: 200, body: SELECTOR_HTML)
    list = stub_request(:get, "https://cc-guard.example/sb_meisterschaft.php?eps=100000&s=2026/2027")
      .to_return(status: 200, body: "<html><body><table></table></body></html>")
    region = build_region
    season = Season.new(name: "2026/2027")

    region.scrape_single_tournament_public(season)
    assert_requested list, at_least_times: 1

    # Liga: 403 ⇒ neuer Weg (POST tmpla.php). Unlesbare Übersicht ⇒ Region übersprungen, kein Fehler nach oben,
    # kein GET auf alte Liga-Seiten.
    tm = stub_request(:post, "https://cc-guard.example/tmpla.php").to_return(status: 200, body: "Forbidden")
    assert_nothing_raised { League.scrape_leagues_from_cc(region, season) }
    assert_requested tm, times: 1
    assert_not_requested :get, %r{cc-guard\.example/sb_spielplan\.php\?}
    refute region.cc_season_available?(season)
    assert_match(/sb_spielplan\.php liefert HTTP 403/, region.cc_season_guard_reason(season))
  end

  test "Turnier-Seite 403: fail-closed, Begründung nennt sb_meisterschaft.php und den Code" do
    stub_request(:get, "https://cc-guard.example/sb_meisterschaft.php").to_return(status: 403, body: "Forbidden")
    region = build_region
    season = Season.new(name: "2026/2027")

    refute region.cc_season_available?(season, page: "sb_meisterschaft.php")
    reason = region.cc_season_guard_reason(season, page: "sb_meisterschaft.php")
    assert_match(/sb_meisterschaft\.php liefert HTTP 403/, reason)
    refute_match(/tm\*\.php/, reason, "Liga-Hinweis gehört nicht zur Turnier-Seite")
  end

  test "Selektor wird je Seite memoisiert (je Seite ein Fetch)" do
    spiel = stub_request(:get, "https://cc-guard.example/sb_spielplan.php").to_return(status: 200, body: SELECTOR_HTML)
    meister = stub_request(:get, "https://cc-guard.example/sb_meisterschaft.php").to_return(status: 200, body: SELECTOR_HTML_OLD)
    region = build_region
    neu = Season.new(name: "2026/2027")

    2.times do
      assert region.cc_season_available?(neu)
      refute region.cc_season_available?(neu, page: "sb_meisterschaft.php")
    end
    assert_requested spiel, times: 1
    assert_requested meister, times: 1
  end
end
