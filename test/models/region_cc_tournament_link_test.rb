# frozen_string_literal: true

require "test_helper"

# Plan 56-05: Turnierlisten der ClubCloud in Alt- und Neu-Markup (BVBW/DBU, href="#" + onclick).
class RegionCcTournamentLinkTest < ActiveSupport::TestCase
  FIXTURES = Rails.root.join("test/fixtures/html")

  def doc(name)
    Nokogiri::HTML(File.read(FIXTURES.join(name)))
  end

  def rows(d)
    d.css("article table.silver")[1].css("tr").to_a[2..]
  end

  def row_link(d, idx = 0)
    state = Region.cc_list_state(d)
    Region.cc_tournament_row_link(rows(d)[idx].css("a")[0], region_cc_id: state["f"], season_name: state["s"])
  end

  # --- AC-1 ---

  test "BVBW: cc_id aus sbMeisterschaftNavigate, GET-Link mit f=999" do
    d = doc("cc_sb/sb_meisterschaft_list_bvbw.html")
    assert_equal({"f" => "999", "s" => "2026/2027"}, Region.cc_list_state(d).slice("f", "s"))
    assert_equal [892, "sb_meisterschaft.php?p=999--2026/2027-892-0--2-1-100000-"], row_link(d)
  end

  test "DBU: cc_id aus sbTournamentSubmit, GET-Link mit f=10" do
    d = doc("cc_sb/sb_meisterschaft_list_dbu.html")
    assert_equal [656, "sb_meisterschaft.php?p=10--2026/2027-656-0--2-1-100000-"], row_link(d)
    assert_equal 595, row_link(d, 1).first
  end

  test "neuer Link zerlegt sich wie das Altformat (params[0]=Region, params[3]=Turnier)" do
    _, link = row_link(doc("cc_sb/sb_meisterschaft_list_dbu.html"))
    params = link.split("p=")[1].split("-")
    assert_equal [10, 656], [params[0].to_i, params[3].to_i]
  end

  test "Altformat: href bit-gleich übernommen" do
    d = doc("tournament_list_nbv_2025_2026.html")
    a = rows(d)[0].css("a")[0]
    cc_id, link = Region.cc_tournament_row_link(a, region_cc_id: nil, season_name: nil)
    assert_equal a["href"], link
    assert_equal a["href"].split("p=")[1].split("-")[3].to_i, cc_id
  end

  test "Unterseiten-Liste: page-Parameter bestimmt das Linkziel" do
    a = Nokogiri::HTML('<a href="#" onclick=\'return sbTournamentSubmit("sb_einzelergebnisse.php",{"e":892,"tn":""})\'>X</a>').at("a")
    assert_equal [892, "sb_einzelergebnisse.php?p=999--2026/2027-892-0--2-1-100000-"],
      Region.cc_tournament_row_link(a, region_cc_id: 999, season_name: "2026/2027", page: "sb_einzelergebnisse.php")
  end

  test "Zeile ohne erkennbare cc_id → nil" do
    a = Nokogiri::HTML('<a href="#" onclick="return foo()">X</a>').at("a")
    assert_nil Region.cc_tournament_row_link(a, region_cc_id: 999, season_name: "2026/2027")
    assert_nil Region.cc_tournament_row_link(nil, region_cc_id: 999, season_name: "2026/2027")
    a2 = Nokogiri::HTML('<a href="#" onclick=\'x({"e":892})\'>X</a>').at("a")
    assert_nil Region.cc_tournament_row_link(a2, region_cc_id: nil, season_name: "2026/2027"),
      "ohne Region-ID kein Link raten"
  end

  test "Altformat-Seite hat keinen Formular-Zustand" do
    assert_equal({}, Region.cc_list_state(doc("tournament_list_nbv_2025_2026.html")))
    assert_equal({}, Region.cc_list_state(nil))
  end

  # --- AC-2 ---

  test "Reiter: Sparten-IDs aus beiden neuen Formaten, Alle Sparten = 0" do
    bvbw = doc("cc_sb/sb_meisterschaft_list_bvbw.html").css("article ul.tabstrip li a").map { |a| Region.cc_branch_tab_id(a) }
    dbu = doc("cc_sb/sb_meisterschaft_list_dbu.html").css("article ul.tabstrip li a").map { |a| Region.cc_branch_tab_id(a) }
    assert_equal [0, 11, 20, 6], bvbw.first(4)
    assert_equal [0, 6, 7, 10, 8], dbu.first(5)
  end

  test "Reiter Altformat unverändert" do
    a = Nokogiri::HTML('<a href="sb_meisterschaft.php?p=20-6-2026/2027----2--100000--">Pool</a>').at("a")
    assert_equal 6, Region.cc_branch_tab_id(a)
  end

  # --- AC-3 ---

  test "tournament_list_content Altformat (NBV) bit-gleich zum Stand vor 56-05" do
    content = Region.tournament_list_content(doc("tournament_list_nbv_2025_2026.html"))
    assert_equal 61, content.lines.size
    assert_equal "83daed89c91100ee2ed1209f7111f83daed1cf3dcbb9aba738d6c853fdd4d9bd", Digest::SHA256.hexdigest(content)
  end

  test "tournament_list_content neu: jede Zeile trägt den normalisierten Link" do
    content = Region.tournament_list_content(doc("cc_sb/sb_meisterschaft_list_bvbw.html"))
    assert_equal 5, content.lines.size
    assert(content.lines.all? { |l| l.match?(/\|sb_meisterschaft\.php\?p=999--2026\/2027-\d+-0--2-1-100000-$/) })
    assert_includes content, "-892-0--"
  end
end
