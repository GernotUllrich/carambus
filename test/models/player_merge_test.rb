# frozen_string_literal: true

require "test_helper"

# Plan 56-11 Task 1: Player.merge_players haengt alle Verweise der Kopie auf den Master um —
# ohne Kollisionen und ohne fremde Team-Partner zu verbiegen.
class PlayerMergeTest < ActiveSupport::TestCase
  fixtures :all

  def new_player(first, last, **attrs)
    Player.create!(firstname: first, lastname: last, **attrs)
  end

  setup do
    @master = new_player("Wilmer", "Rivera Bruno", dbu_nr: 405_883)
    @copy = new_player("Wilmer Rivera", "Bruno", ba_id: 999_000_000 + 9_100_001)
    @tournament = tournaments(:local)
  end

  test "Team ohne fl-Schluessel: nur der Kopie-Eintrag wird umgesetzt, der Partner bleibt" do
    partner = new_player("Max", "Partner", ba_id: 9_100_002)
    team = Team.create!(data: {"players" => [
      {"firstname" => "Wilmer Rivera", "lastname" => "Bruno", "ba_id" => @copy.ba_id, "player_id" => @copy.id},
      {"firstname" => "Max", "lastname" => "Partner", "ba_id" => partner.ba_id, "player_id" => partner.id}
    ]})
    # Ein Team, das den Master-Namen im Text traegt, aber keine Kopie enthaelt, darf nicht angefasst werden
    other = Team.create!(data: {"players" => [
      {"firstname" => "Wilmer", "lastname" => "Rivera Bruno", "ba_id" => 1, "player_id" => 1},
      {"firstname" => "Max", "lastname" => "Partner", "ba_id" => partner.ba_id, "player_id" => partner.id}
    ]})
    other_before = other.reload.data

    Player.merge_players(@master, [@copy])

    ids = team.reload.data["players"].map { |h| h["player_id"] }
    assert_includes ids, @master.id
    assert_includes ids, partner.id
    assert_not_includes ids, @copy.id
    assert_equal other_before, other.reload.data
  end

  test "Seeding beider im selben Turnier: es bleibt eines, das mit dem hoeheren State" do
    s_master = Seeding.create!(tournament: @tournament, player: @master, position: 1, state: "registered")
    s_copy = Seeding.create!(tournament: @tournament, player: @copy, position: 2, state: "participated")

    Player.merge_players(@master, [@copy])

    seedings = Seeding.where(tournament_id: @tournament.id, tournament_type: "Tournament", player_id: @master.id)
    assert_equal 1, seedings.count
    assert_equal s_copy.id, seedings.first.id
    assert_equal "participated", seedings.first.state
    assert_not Seeding.exists?(s_master.id)
  end

  test "Seeding-Gleichstand: das des Masters bleibt" do
    s_master = Seeding.create!(tournament: @tournament, player: @master, position: 1, state: "seeded")
    Seeding.create!(tournament: @tournament, player: @copy, position: 2, state: "seeded")

    Player.merge_players(@master, [@copy])

    assert_equal [s_master.id], Seeding.where(tournament_id: @tournament.id, player_id: @master.id).pluck(:id)
  end

  test "GameParticipation beider im selben Spiel und gleicher Rolle wirft nicht" do
    game = Game.create!(tournament: @tournament, gname: "g1")
    GameParticipation.create!(game: game, player: @master, role: "playera")
    GameParticipation.create!(game: game, player: @copy, role: "playera")
    other_game = Game.create!(tournament: @tournament, gname: "g2")
    gp_moved = GameParticipation.create!(game: other_game, player: @copy, role: "playerb")

    assert_nothing_raised { Player.merge_players(@master, [@copy]) }
    assert_equal 1, GameParticipation.where(game: game, player_id: @master.id).count
    assert_equal @master.id, gp_moved.reload.player_id
  end

  test "users.player_id wird umgehaengt, Kopie ist weg" do
    user = users(:player)
    user.update_columns(player_id: @copy.id)

    Player.merge_players(@master, [@copy])

    assert_equal @master.id, user.reload.player_id
    assert_not Player.exists?(@copy.id)
    assert_equal "Rivera Bruno", @master.reload.lastname
  end
end
