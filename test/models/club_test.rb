# frozen_string_literal: true

require "test_helper"

class ClubTest < ActiveSupport::TestCase
  # --- Change-Gate-Content (Phase 23, Roster): Club.roster_content ---
  # Format der Mitgliederliste seit cbmemdet.php (2026-11): Links `memberPage(<Pass-Nr.>)` in article table.silver.

  def players_doc(links_html)
    Nokogiri::HTML(<<~HTML)
      <article><section><table class="silver">
        #{links_html}
      </table></section></article>
    HTML
  end

  def member(pass, name) = "<tr><td><a href='#' onClick='return memberPage(#{pass})' title='#{name}' class='cc_bluelink'>#{name}</a><br>Pass-Nr.: #{pass}</td></tr>"

  test "roster_content extrahiert Spielerzeilen (Name|Pass-Nr.), sortiert" do
    content = Club.roster_content(players_doc(member(77, "Zabel, Anton") + member(42, "Alt, Berta")))
    assert_equal "Alt, Berta|42\nZabel, Anton|77", content
  end

  test "roster_content: neuer Spieler ändert den content (digest kippt → deep)" do
    base = Club.roster_content(players_doc(member(11, "A, X")))
    added = Club.roster_content(players_doc(member(11, "A, X") + member(12, "B, Y")))
    refute_equal base, added
  end

  test "roster_content: entfernter Spieler ändert den content (kein Fehl-Skip bei Roster-Schrumpfung)" do
    full = Club.roster_content(players_doc(member(11, "A, X") + member(12, "B, Y")))
    shrunk = Club.roster_content(players_doc(member(11, "A, X")))
    refute_equal full, shrunk
  end

  test "roster_content: fehlende Liste bzw. nil → leerer String (führt zu stale→deep)" do
    assert_equal "", Club.roster_content(nil)
    assert_equal "", Club.roster_content(Nokogiri::HTML("<aside><table class=\"silver\"><tr><th>x</th></tr></table></aside>"))
  end

  # cc_source_region: aus welcher CC werden Vereinsdaten gezogen? Regionen ohne eigene CC → DBU-CC.
  # Der Grund für den Fix: TBV (migriert, public_cc_url_base leer) wurde bisher nie gescrapt.
  test "cc_source_region: Region mit eigener CC-URL scrapt aus ihrer eigenen CC" do
    region = regions(:nbv)
    region.update_column(:public_cc_url_base, "https://ndbv.de/")
    assert_equal region, Club.new(region: region).cc_source_region
  end

  test "cc_source_region: CC-lose Region ohne CC-URL (z.B. TBV) fällt auf die DBU-CC zurück" do
    region = regions(:nbv) # als CC-lose Region simuliert: URL entfernt
    region.update_column(:public_cc_url_base, nil)
    assert_equal regions(:dbu), Club.new(region: region).cc_source_region
  end

  test "cc_source_region: BBV fällt weiterhin auf die DBU-CC zurück (Verhaltenserhalt)" do
    region = regions(:bbv)
    region.update_column(:public_cc_url_base, "https://billardbayern.de/")
    assert_equal regions(:dbu), Club.new(region: region).cc_source_region,
      "BBV muss trotz eigener URL auf die DBU-CC fallen (hartkodiert erhalten)"
  end

  # --- POST-Budget je Lauf (die CC sperrt die IP nach einigen hundert Anfragen) ---
  class FakeCcClient
    attr_reader :member_calls

    def initialize(members, budget = nil, dbu: {})
      @members = members
      @member_calls = 0
      @budget = budget
      @dbu = dbu # Pass-Nr. → angezeigte DBU-Nr. (Standard: Pass-Nr.)
    end

    def url_for(page, **params) = "https://cc.example/#{page}?#{params.to_query}"
    def club_doc(_cc_id) = Nokogiri::HTML("<aside><table class='silver'><tr><td>Verein</td><td>Budget-Club</td></tr></table></aside>")

    def members_doc(_cc_id)
      rows = @members.map { |pass, name| "<tr><td><a href='#' onClick='return memberPage(#{pass})' title='#{name}' class='cc_bluelink'>#{name}</a></td></tr>" }
      Nokogiri::HTML("<article><section><table class='silver'>#{rows.join}</table></section></article>")
    end

    def member_doc(_cc_id, pass)
      @member_calls += 1
      @budget[:left] -= 1 if @budget # wie ClubCloudPublicClient#post
      Nokogiri::HTML("<aside><table class='silver'></table><table class='silver'><tr><td>DBU-Nr.</td><td>#{@dbu.fetch(pass, pass)}</td></tr></table></aside>")
    end
  end

  def budget_club = Club.create!(id: 50_000_000 + 97_001, name: "Budget-Club", shortname: "BC", region: regions(:nbv))

  test "POST-Budget: Verein mit mehr Mitgliedern als Rest wird ganz übersprungen, Fingerprint bleibt stale" do
    club = budget_club
    budget = {left: 2, deferred: 0}
    client = FakeCcClient.new([[1, "A, X"], [2, "B, Y"], [3, "C, Z"]], budget)

    club.scrape_club(Season.current_season, 1, "https://cc.example/", client: client, player_details: true, post_budget: budget)

    assert_equal 0, client.member_calls
    assert_equal({left: 2, deferred: 1}, budget)
    assert_nil ScrapeFingerprint.find_by(fingerprintable: club), "kein commit → nächster Lauf liest den Verein"
  end

  test "POST-Budget: reicht es, werden alle Mitglieder gelesen und das Budget sinkt" do
    club = budget_club
    budget = {left: 5, deferred: 0}
    client = FakeCcClient.new([[1, "A, X"], [2, "B, Y"]], budget)

    club.scrape_club(Season.current_season, 1, "https://cc.example/", client: client, player_details: true, post_budget: budget)

    assert_equal 2, client.member_calls
    assert_equal({left: 3, deferred: 0}, budget)
  end

  # --- Plan 56-10, Pfad A: Namensaufteilung im Mitglieder-Scrape ---
  # Liste „Nachname, Vorname" teilt „Tazwar, Toki Md" in firstname „Toki Md"; neu angelegt wurde am ERSTEN
  # Leerzeichen („Toki" / „Md Tazwar"). Die Suche mit der Listen-Aufteilung fand ihn danach nicht mehr.

  def scrape_members(club, members, dbu: {})
    club.scrape_club(Season.current_season, 1, "https://cc.example/", client: FakeCcClient.new(members, dbu: dbu),
      player_details: true, force: true)
  end

  test "Mitglieder-Scrape: mehrteiliger Name wird beim Folgelauf wiedergefunden" do
    club = budget_club
    scrape_members(club, [[8645, "Tazwar, Toki Md"]])
    toki = Player.find_by!(fl_name: "Toki Md Tazwar", cc_id: 8645)
    split = [toki.firstname, toki.lastname]

    SeasonParticipation.where(player: toki).delete_all # neue Saison: keine Zugehörigkeit vorhanden
    assert_no_difference -> { Player.where(fl_name: "Toki Md Tazwar").count } do
      scrape_members(club, [[8645, "Tazwar, Toki Md"]])
    end
    assert_equal split, toki.reload.then { [_1.firstname, _1.lastname] }, "bestehende Aufteilung bleibt"
  end

  test "Mitglieder-Scrape: bestehender Spieler mit cc_id der Region wird verwendet, Aufteilung bleibt" do
    club = budget_club
    finja = Player.create!(firstname: "Finja", lastname: "Jolie Sievers", cc_id: 11_458, region: club.region)
    assert_no_difference -> { Player.count } do
      scrape_members(club, [[11_458, "Sievers, Finja Jolie"]])
    end
    assert_equal ["Finja", "Jolie Sievers"], [finja.reload.firstname, finja.lastname]
    assert SeasonParticipation.exists?(player: finja, club: club, season: Season.current_season)
  end

  test "Mitglieder-Scrape: gleiche cc_id in einer anderen Region ist ein anderer Spieler" do
    club = budget_club
    Player.create!(firstname: "Toki", lastname: "Md Tazwar", cc_id: 10_298, dbu_nr: 1, region: regions(:bbv))
    assert_difference -> { Player.count }, 1 do
      scrape_members(club, [[10_298, "Tazwar, Toki Md"]])
    end
  end

  # --- Leeres CC-Feld „DBU-Nr.“: kein "".to_i = 0 (Prod 12/2026: 850 Spieler mit dbu_nr 0) ---

  test "Mitglieder-Scrape: leere DBU-Nr. ⇒ neuer Spieler ohne dbu_nr (nil, nicht 0)" do
    club = budget_club
    scrape_members(club, [[10_378, "Donnerstag, Lio"]], dbu: {10_378 => ""})
    assert_nil Player.find_by!(cc_id: 10_378, fl_name: "Lio Donnerstag").dbu_nr
  end

  test "Mitglieder-Scrape: leere DBU-Nr. löscht eine bekannte Nummer nicht" do
    club = budget_club
    lio = Player.create!(firstname: "Lio", lastname: "Donnerstag", cc_id: 10_378, dbu_nr: 4711, region: club.region)
    scrape_members(club, [[10_378, "Donnerstag, Lio"]], dbu: {10_378 => ""})
    assert_equal 4711, lio.reload.dbu_nr
  end

  test "Mitglieder-Scrape: leere DBU-Nr. findet keinen namensgleichen Spieler ohne Nummer anderswo" do
    club = budget_club
    Player.create!(firstname: "Lio", lastname: "Donnerstag", region: regions(:bbv))
    assert_difference -> { Player.count }, 1 do
      scrape_members(club, [[10_378, "Donnerstag, Lio"]], dbu: {10_378 => ""})
    end
  end
end
