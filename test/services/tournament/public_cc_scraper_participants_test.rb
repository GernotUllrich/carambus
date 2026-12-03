# frozen_string_literal: true

require "test_helper"

# Plan 56-06: Teilnehmerliste der Detailseite in beiden CC-Layouts.
class Tournament::PublicCcScraperParticipantsTest < ActiveSupport::TestCase
  FIX = Rails.root.join("test/fixtures/html")

  def entries(name)
    Tournament::PublicCcScraper.participant_entries(Nokogiri::HTML(File.read(FIX.join(name))))
  end

  # --- AC-1 ---

  test "neues Layout (DBU 775): 16 Teilnehmer inkl. gesetzter Spieler mit Zusatz" do
    e = entries("cc_sb/sb_meisterschaft_detail_dbu_775.html")
    assert_equal 16, e.size
    popovic = e.find { |x| x[:lname] == "Popovic" }
    assert_equal "Miro", popovic[:fname]
    assert_equal "1. SC Mayen-Koblenz", popovic[:club].squeeze(" ")
    assert_equal({lname: "Brüggemann", fname: "Bernd", club: "RSC Gifhorn", ix: 1},
      e.find { |x| x[:lname] == "Brüggemann" })
    refute(e.any? { |x| "#{x[:lname]} #{x[:fname]}".include?("(") }, "Zusatz darf nicht im Namen landen")
  end

  test "neues Layout (BVBW 965): 33 Teilnehmer, mobile Dublette nicht mitgelesen" do
    e = entries("cc_sb/sb_meisterschaft_detail_bvbw_965.html")
    assert_equal 33, e.size
    assert_equal({lname: "Adamczyk", fname: "Kevin", club: "BC Aalen", ix: 0}, e.first)
  end

  # --- AC-2 ---

  test "Altlayout (NBV 870) bit-gleich zum Stand vor 56-06, keine Doppel-Lesung" do
    e = entries("tournament_details_nbv_870.html").map { |x| [x[:lname], x[:fname], x[:club].strip, x[:ix]] }
    assert_equal [
      ["Hottenrott", "Thorsten", "BG Hamburg", 0], ["Jüde", "Philipp", "BG Hamburg", 1],
      ["Langemann", "Nils", "BC Wedel", 2], ["Pusch", "Dr. Christian", "BC Wedel", 3],
      ["Ullrich", "Dr. Gernot", "BC Wedel", 4], ["Unger", "Dr. Jörg", "BC Wedel", 5]
    ], e
  end

  # --- AC-3 ---

  test "Zeile ohne erkennbaren Namen wird übersprungen, keine Exception" do
    assert_nil Tournament::PublicCcScraper.participant_entry("<em>kaputt</em>", 0)
    assert_equal "X", Tournament::PublicCcScraper.participant_entry("<strong>X</strong><br>Club", 0)[:lname]
  end

  test "Paar-Eintrag wird als Paar erkannt, nicht als Einzelname" do
    e = entries("cc_sb/sb_meisterschaft_detail_dbu_656.html")
    assert_equal 17, e.size
    assert(e.all? { |x| x[:pair] })
    assert_equal({pair: %w[Barkhofen Wansner], club: "Joker Kamp-Lintfort", ix: 0}, e.first)
    assert_includes e.map { |x| x[:pair] }, ["Bülbül", "De Castro Manhas"]
  end

  test "Komma-Name mit Schrägstrich bleibt Einzelname (Altverhalten)" do
    x = Tournament::PublicCcScraper.participant_entry("<strong>Meier/Hans</strong><br>Club", 0)
    assert_equal ["Meier", "Hans"], [x[:lname], x[:fname]]
  end
end
