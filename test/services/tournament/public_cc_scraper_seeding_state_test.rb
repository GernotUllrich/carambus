# frozen_string_literal: true

require "test_helper"

# Plan 56-07: Seeding-State aus den CC-Listen — no_show erst ab dem Turniertag.
# BVBW pflegt die Teilnehmerliste schon Monate vorher (cc 985: 4 Teilnehmer, 134 Gemeldete); vor dem
# Turniertag ist "nicht in der Teilnehmerliste" daher kein Ausschluss.
class Tournament::PublicCcScraperSeedingStateTest < ActiveSupport::TestCase
  fixtures :all

  def state_for(date, in_participants:, participants_present: true)
    tournament = Tournament.new(title: "T", season: seasons(:current), organizer: regions(:nbv), date: date)
    Tournament::PublicCcScraper.new(tournament: tournament)
      .send(:seeding_target_state, in_participants, participants_present)
  end

  # --- AC-1 ---

  test "künftiges Turnier mit Teil-Teilnehmerliste: nur Gemeldete bleiben registered" do
    assert_equal "registered", state_for(10.days.from_now, in_participants: false)
    assert_equal "registered", state_for(10.days.from_now, in_participants: true)
  end

  # --- AC-2 ---

  test "am Turniertag und danach: nur Gemeldete werden no_show (Verhalten wie bisher)" do
    assert_equal "no_show", state_for(Time.current, in_participants: false)
    assert_equal "no_show", state_for(1.day.ago, in_participants: false)
    assert_equal "registered", state_for(1.day.ago, in_participants: true)
  end

  test "ohne Teilnehmerliste: alle registered, auch nach dem Turnier" do
    assert_equal "registered", state_for(1.day.ago, in_participants: false, participants_present: false)
  end

  # --- AC-3 ---

  test "Turnier ohne Datum: kein no_show" do
    assert_equal "registered", state_for(nil, in_participants: false)
  end

  test "Berliner Kalendertag zählt, nicht der UTC-Tag" do
    # 05.12. 00:30 Berlin = 04.12. 23:30 UTC; Turnier am 05.12. 09:00 Berlin
    travel_to Time.utc(2026, 12, 4, 23, 30) do
      assert_equal "no_show", state_for(Time.utc(2026, 12, 5, 8, 0), in_participants: false)
    end
    # 04.12. 23:30 Berlin = 22:30 UTC: Turnier am 05.12. 00:30 Berlin (23:30 UTC am 04.12.) ist noch morgen
    travel_to Time.utc(2026, 12, 4, 22, 30) do
      assert_equal "registered", state_for(Time.utc(2026, 12, 4, 23, 30), in_participants: false)
    end
  end
end
