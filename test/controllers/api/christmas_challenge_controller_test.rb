# frozen_string_literal: true

require "test_helper"

# Weihnachts-Challenge: Spielerliste, Anstoß anmelden, Stand fortschreiben, Bestenlisten und
# Gesamtwertung.
class Api::ChristmasChallengeControllerTest < ActionDispatch::IntegrationTest
  setup do
    @anna = players(:jaspers)
    @bodo = players(:cho)
  end

  def start(player, discipline = "dreiband", table_size = "match")
    post api_christmas_challenge_index_path,
      params: {player_id: player.id, discipline: discipline, table_size: table_size}, as: :json
  end

  test "Spielerliste wie auf der Detailseite: Gäste und Club des Spiellokals, ohne Gast A/B" do
    # eigenes Spiellokal: die club_locations-Fixtures zeigen auf Club-IDs, die es nicht gibt
    club = clubs(:bcw)
    location = Location.create!(name: "Weihnachtslokal")
    ClubLocation.create!(club: club, location: location, status: "active")
    season = Season.current_season
    gast_a = Player.create!(lastname: "Gast A", fl_name: "Gast A")
    [@anna, gast_a].each { |p| SeasonParticipation.create!(club: club, season: season, player: p, status: "guest") }
    SeasonParticipation.create!(club: club, season: season, player: @bodo)

    get api_christmas_challenge_index_path(location: location.md5), as: :json
    assert_response :success
    players = response.parsed_body["players"]

    assert_includes players, {"id" => @anna.id, "name" => @anna.fl_name, "group" => "Gäste"}
    assert_includes players, {"id" => @bodo.id, "name" => @bodo.fl_name, "group" => "Club"}
    assert_not players.any? { |p| p["id"] == gast_a.id }, "Gast A gehört nicht in die Auswahl"
    assert_equal players.size, players.map { |p| p["id"] }.uniq.size

    get api_christmas_challenge_index_path(location: "unbekannt"), as: :json
    assert_equal [], response.parsed_body["players"]
  end

  test "Anstoß legt Eintrag an, zweiter Versuch derselben Challenge wird abgewiesen" do
    start(@anna)
    assert_response :created
    # (IDs ab MIN_ID setzt die Migration; die Test-DB entsteht aus schema.rb ohne diesen Schritt)
    assert response.parsed_body["id"].present?

    start(@anna)
    assert_response :conflict
    assert_equal "already_played", response.parsed_body["error"]

    # andere Tischgröße bzw. Disziplin ist eine eigene Challenge
    start(@anna, "dreiband", "klein")
    assert_response :created
    start(@anna, "einband", "match")
    assert_response :created
  end

  test "unbekannter Spieler oder ungültige Disziplin wird abgewiesen" do
    post api_christmas_challenge_index_path, params: {player_id: 999_999_999, discipline: "dreiband", table_size: "match"}, as: :json
    assert_response :unprocessable_entity
    start(@anna, "pool")
    assert_response :unprocessable_entity
  end

  test "Stand wird fortgeschrieben, bis das Ergebnis abgeschlossen ist" do
    start(@anna)
    id = response.parsed_body["id"]

    patch api_christmas_challenge_path(id), params: {score: 7, hs: 3, innings: 4, finished: false}, as: :json
    assert_response :no_content
    patch api_christmas_challenge_path(id), params: {score: 12, hs: 4, innings: 10, finished: true}, as: :json
    assert_response :no_content
    assert_equal [12, true], ChristmasChallengeResult.find(id).values_at(:score, :finished)

    patch api_christmas_challenge_path(id), params: {score: 99, hs: 5, innings: 10, finished: true}, as: :json
    assert_response :conflict
    assert_equal 12, ChristmasChallengeResult.find(id).score
  end

  test "Bestenlisten je Challenge, Gesamtwertung mit Match-Billard doppelt" do
    season = ChristmasChallengeResult.current_season
    ChristmasChallengeResult.create!(season: season, player: @anna, discipline: "dreiband", table_size: "match", score: 10)
    ChristmasChallengeResult.create!(season: season, player: @anna, discipline: "einband", table_size: "klein", score: 5)
    ChristmasChallengeResult.create!(season: season, player: @bodo, discipline: "dreiband", table_size: "klein", score: 20)
    ChristmasChallengeResult.create!(season: season - 1, player: @bodo, discipline: "dreiband", table_size: "match", score: 99)

    get api_christmas_challenge_index_path, as: :json
    assert_response :success
    body = response.parsed_body

    assert_equal [@anna.fl_name], body["lists"]["dreiband_match"].map { |e| e["name"] }
    assert_equal [@bodo.fl_name], body["lists"]["dreiband_klein"].map { |e| e["name"] }
    # Anna 10·2 + 5 = 25 vor Bodo 20 — Vorjahr zählt nicht
    assert_equal [[@anna.fl_name, 25, 2], [@bodo.fl_name, 20, 1]],
      body["total"].map { |e| e.values_at("name", "points", "played") }
  end
end
