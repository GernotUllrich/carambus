# frozen_string_literal: true

require "test_helper"

# Plan 56-13 Task 2: Team-Dubletten (gleiche Spielermenge) → aeltestes Team; Platzhalter bleiben; Phantome nur ohne Verweise.
class Player::TeamDuplicateMergerTest < ActiveSupport::TestCase
  fixtures :all

  def pl(first, last, **attrs)
    Player.create!(firstname: first, lastname: last, **attrs)
  end

  def team(*players, cc: nil)
    Team.create!(data: {"players" => players.map { |p| {"player_id" => p.id, "cc_id" => cc} }})
  end

  def merge_for(merger, master) = merger.merges.find { |m| m[:master_id] == master.id }

  setup do
    @a = pl("Ivonne", "Barkhofen")
    @b = pl("Andre", "Wansner")
  end

  test "Reihenfolge- und cc_id-Varianten bilden eine Gruppe, Master ist das aelteste Team" do
    master = team(@a, @b, cc: 1)
    copy1 = team(@b, @a, cc: 2)
    copy2 = team(@a, @b, cc: 3)
    m = merge_for(Player::TeamDuplicateMerger.new.call, master)
    assert_equal [copy1.id, copy2.id], m[:copy_ids]
    assert Team.exists?(copy1.id), "Trockenlauf schreibt nichts"
  end

  test "Platzhalter-Teams (ein Spieler doppelt) und Teilmengen bleiben getrennt" do
    blank = pl("", "")
    p1 = team(blank, blank)
    team(blank, blank)
    c = pl("Carl", "Dritter")
    d = pl("Dora", "Vierte")
    pair = team(@a, @b)
    four = team(@a, @b, c, d)
    merger = Player::TeamDuplicateMerger.new.call
    assert_nil merge_for(merger, p1)
    assert_nil merge_for(merger, pair)
    assert_nil merge_for(merger, four)
  end

  test "ARMED: Partien und Seedings landen am Master, Kopie geloescht, zweiter Lauf leer" do
    master = team(@a, @b)
    copy = team(@b, @a)
    party = Party.first
    pg = PartyGame.create!(party: party, seqno: 991, player_a_id: copy.id)
    pg2 = PartyGame.create!(party: party, seqno: 992, player_b_id: copy.id)
    tournament = Tournament.first
    seeding = Seeding.create!(player_id: copy.id, tournament: tournament, state: "participated")
    merger = Player::TeamDuplicateMerger.new(armed: true).call
    assert_equal({copy.id => master.id}, merger.mapping.slice(copy.id))
    assert_not Team.exists?(copy.id)
    assert_equal master.id, pg.reload.player_a_id
    assert_equal master.id, pg2.reload.player_b_id
    assert_equal master.id, seeding.reload.player_id
    assert_nil merge_for(Player::TeamDuplicateMerger.new.call, master)
  end

  test "Phantom ohne Verweise wird samt SeasonParticipation geloescht, mit Seeding blockiert" do
    phantom = pl("Wansner", "Barkhofen", ba_id: 999_090_722)
    sp = SeasonParticipation.create!(player_id: phantom.id, club: Club.first, season: Season.first)
    busy = pl("Stadler", "Stadler", ba_id: 999_090_737)
    Seeding.create!(player_id: busy.id, tournament: Tournament.first, state: "registered")
    real = pl("Echter", "Spieler", ba_id: 121_731)

    dry = Player::PhantomPurger.new([phantom.id, busy.id, real.id, 1]).call
    assert_equal [phantom.id], dry.deleted
    assert_equal ["seedings"], dry.blocked[busy.id]
    assert_includes dry.blocked[real.id], "echte ba_id"
    assert_equal [1], dry.missing
    assert Player.exists?(phantom.id)

    Player::PhantomPurger.new([phantom.id], armed: true).call
    assert_not Player.exists?(phantom.id)
    assert_not SeasonParticipation.exists?(sp.id)
    assert_equal [phantom.id], Player::PhantomPurger.new([phantom.id]).call.missing
  end

  test "Phantom in einem Team wird blockiert" do
    phantom = pl("Nossek", "Bork", ba_id: 999_090_724)
    team(phantom, @a)
    assert_equal ["team"], Player::PhantomPurger.new([phantom.id]).call.blocked[phantom.id]
  end
end
