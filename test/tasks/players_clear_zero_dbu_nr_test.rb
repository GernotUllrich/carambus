# frozen_string_literal: true

require "test_helper"
require "rake"

# players:clear_zero_dbu_nr — "".to_i-Altlast (leeres CC-Feld „DBU-Nr.“) auf nil setzen, mit Versionen.
class PlayersClearZeroDbuNrTest < ActiveSupport::TestCase
  BASE_ID = 53_970_000

  setup { Rails.application.load_tasks if Rake::Task.tasks.empty? }
  teardown { ENV.delete("ARMED") }

  # wie auf Prod: 0 direkt in der Spalte (heute verhindert before_save das)
  def zero_player(n)
    Player.create!(id: BASE_ID + n, firstname: "Null", lastname: "Nr #{n}").tap { _1.update_column(:dbu_nr, 0) }
  end

  def run_task(armed: false)
    ENV["ARMED"] = "true" if armed
    Rake::Task["players:clear_zero_dbu_nr"].reenable
    capture_io { Rake::Task["players:clear_zero_dbu_nr"].invoke }.first
  end

  test "Probelauf zählt und schreibt nichts" do
    a = zero_player(1)
    assert_match "Spieler mit dbu_nr 0: 1", run_task
    assert_equal 0, a.reload.dbu_nr
  end

  test "ARMED: 0 → nil mit Version, echte Nummern unberührt; Folgelauf 0" do
    a = zero_player(1)
    keep = Player.create!(id: BASE_ID + 2, firstname: "Echt", lastname: "Nummer", dbu_nr: 4711)

    assert_difference -> { PaperTrail::Version.where(item_type: "Player", item_id: a.id).count }, 1 do
      run_task(armed: true)
    end
    assert_nil a.reload.dbu_nr
    assert_equal 4711, keep.reload.dbu_nr
    assert_match "Spieler mit dbu_nr 0: 0", run_task(armed: true)
  end

  test "Player#before_save: 0 wird nie gespeichert" do
    assert_nil Player.create!(id: BASE_ID + 3, firstname: "Neu", lastname: "Null", dbu_nr: 0).reload.dbu_nr
  end
end
