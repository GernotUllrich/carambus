# frozen_string_literal: true

require "test_helper"

# Plan 56-13 Task 1: ein Team wird ueber die MENGE seiner player_ids gefunden — Reihenfolge, cc_id, ba_id und
# Schreibweise der Spieler duerfen keine Dublette erzeugen (Prod: 554 Gruppen, z. B. Wansner cc_id 13381 ↔ 12078).
class PlayerTeamLookupTest < ActiveSupport::TestCase
  def pl(first, last, **attrs)
    Player.create!(firstname: first, lastname: last, **attrs)
  end

  setup do
    @a = pl("Ivonne", "Barkhofen", cc_id: 10061)
    @b = pl("Andre", "Wansner", cc_id: 13381, ba_id: 249_200)
  end

  test "umgekehrte Reihenfolge findet dasselbe Team" do
    team = Player.team_from_players([@a, @b])
    assert_no_difference("Team.count") { assert_equal team, Player.team_from_players([@b, @a]) }
  end

  test "geaenderte cc_id, ba_id und Schreibweise eines Spielers finden dasselbe Team" do
    team = Player.team_from_players([@a, @b])
    @b.update!(cc_id: 12078, firstname: "André")
    assert_no_difference("Team.count") { assert_equal team, Player.team_from_players([@a, @b]) }
  end

  test "bei vorhandenen Dubletten gewinnt das aelteste Team" do
    old = Team.create!(data: {"players" => [{"player_id" => @b.id, "cc_id" => 1}, {"player_id" => @a.id}]})
    Team.create!(data: {"players" => [{"player_id" => @a.id}, {"player_id" => @b.id, "cc_id" => 2}]})
    assert_equal old, Player.find_team([@a, @b])
    assert_equal old, Player.team_from_players([@a, @b])
  end

  test "Teil- und Obermengen werden nicht getroffen" do
    c = pl("Carl", "Dritter")
    d = pl("Dora", "Vierte")
    four = Team.create!(data: {"players" => [@a, @b, c, d].map { |p| {"player_id" => p.id} }})
    single = Team.create!(data: {"players" => [{"player_id" => @a.id}, {"player_id" => @a.id}]})
    pair = Player.team_from_players([@a, @b])
    assert_not_includes [four, single], pair
    assert_equal four, Player.find_team([d, c, @b, @a])
  end

  test "ein Spieler doppelt (Platzhalter) trifft nur das Platzhalter-Team" do
    blank = pl("", "")
    placeholder = Team.create!(data: {"players" => [{"player_id" => blank.id}, {"player_id" => blank.id}]})
    Team.create!(data: {"players" => [{"player_id" => blank.id}, {"player_id" => @a.id}]})
    assert_equal placeholder, Player.find_team([blank, blank])
  end

  test "Einzelspieler und leere Liste unveraendert, unbekanntes Paar wird angelegt" do
    assert_equal @a, Player.team_from_players([@a])
    assert_nil Player.team_from_players([])
    assert_difference("Team.count", 1) { Player.team_from_players([@a, @b]) }
    assert_nil Player.find_team([@a, pl("Neu", "Partner")])
  end

  test "team_for im Turnier-Scraper nutzt dieselbe Suche" do
    team = Team.create!(data: {"players" => [{"player_id" => @b.id, "cc_id" => 99}, {"player_id" => @a.id}]})
    scraper = Tournament::PublicCcScraper.allocate
    assert_no_difference("Team.count") { assert_equal team, scraper.send(:team_for, @a, @b) }
  end
end
