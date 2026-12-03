# frozen_string_literal: true

require "test_helper"

# Plan 56-05: das Ranglisten-Ergebnis darf die Meldelisten-club_id nicht wegwerfen.
# Prod 03.12.2026: je Seeding zwei Versionen pro Nacht (club_id gesetzt → beim Ergebnis
# wieder entfernt), repliziert an jede Instanz.
class Tournament::PublicCcScraperSeedingClubTest < ActiveSupport::TestCase
  fixtures :all

  setup do
    @tournament = Tournament.create!(
      id: 50_300_900, title: "Seeding club_id Test", season: seasons(:current),
      organizer: regions(:nbv), discipline: disciplines(:carom_3band), state: "registration"
    )
    @seeding = Seeding.create!(tournament: @tournament, player: players(:jaspers), position: 1,
      data: {"club_id" => 42})
    @scraper = Tournament::PublicCcScraper.new(tournament: @tournament)
    @result = {"result" => {"Gesamtrangliste" => {"Rang" => 1, "Name" => "Jaspers, Dick"}}}
  end

  def write_result
    @seeding.assign_attributes(data: @scraper.send(:seeding_result_data, @seeding, @result))
  end

  test "Ergebnis schreiben behält club_id" do
    write_result
    assert_equal @result.merge("club_id" => 42), @seeding.data
    @seeding.save!
    assert_equal 42, @seeding.reload.data["club_id"]
  end

  # Eine Nacht = Meldeliste (club_id merken) und danach Rangliste (Ergebnis schreiben),
  # in dieser Reihenfolge wie im Scraper. Liefert die Zahl der Speichervorgänge.
  def night(club)
    saves = 0
    before = @seeding.updated_at
    @scraper.send(:remember_registration_club, @seeding, club)
    saves += 1 if @seeding.updated_at != before
    write_result
    if @seeding.changed?
      @seeding.save!
      saves += 1
    end
    saves
  end

  test "zweite Nacht ändert nichts (kein club_id-Ping-Pong)" do
    club = clubs(:bcw)
    @seeding.update!(data: {})
    night(club)
    @seeding.reload

    assert_equal 0, night(club), "gleiches Ergebnis + gleiche club_id darf kein Update auslösen"
    assert_equal club.id, @seeding.reload.data["club_id"]
  end

  test "nur club_id wird übernommen, andere Altschlüssel räumt das Ergebnis ab" do
    @seeding.update!(data: {"club_id" => 42, "veraltet" => 1})
    write_result
    assert_equal @result.merge("club_id" => 42), @seeding.data
  end

  test "ohne club_id bleibt das Ergebnis unverändert" do
    @seeding.update!(data: {})
    write_result
    assert_equal @result, @seeding.data
  end
end
