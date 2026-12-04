# frozen_string_literal: true

require "test_helper"

# Plan 56-08 (Variante A, Stufe 1): Tournament#effective_participants — wer zählt als Teilnehmer.
# Die CC-Menge (globale Seedings < MIN_ID) trägt künftig die CC-Bedeutung (registered = nur gemeldet,
# seeded = Teilnehmerliste, participated = Ergebnis/Spiele, Plan 56-09). Alte Daten (Scraper-no_show =
# "nicht in Teilnehmerliste", historische Turniere) müssen sich unverändert verhalten.
class TournamentEffectiveParticipantsTest < ActiveSupport::TestCase
  MIN = Seeding::MIN_ID
  LOCAL = 50_910_000

  def build_tournament(id)
    Tournament.create!(
      id: id, title: "Effective-Participants #{id}", season_id: 50_000_001,
      organizer_id: 50_000_001, organizer_type: "Region", discipline_id: 50_000_004,
      tournament_plan_id: 50_000_100, player_class: "1", state: "tournament_mode_defined",
      date: 2.weeks.from_now, handicap_tournier: false
    )
  end

  def add(tournament, id, state)
    Seeding.create!(id: id, player_id: 50_001_001, tournament_id: tournament.id,
      tournament_type: "Tournament", state: state, position: id % 1000)
  end

  def ids(scope) = scope.order(:id).pluck(:id)

  # Referenz = heutiges Verhalten aller Leser
  def legacy_ids(tournament) = ids(tournament.effective_seedings.where.not(state: "no_show"))

  # --- AC-1: alte Daten unverändert ---

  test "CC-Menge nur registered/no_show (heutiger Scraper): wie bisher" do
    t = build_tournament(9_610_001)
    add(t, 9_610_100, "registered")
    add(t, 9_610_101, "no_show")
    add(t, 9_610_102, "registered")
    assert_equal [9_610_100, 9_610_102], ids(t.effective_participants)
    assert_equal legacy_ids(t), ids(t.effective_participants)
  end

  test "CC-Menge nur registered (historisch / keine Teilnehmerliste): alle aktiv" do
    t = build_tournament(9_610_002)
    add(t, 9_610_200, "registered")
    add(t, 9_610_201, "registered")
    assert_equal legacy_ids(t), ids(t.effective_participants)
  end

  # --- AC-2: neue Daten ---

  test "CC-Menge mit Teilnehmerliste: nur seeded/participated aktiv" do
    t = build_tournament(9_610_003)
    add(t, 9_610_300, "seeded")
    add(t, 9_610_301, "registered")
    add(t, 9_610_302, "participated")
    add(t, 9_610_303, "registered")
    assert_equal [9_610_300, 9_610_302], ids(t.effective_participants)
  end

  # --- AC-3: lokale Mengen unberührt ---

  test "lokale Menge mit seeded und registered gemischt: where.not(no_show) wie bisher" do
    t = build_tournament(9_610_004)
    add(t, 9_610_400, "seeded") # globale CC-Meldung
    add(t, LOCAL + 1, "seeded")
    add(t, LOCAL + 2, "registered")
    add(t, LOCAL + 3, "no_show")
    assert_equal [LOCAL + 1, LOCAL + 2], ids(t.effective_participants)
    assert_equal legacy_ids(t), ids(t.effective_participants)
  end

  test "CC-lose Menge auf dem Region Server: wie bisher" do
    t = build_tournament(9_610_005)
    add(t, LOCAL + 11, "registered")
    add(t, LOCAL + 12, "seeded")
    ApplicationRecord.stub(:region_server?, true) do
      assert_equal legacy_ids(t), ids(t.effective_participants)
    end
  end
end
