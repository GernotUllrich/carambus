# frozen_string_literal: true

require "test_helper"

class Club::DbuDuplicateMergerTest < ActiveSupport::TestCase
  setup do
    @region = Region.create!(name: "Mergeverband e.V.", shortname: "MGV", cc_id: 41)
    @master = Club.create!(name: "BSG Osnabrücker Sportclub", shortname: "BSG Osnabrücker Sportclub", region: @region,
      cc_id: 3052, dbu_nr: 3052)
    @copy = Club.create!(name: "BSG Osnabrück e.V.", shortname: "BSG Osnabrück", region: @region, dbu_nr: 3052)
    @other_region = Region.create!(name: "Nachbar e.V.", shortname: "NBM", cc_id: 42)
    ClubCcEntry.record!(@master, @region, 3052)
    @copy_entry = ClubCcEntry.record!(@copy, @other_region, 11_052)
    @player = Player.create!(firstname: "Max", lastname: "Muster", region: @region)
    @sp = SeasonParticipation.create!(player: @player, season: Season.current_season, club: @copy)
    @groups = [{dbu_nr: 3052, master: @master.id, copies: [@copy.id]}]
  end

  test "Probelauf zählt Verweise und schreibt nichts" do
    merger = Club::DbuDuplicateMerger.new(groups: @groups).call

    assert Club.exists?(@copy.id)
    assert_equal 0, merger.merged
    assert_match(/season_participations 1, club_cc_entries 1/, merger.lines.join("\n"))
  end

  test "ARMED: Kopie weg, Verweise und Listung am Master, Folgelauf erledigt" do
    orphans_before = Club::DbuDuplicateMerger.orphans # Fixtures enthalten schon verwaiste club_locations
    Club::DbuDuplicateMerger.new(groups: @groups, armed: true).call

    assert_not Club.exists?(@copy.id)
    assert_equal @master.id, @sp.reload.club_id
    assert_equal @master, ClubCcEntry.club_for(@other_region.id, 11_052)
    assert_includes @master.reload.synonyms.split("\n"), "BSG Osnabrück e.V."
    assert_equal orphans_before, Club::DbuDuplicateMerger.orphans

    again = Club::DbuDuplicateMerger.new(groups: @groups, armed: true).call
    assert_equal 0, again.merged
    assert_match(/erledigt/, again.lines.join)
  end

  test "Master ohne erwartete DBU-Nr. wird übersprungen" do
    @master.update_columns(dbu_nr: nil)

    merger = Club::DbuDuplicateMerger.new(groups: @groups, armed: true).call

    assert Club.exists?(@copy.id)
    assert_equal 1, merger.skipped
  end

  test "Liste enthält 3101 nicht (Kollision, keine Dublette)" do
    assert_not_includes Club::DbuDuplicateMerger::GROUPS.map { |g| g[:dbu_nr] }, 3101
  end

  test "Kollision: falsche DBU-Nr. nur am Pseudoverein leeren, wiederholbar" do
    owner = Club.create!(name: "1. SC Beispiel", shortname: "1. SC Beispiel", region: @region, dbu_nr: 9101)
    pseudo = Club.create!(name: "Pseudoverband e.V.", shortname: "Pseudoverband", region: @other_region, dbu_nr: 9101)
    clears = [{dbu_nr: 9101, club: pseudo.id, owner: owner.id}]

    probe = Club::DbuDuplicateMerger.new(groups: [], clears: clears).call
    assert_equal 9101, pseudo.reload.dbu_nr
    assert_match(/verliert die Nr./, probe.lines.join)

    armed = Club::DbuDuplicateMerger.new(groups: [], clears: clears, armed: true).call
    assert_equal 1, armed.cleared
    assert_nil pseudo.reload.dbu_nr
    assert_equal 9101, owner.reload.dbu_nr

    again = Club::DbuDuplicateMerger.new(groups: [], clears: clears, armed: true).call
    assert_equal 0, again.cleared
    assert_match(/erledigt/, again.lines.join)
  end

  test "Kollision: Eigentümer ohne die Nr. ⇒ übersprungen" do
    owner = Club.create!(name: "1. SC Beispiel", shortname: "1. SC Beispiel", region: @region, dbu_nr: 9102)
    pseudo = Club.create!(name: "Pseudoverband e.V.", shortname: "Pseudoverband", region: @other_region, dbu_nr: 9101)

    merger = Club::DbuDuplicateMerger.new(groups: [], clears: [{dbu_nr: 9101, club: pseudo.id, owner: owner.id}],
      armed: true).call
    assert_equal 9101, pseudo.reload.dbu_nr
    assert_equal 1, merger.skipped
  end
end
