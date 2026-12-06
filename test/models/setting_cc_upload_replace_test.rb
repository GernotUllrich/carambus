# frozen_string_literal: true

require "test_helper"

# ClubCloud-Upload ersetzt einen vorhandenen Eintrag desselben Spiels, statt eine Dublette anzulegen.
#
# Befund (bc-wedel 2026-12-06, NordCup Cadre 52/2, Game 50017884): Das Scoreboard lud das Spiel
# seitenverkehrt hoch (13:44), die Korrektur über update_games 57 s später richtig (13:45).
# createErgebnisSave.php legt dabei eine ZWEITE Zeile an — die CC hatte beide Einträge, der
# falsche musste von Hand gelöscht werden (Ergebnisliste → Spieler anklicken → Eimer →
# deleteErgebnis.php mit partieId).
#
# Außerdem griff die 5-Minuten-Sperre `cc_uploaded_at` nie: Game#data liefert eine Kopie,
# `game.data[...] =` war ein No-op. Repariert darf sie aber nur denselben Upload sperren —
# sonst wäre genau diese Korrektur übersprungen worden.
class SettingCcUploadReplaceTest < ActiveSupport::TestCase
  include KoTournamentTestHelper

  BASE = "https://test.club-cloud.de/admin/einzel/meisterschaft"

  setup do
    @test_data = create_ko_tournament_with_seedings(2, {balls_goal: 100, innings_goal: 15})
    @tournament = @test_data[:tournament]
    @a, @b = @test_data[:players]
    @a.update_columns(cc_id: 90_001)
    @b.update_columns(cc_id: 90_002)

    region = @tournament.organizer
    region.update_columns(cc_id: 20)
    region_cc = RegionCc.create!(region: region, cc_id: 20, context: "test", name: "Test", base_url: "https://test.club-cloud.de")
    branch_cc = BranchCc.create!(region_cc: region_cc, cc_id: 10, context: "test", name: "Karambol",
      discipline: @tournament.discipline)
    TournamentCc.create!(tournament_id: @tournament.id, cc_id: 954, name: "Test-Turnier", branch_cc: branch_cc)

    @game = @tournament.games.create!(id: 66_000_101, gname: "group1:2-4", group_no: 1, seqno: 6,
      data: {"ba_results" => ba(100, 69)})
    GameParticipation.create!(game: @game, player: @a, role: "playera")
    GameParticipation.create!(game: @game, player: @b, role: "playerb")

    @calls = []
    stub_request(:post, "#{BASE}/showErgebnisliste.php").to_return do
      @calls << :list
      {status: [200, "OK"], body: file_fixture("club_cloud/show_ergebnisliste.html").read}
    end
    @create_status = 200
    stub_request(:post, "#{BASE}/createErgebnisSave.php").to_return do
      @calls << :create
      {status: @create_status, body: ""}
    end
    stub_request(:post, "#{BASE}/deleteErgebnis.php").to_return do |req|
      @calls << [:delete, req.body[/name="partieId"\r\n\r\n(\d+)/, 1]]
      {status: 200, body: ""}
    end
  end

  teardown do
    cleanup_ko_tournament(@test_data) if @test_data
  end

  def ba(e1, e2, hs1 = 16, hs2 = 24)
    {"Partie" => 6, "Ergebnis1" => e1, "Ergebnis2" => e2, "Aufnahmen1" => 14, "Aufnahmen2" => 14,
     "Höchstserie1" => hs1, "Höchstserie2" => hs2}
  end

  def upload
    Setting.stub :ensure_logged_in, "sid" do
      Setting.stub :find_group_item_id, 4711 do
        Setting.upload_game_to_cc(nil, game: @game)
      end
    end
  end

  def set_result!(e1, e2)
    data = @game.reload.data
    data["ba_results"] = ba(e1, e2)
    @game.update!(data: data)
  end

  # --- Auswertung der Ergebnisliste -------------------------------------------------------

  test "Liste: findet nur den Eintrag mit gleicher Gruppe, Partie und beiden Pass-Nummern" do
    html = file_fixture("club_cloud/show_ergebnisliste.html").read
    entries = Setting.cc_result_entries(html, group_name: "Gruppe A", partie: 6, pass_ids: [90_001, 90_002])

    assert_equal ["27741"], entries.map { |e| e[:partie_id] }
    assert_equal({"fedId" => "20", "branchId" => "10", "disciplinId" => "11", "season" => "2026/2027",
                  "catId" => "*", "meisterTypeId" => "*", "meisterschaftsId" => "954",
                  "teilnehmerId" => "*", "partieId" => "27741"}, entries.first[:params],
      "genau die Felder, die der Eimer der Detailseite an deleteErgebnis.php schickt")
  end

  test "Liste: Reihenfolge der Spieler egal, fremde Spieler oder Partien nicht" do
    html = file_fixture("club_cloud/show_ergebnisliste.html").read

    assert_equal ["27741"], Setting.cc_result_entries(html, group_name: "Gruppe A", partie: 6, pass_ids: [90_002, 90_001])
      .map { |e| e[:partie_id] }
    assert_empty Setting.cc_result_entries(html, group_name: "Gruppe A", partie: 6, pass_ids: [90_001, 90_003])
    assert_empty Setting.cc_result_entries(html, group_name: "Gruppe A", partie: 8, pass_ids: [90_001, 90_002])
  end

  # --- Upload -----------------------------------------------------------------------------

  test "Korrektur: neuer Eintrag wird angelegt, danach der alte gelöscht" do
    result = upload

    assert result[:success], result[:error]
    assert_equal [:list, :create, [:delete, "27741"]], @calls,
      "erst lesen, dann anlegen, erst DANACH den alten Eintrag löschen"
    assert_equal 1, result[:replaced]
  end

  test "scheitert das Anlegen, bleibt der alte Eintrag stehen" do
    @create_status = 500
    result = upload

    refute result[:success]
    assert_equal [:list, :create], @calls, "ohne neuen Eintrag darf der alte nicht gelöscht werden"
  end

  test "derselbe Upload innerhalb von 5 Minuten wird übersprungen — die Sperre speichert jetzt" do
    upload
    assert @game.reload.data["cc_uploaded_at"].present?, "Upload-Markierung wurde nicht gespeichert"
    refute @game.data.key?("cc_upload_in_progress"), "in_progress muss nach Erfolg entfernt sein"

    @calls.clear
    result = upload

    assert result[:skipped], "gleiches Ergebnis zweimal: zweiter Upload muss entfallen"
    assert_empty @calls
  end

  test "geändertes Ergebnis innerhalb von 5 Minuten geht trotzdem hoch" do
    set_result!(69, 100)
    upload
    @calls.clear

    set_result!(100, 69)
    result = upload

    refute result[:skipped], "eine Korrektur darf von der Sperre nicht blockiert werden"
    assert_includes @calls, :create
  end

  test "Mehrsatz-Partie: vorhandene Einträge werden nicht angetastet" do
    data = @game.reload.data
    data["tmp_results"] = {"sets_to_play" => 3}
    @game.update!(data: data)

    result = upload

    assert result[:success], result[:error]
    assert_equal [:create], @calls, "ohne Satznummer in der Liste sind die Sätze nicht unterscheidbar"
  end
end
