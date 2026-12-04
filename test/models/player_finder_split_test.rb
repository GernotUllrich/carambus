# frozen_string_literal: true

require "test_helper"

# Plan 56-10, Pfad B: Der Turnier-Scrape teilt einen mehrteiligen Namen am LETZTEN Leerzeichen
# („Wilmer Rivera" / „Bruno"), der bestehende Spieler heißt „Wilmer" / „Rivera Bruno". Bisher
# verfehlte die exakte firstname/lastname-Suche ihn → Neuanlage (Prod 95036–95046).
class PlayerFinderSplitTest < ActiveSupport::TestCase
  fixtures :all

  def season = Season.current_season
  def region = regions(:nbv)
  def club = clubs(:bcw)

  def resolve(lastname, firstname)
    Player.fix_from_shortnames(lastname, firstname, season, region, "BC Wedel", nil, true, true, 0)&.first
  end

  def player!(firstname, lastname, **attrs)
    Player.create!(firstname: firstname, lastname: lastname, **attrs)
  end

  # --- AC-3 ---

  test "andere Aufteilung desselben Namens: bestehender Spieler, keine Neuanlage" do
    wilmer = player!("Wilmer", "Rivera Bruno")
    assert_no_difference -> { Player.count } do
      assert_equal wilmer, resolve("Bruno", "Wilmer Rivera")
    end
  end

  test "Groß-/Kleinschreibung und Mehrfach-Leerzeichen stören nicht" do
    min = player!("Min", "Ok Choi")
    assert_no_difference -> { Player.count } do
      assert_equal min, resolve("Choi", "Min  OK")
    end
  end

  test "mehrere Kandidaten: Vereinszugehörigkeit in der Saison gewinnt vor dbu_nr" do
    _other = player!("Ana", "Maria De Souza", dbu_nr: 405_884)
    member = player!("Ana Maria", "De Souza")
    SeasonParticipation.create!(player: member, season: season, club: club)
    assert_no_difference -> { Player.count } do
      assert_equal member, resolve("Souza", "Ana Maria De")
    end
  end

  test "mehrere Kandidaten ohne Verein: der mit dbu_nr gewinnt" do
    # Prod: 92082 „Paul | Enrique Stamm Rodriguez" (ohne dbu_nr) und eine Kopie mit dbu_nr-Träger
    _tmp = player!("Paul", "Enrique Stamm Rodriguez", ba_id: 999_092_082)
    canonical = player!("Paul Enrique", "Stamm Rodriguez", dbu_nr: 405_999)
    assert_no_difference -> { Player.count } do
      assert_equal canonical, resolve("Rodriguez", "Paul Enrique Stamm")
    end
  end

  # --- AC-4: Verhaltenserhalt ---

  test "exakter zweiteiliger Name wie bisher" do
    anna = player!("Anna", "Splittest")
    assert_equal anna, resolve("Splittest", "Anna")
  end

  test "unbekannter Name wird weiterhin angelegt" do
    assert_difference -> { Player.count }, 1 do
      created = resolve("Unbekannt", "Neu Ganz")
      assert_equal "Neu Ganz Unbekannt", created.fl_name
    end
  end
end
