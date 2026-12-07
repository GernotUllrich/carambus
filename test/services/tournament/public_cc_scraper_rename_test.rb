# frozen_string_literal: true

require "test_helper"

# Schutz gegen cc_id-Drift (16161dff) vs. Umbenennung in der ClubCloud.
# Nacht 07.12.2026: 42 Turniere brachen jede Nacht ab, weil die CC sie umbenannt hatte („Kreismeisterschaft“ →
# „Kreismeisterschaften“, „- ABGESAGT -“, Tippfehler) und Tournament#title nie nachgeführt wurde.
# Umbenennung gilt nur, wenn Datum und Listentitel derselben cc_id passen und kein anderes Turnier den Titel trägt.
class Tournament::PublicCcScraperRenameTest < ActiveSupport::TestCase
  fixtures :all

  OLD = "Kreismeisterschaft 10-Ball Senioren 45+ Ost"
  NEW = "Kreismeisterschaften 10-Ball Senioren Ü46 Ost ABGESAGT"

  setup do
    @date = Time.zone.parse("2026-11-22 10:00")
    @tournament = Tournament.create!(title: OLD, season: seasons(:current), organizer: regions(:nbv), date: @date)
    @tc = TournamentCc.new(name: NEW, cc_id: 945)
    @scraper = Tournament::PublicCcScraper.new(tournament: @tournament)
  end

  def belongs?(page_title, page_start = @date)
    @scraper.send(:page_belongs_to_tournament?, page_title, page_start, @tc)
  end

  test "gleicher Titel: gehört dazu, nichts ändert sich" do
    @tc.name = OLD
    assert belongs?(OLD)
    assert_equal OLD, @tournament.title
  end

  test "Umbenennung (gleiches Datum, Listentitel = Seitentitel) wird übernommen" do
    assert belongs?(NEW, Time.zone.parse("2026-11-22 08:30"))
    assert_equal NEW, @tournament.title
  end

  test "anderes Datum: Abbruch wie bisher (cc_id zeigt auf ein fremdes Turnier)" do
    assert_not belongs?(NEW, @date + 1.day)
    assert_equal OLD, @tournament.title
  end

  test "ohne Datum auf der Seite: Abbruch" do
    assert_not belongs?(NEW, nil)
  end

  test "Seitentitel weicht vom Listentitel derselben cc_id ab: Abbruch" do
    @tc.name = "Kreismeisterschaften 10-Ball Senioren Ü46 Nord"
    assert_not belongs?(NEW)
  end

  test "Titel schon an einem anderen Turnier derselben Saison: Abbruch" do
    Tournament.create!(title: NEW, season: seasons(:current), organizer: regions(:nbv), date: @date)
    assert_not belongs?(NEW)
    assert_equal OLD, @tournament.title
  end
end
