# frozen_string_literal: true

require "test_helper"

# Plan 56-06: Paar-Einträge ("Nachname / Nachname") werden über die Meldeliste zu Teams aufgelöst.
# Team < Player (STI) — Paare sind modellierbar.
class Tournament::PublicCcScraperDoublesTest < ActiveSupport::TestCase
  fixtures :all

  # Meldeliste DBU 656 "8-Ball Mixed Pokal" (2026-12-03), wie der Meldelisten-Parser sie zerlegt
  # (Nachname = letztes Wort).
  REGISTRATION = ["Ivonne Barkhofen", "Lea Marie Bockstegers", "Michael Bockstegers", "Sascha Bork",
    "Bülent Bülbül", "Aleyna De Castro Manhas", "Zlatko Dulic", "Hendrik Franke", "Andreas Graff",
    "Hayley Greilich", "Sabrina Hammer", "Christian Ilgautz", "Giuseppe Ingrasci", "Czarina Inocencio",
    "Nicole Karasch", "Michael Kasper", "Tatjana Kasper", "Daniela Kneesch", "Manuela Mannhaupt",
    "Natascha Marczok", "Gerald Müller", "Shanice Nossek", "Sven Pauritsch", "Pascal Reimann",
    "Julia Schmitz", "Katharina Seiler", "Hans Joachim Selzer", "Chantal Stadler", "Dennis Stadler",
    "Natali Stürtzer", "Fabienne Szymanek", "Michael Voglhuber", "Andre Wansner", "Haojing Zhang"].freeze

  setup do
    @tournament = Tournament.create!(
      id: 50_300_950, title: "8-Ball Mixed Pokal", season: seasons(:current),
      organizer: regions(:nbv), discipline: disciplines(:carom_3band), state: "registration"
    )
    @scraper = Tournament::PublicCcScraper.new(tournament: @tournament)
    @players = REGISTRATION.each_with_index.map do |full, i|
      i_last = full.rindex(" ")
      Player.create!(id: 50_301_000 + i, firstname: full[0...i_last], lastname: full[i_last + 1..])
    end
    @pairs = Tournament::PublicCcScraper.participant_entries(
      Nokogiri::HTML(File.read(Rails.root.join("test/fixtures/html/cc_sb/sb_meisterschaft_detail_dbu_656.html")))
    )
  end

  def player(full)
    @players.find { |p| "#{p.firstname} #{p.lastname}" == full }
  end

  # Zustand wie im Scraper nach der Meldeliste: player_list, registration_player_ids
  def run_pairs
    player_list = @players.each_with_index.to_h { |p, i| [p.fl_name, [p, nil, i]] }
    pool = player_list.values.map { |pl, cl, _| [pl, cl] }
    reg_ids = @players.map(&:id)
    part_ids = []
    @scraper.send(:apply_pairs!, @pairs, pool, player_list, reg_ids, part_ids)
    [player_list, part_ids]
  end

  def team_player_ids(team)
    team.data["players"].map { |h| h["player_id"] || h[:player_id] }.sort
  end

  test "alle 17 Paare werden zu Teams, Einzelspieler werden nicht gesetzt" do
    player_list, part_ids = run_pairs
    assert_equal 17, player_list.size
    assert(player_list.values.all? { |pl, _, _| pl.is_a?(Team) })
    assert_equal 17, part_ids.uniq.size
    team = player_list["Barkhofen Wansner"][0]
    assert_equal [player("Ivonne Barkhofen").id, player("Andre Wansner").id].sort, team_player_ids(team)
  end

  test "gleichnamige Paare und mehrteilige Nachnamen" do
    player_list, = run_pairs
    assert_equal [player("Chantal Stadler").id, player("Dennis Stadler").id].sort,
      team_player_ids(player_list["Stadler Stadler"][0])
    assert_equal [player("Bülent Bülbül").id, player("Aleyna De Castro Manhas").id].sort,
      team_player_ids(player_list["Bülbül De Castro Manhas"][0])
  end

  test "vorhandenes Team wird wiederverwendet, auch in umgekehrter Reihenfolge" do
    existing = Player.team_from_players([player("Andre Wansner"), player("Ivonne Barkhofen")])
    player_list, = run_pairs
    assert_equal existing.id, player_list["Barkhofen Wansner"][0].id
  end

  test "zweiter Lauf legt kein weiteres Team an" do
    run_pairs
    assert_no_difference -> { Team.count } do
      run_pairs
    end
  end

  test "nicht eindeutig auflösbares Paar: übersprungen, kein Player angelegt" do
    @players.reject! { |p| p.lastname == "Wansner" }
    Player.create!(id: 50_301_900, firstname: "Erika", lastname: "Kasper")
    @players << Player.find(50_301_900)
    player_list = nil
    assert_difference -> { Team.count }, 15 do
      assert_no_difference -> { Player.where.not(type: "Team").count } do
        player_list, = run_pairs
      end
    end
    assert_nil player_list["Barkhofen Wansner"], "Partner fehlt in der Meldeliste"
    assert_nil player_list["Kasper Kasper"], "drei Kasper ohne Vereinsangabe sind nicht eindeutig"
  end

  test "Verein entscheidet bei mehr Kandidaten als nötig" do
    club = clubs(:bcw)
    pool = [[player("Michael Kasper"), club], [player("Tatjana Kasper"), club],
      [Player.create!(id: 50_301_901, firstname: "Erika", lastname: "Kasper"), nil]]
    assert_equal [player("Michael Kasper"), player("Tatjana Kasper")],
      @scraper.send(:resolve_pair, %w[Kasper Kasper], club.shortname, pool)
  end
end
