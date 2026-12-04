# frozen_string_literal: true

require "test_helper"

# Plan 56-09 (Variante A): Seeding-State aus den CC-Quellen.
#   participated = in der Rangliste ODER mit Spielen im Turnier
#   seeded       = in der Teilnehmerliste (auch Nachmeldung ohne Meldeliste)
#   registered   = nur Meldeliste
# no_show setzt der Scraper nie — „nicht erschienen" kann man von außen nicht sicher wissen.
class Tournament::PublicCcScraperSeedingStateTest < ActiveSupport::TestCase
  fixtures :all

  def scraper
    tournament = Tournament.new(title: "T", season: seasons(:current), organizer: regions(:nbv), date: 1.day.ago)
    Tournament::PublicCcScraper.new(tournament: tournament)
  end

  def state_for(player_id, participants: [], participated: [])
    scraper.send(:seeding_target_state, player_id, participants.to_set, participated.to_set)
  end

  # --- AC-1: Zuordnung ---

  test "nur Meldeliste: registered" do
    assert_equal "registered", state_for(1, participants: [2], participated: [3])
  end

  test "Teilnehmerliste: seeded — auch als Nachmeldung ohne Meldeliste-Eintrag" do
    assert_equal "seeded", state_for(1, participants: [1])
  end

  test "Rangliste oder Spiele: participated, auch ohne Teilnehmerliste (Rangliste kommt oft später)" do
    assert_equal "participated", state_for(1, participants: [1], participated: [1])
    assert_equal "participated", state_for(1, participated: [1])
  end

  test "nie no_show — auch nach dem Turnier ohne Teilnehmerliste-Eintrag" do
    states = [[], [1]].product([[], [1]]).map { |pa, pd| state_for(1, participants: pa, participated: pd) }
    assert_not_includes states, "no_show"
  end

  # --- AC-2/AC-1: Anwendung auf die Seedings eines Turniers ---

  test "apply_seeding_states! setzt einmal je Seeding und ordnet bestehende no_show neu zu" do
    tournament = tournaments(:local)
    tournament.seedings.destroy_all
    p_reg, p_seed, p_game, p_rank = Player.limit(4).to_a
    s_reg = Seeding.create!(tournament: tournament, player: p_reg, position: 1, state: "no_show")
    s_seed = Seeding.create!(tournament: tournament, player: p_seed, position: 2)
    s_game = Seeding.create!(tournament: tournament, player: p_game, position: 3, state: "no_show")
    s_rank = Seeding.create!(tournament: tournament, player: p_rank, position: 4)
    game = Game.create!(tournament: tournament, gname: "g1")
    GameParticipation.create!(game: game, player: p_game, role: "playera")

    s = Tournament::PublicCcScraper.new(tournament: tournament)
    s.send(:apply_seeding_states!, [p_seed.id, p_game.id], [p_rank.id])

    assert_equal %w[registered seeded participated participated],
      [s_reg, s_seed, s_game, s_rank].map { |x| x.reload.state }

    # Zweiter Lauf: keine Änderung
    assert_no_changes -> { [s_reg, s_seed, s_game, s_rank].map { |x| x.reload.updated_at } } do
      s.send(:apply_seeding_states!, [p_seed.id, p_game.id], [p_rank.id])
    end
  end
end
