# frozen_string_literal: true

require "test_helper"

# Plan 56-11 Task 2: nur sicher derselbe Mensch wird zusammengefuehrt; Master deterministisch; wiederholbar.
class Player::SplitDuplicateMergerTest < ActiveSupport::TestCase
  fixtures :all

  def pl(first, last, **attrs)
    Player.create!(firstname: first, lastname: last, **attrs)
  end

  def merger(players, armed: false)
    Player::SplitDuplicateMerger.new(armed: armed,
      scope: Player.where(type: nil, reviewed_duplicate: false, id: players.map(&:id))).call
  end

  def mehrdeutig(m) = m.skipped.select { |s| s[:reason] == "mehrdeutig" }.map { |s| s[:player_id] }

  test "Namensvettern mit verschiedener dbu_nr bleiben getrennt, eine Kopie ohne Kennung ist mehrdeutig" do
    a = pl("Max", "Mustermann", dbu_nr: 111)
    a_copy = pl("Max", "Mustermann", dbu_nr: 111)
    b = pl("Max", "Mustermann", dbu_nr: 222)
    a.update_columns(region_id: regions(:nbv).id)
    b.update_columns(region_id: regions(:nbv).id)
    unklar = pl("Max", "Mustermann", region_id: regions(:nbv).id)
    Seeding.create!(tournament: tournaments(:local), player: unklar, position: 1)

    m = merger([a, a_copy, b, unklar])

    assert_equal({a_copy.id => a.id}, m.mapping)
    assert_equal [unklar.id], mehrdeutig(m)
    assert_not_includes m.mapping.keys + m.mapping.values, b.id
  end

  test "ohne dbu_nr: verschiedene cc_id in derselben Region sind verschiedene Menschen; leere Kopie geht in den ersten" do
    nbv = regions(:nbv).id
    x = pl("Ana", "Lima", cc_id: 10, region_id: nbv)
    x_copy = pl("Ana", "Lima", cc_id: 10, region_id: nbv)
    y = pl("Ana", "Lima", cc_id: 20, region_id: nbv)
    other_region = pl("Ana", "Lima", cc_id: 20, region_id: regions(:bbv).id)

    m = merger([x, x_copy, y, other_region])

    assert_equal x.id, m.mapping[x_copy.id]
    assert_not_includes m.mapping.keys + m.mapping.values, y.id
    assert_equal x.id, m.mapping[other_region.id]
    assert_empty mehrdeutig(m)
  end

  test "Master: Vereinszugehoerigkeit vor dbu_nr, dbu_nr vor Verknuepfungen" do
    mit_dbu = pl("Toki", "Md Tazwar", dbu_nr: 402_177)
    mitglied = pl("Toki", "Md Tazwar", dbu_nr: 402_177)
    SeasonParticipation.create!(player: mitglied, club: clubs(:bcw), season: seasons(:current))
    assert_equal mitglied.id, merger([mit_dbu, mitglied]).merges.first[:master_id]

    ohne = pl("Lea", "Linke Rechts")
    viele = pl("Lea Linke", "Rechts")
    dbu = pl("Lea", "Linke Rechts", dbu_nr: 333)
    Seeding.create!(tournament: tournaments(:local), player: viele, position: 1)
    assert_equal dbu.id, merger([ohne, viele, dbu]).merges.first[:master_id]
  end

  test "gleicher Name allein genuegt nicht: andere Region, anderer Verein, mit Verknuepfungen" do
    alt = pl("Christian", "Mueller", dbu_nr: 115_468, region_id: regions(:nbv).id)
    SeasonParticipation.create!(player: alt, club: clubs(:bcw), season: seasons(:previous))
    neu = pl("Christian", "Mueller", region_id: regions(:bbv).id)
    SeasonParticipation.create!(player: neu, club: clubs(:club_bochum), season: seasons(:current))
    leer = pl("Christian", "Mueller", region_id: regions(:bbv).id)

    m = merger([alt, neu, leer])

    assert_not_includes m.mapping.keys, neu.id
    assert_equal neu.id, m.mapping[leer.id], "gleiche Region ist Beleg, BBV-Kopie geht in den BBV-Spieler"
    assert_not_includes m.mapping.values, alt.id
  end

  test "reviewed_duplicate wird nie angefasst" do
    a = pl("Ole", "Hansen", dbu_nr: 444)
    b = pl("Ole", "Hansen", dbu_nr: 444)
    b.update_columns(reviewed_duplicate: true)
    m = Player::SplitDuplicateMerger.new(scope: Player.where(type: nil, reviewed_duplicate: false, id: [a.id, b.id])).call
    assert_empty m.merges
  end

  test "ARMED fuehrt zusammen, zweiter Lauf findet nichts" do
    master = pl("Wilmer", "Rivera Bruno", dbu_nr: 405_883, region_id: regions(:nbv).id)
    copy = pl("Wilmer Rivera", "Bruno", region_id: regions(:nbv).id)
    seeding = Seeding.create!(tournament: tournaments(:local), player: copy, position: 1)

    m = merger([master, copy], armed: true)
    assert_equal({copy.id => master.id}, m.mapping)
    assert_equal master.id, seeding.reload.player_id
    assert_not Player.exists?(copy.id)

    assert_empty merger([master]).merges
  end

  test "MergeMapApplier: Trockenlauf zaehlt, ARMED haengt lokale Verweise um, zweiter Lauf 0" do
    master = pl("Rebeca", "Romero Ulloa", dbu_nr: 405_884)
    copy = pl("Rebeca Romero", "Ulloa")
    seeding = Seeding.create!(tournament: tournaments(:local), player: copy, position: 1)
    assert_operator seeding.id, :>=, ApplicationRecord::MIN_ID
    copy.delete # so wie der Sync die Kopie entfernt
    map = {copy.id => master.id}

    dry = Player::MergeMapApplier.new(map).call
    assert_equal 1, dry["seedings"]
    assert_equal copy.id, seeding.reload.player_id

    Player::MergeMapApplier.new(map, armed: true).call
    assert_equal master.id, seeding.reload.player_id
    assert_equal 0, Player::MergeMapApplier.new(map).call["seedings"]
  end

  test "MergeMapApplier: verbliebene Kopie (Sync erreichte diesen Server nicht) wird geloescht" do
    master = pl("Ralf", "Juergen Binder", dbu_nr: 406_142)
    copy = pl("Ralf Juergen", "Binder")
    map = {copy.id => master.id}

    assert_equal 1, Player::MergeMapApplier.new(map).call["kopien_geloescht"]
    assert Player.exists?(copy.id)
    Player::MergeMapApplier.new(map, armed: true).call
    assert_not Player.exists?(copy.id)
    assert_equal 0, Player::MergeMapApplier.new(map).call["kopien_geloescht"]
  end
end
