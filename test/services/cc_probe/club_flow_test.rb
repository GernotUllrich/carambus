# frozen_string_literal: true

require "test_helper"

# Ablauf Verein des CC-Prüftools: Vereinsliste → Details → Mitglieder → (Spielerdetails); Trockenlauf über
# Club#scrape_club mit dem eingefügten Netz. Seitenmuster wie test/models/region_scrape_clubs_known_test.rb.
class CcProbe::ClubFlowTest < ActiveSupport::TestCase
  BASE = "https://cc-test.example/"
  LIST = <<~HTML
    <article><table class="silver">
      <tr><td><a href="#" onclick="return cp(0,1001)" title="BC Alt" class="cc_bluelink">BC Alt</a></td></tr>
      <tr><td><a href="#" onclick="return cp(0,1002)" title="BC Neu" class="cc_bluelink">BC Neu</a></td></tr>
    </table></article>
  HTML
  DETAILS = <<~HTML
    <aside><table class="silver">
      <tr><td>Verein</td><td>Billard-Club Alt e.V.</td></tr>
      <tr><td>DBU-Nr.</td><td>11</td></tr>
      <tr><td>E-Mail</td><td>vorstand@bc-alt.example</td></tr>
    </table></aside>
  HTML
  MEMBERS = <<~HTML
    <article><table class="silver">
      <tr><td><a href="#" onclick="memberPage(501)" title="Muster, Max">Muster, Max</a></td></tr>
    </table></article>
  HTML
  PLAYER = <<~HTML
    <aside><table class="silver"><tr><td>x</td><td>y</td></tr></table>
    <table class="silver"><tr><td>Name</td><td>Max Muster</td></tr><tr><td>DBU-Nr.</td><td>4711</td></tr></table></aside>
  HTML

  setup do
    @region = Region.create!(name: "Testverband e.V.", shortname: "TSTVP", cc_id: 77, public_cc_url_base: BASE)
    @club = Club.create!(name: "Billard-Club Alt", shortname: "BC Alt", region: @region, cc_id: 1001)
    @pages = {}
    paste(LIST, "cbdet.php", eps: 100_000)
  end

  def paste(body, page, **params)
    expected = CcProbe::PasteClient.expected(URI("#{BASE}#{page}"), ClubCloudPublicClient.form_fields(77, **params))
    @pages[expected.key] = {"status" => 200, "body" => body}
  end

  def run_flow(**selection)
    boom = ->(*) { flunk "Netzzugriff im Prüftool" }
    Net::HTTP.stub(:new, boom) do
      Net::HTTP.stub(:start, boom) { CcProbe::ClubFlow.new(region: @region, pages: @pages, **selection).run }
    end
  end

  test "Vereinsliste ⇒ Auswahl; gewählter Verein fehlt ⇒ cbdet.php mit a=<Verein>" do
    result = run_flow(club: "1001")

    assert_equal ["BC Alt [1001]", "BC Neu [1002]"], result.steps.first.summary["vereine"]
    assert_equal "#{BASE}cbdet.php", result.need.expected.url
    assert_equal "1001", result.need.expected.form["a"]
    assert_match(/BC Alt/, result.need.hint)
  end

  test "Details: Befund ohne Kontaktdaten, Trockenlauf ändert den Namen – DB danach gleich" do
    paste(DETAILS, "cbdet.php", a: 1001)
    result = run_flow(club: "1001")

    assert_nil result.need
    assert_equal({"Verein" => "Billard-Club Alt e.V.", "DBU-Nr." => "11"}, result.steps.last.summary)
    update = result.dry_run[:changes].find { |c| c.model == "Club" && c.event == "update" }
    assert_equal ["Billard-Club Alt", "Billard-Club Alt e.V."], update.fields["name"]
    assert CcProbe::DryRun.unchanged?(result.dry_run)
    assert_equal "Billard-Club Alt", @club.reload.name
  end

  test "Mitglieder: Liste, dann Spielerdetail angefragt, danach kompletter Trockenlauf" do
    paste(DETAILS, "cbdet.php", a: 1001)
    paste(MEMBERS, "cbmemdet.php", a: 1001, eps: 100_000, m: 0)
    first = run_flow(club: "1001", members: "1")
    assert_equal ["Muster, Max [501]"], first.steps.last.summary["mitglieder"]
    assert_equal "501", first.need.expected.form["m"]
    assert_match(/Muster, Max/, first.need.hint)

    paste(PLAYER, "cbmemdet.php", a: 1001, m: 501)
    result = run_flow(club: "1001", members: "1")

    assert_nil result.need
    assert_includes result.dry_run[:changes].map { |c| [c.model, c.event] }, ["Player", "create"]
    assert CcProbe::DryRun.unchanged?(result.dry_run)
  end

  test "unbekannter Verein ⇒ Hinweis, kein Trockenlauf" do
    paste(DETAILS.sub("Alt", "Neu"), "cbdet.php", a: 1002)
    result = run_flow(club: "1002")

    assert_match(/unbekannt/, result.hinweise.first)
    assert_nil result.dry_run
  end
end

class CcProbe::ClubFlowPagingTest < ActiveSupport::TestCase
  BASE = CcProbe::ClubFlowTest::BASE

  setup do
    @region = Region.create!(name: "Testverband Paging", shortname: "TSTPG", cc_id: 77, public_cc_url_base: BASE)
    @club = Club.create!(name: "Billard-Club Alt", shortname: "BC Alt", region: @region, cc_id: 1001)
    @pages = {}
  end

  def paste(body, page, request_form: nil, **params)
    expected = CcProbe::PasteClient.expected(URI("#{BASE}#{page}"), ClubCloudPublicClient.form_fields(77, **params))
    @pages[expected.key] = {"status" => 200, "body" => body, "request" => request_form && {"form" => request_form}}
  end

  def members_html(count)
    rows = (1..count).map { |i| "<tr><td><a href='#' onclick='memberPage(#{500 + i})' title='Spieler, Nr#{i}'>x</a></td></tr>" }
    "<article><table class='silver'>#{rows.join}</table></article>"
  end

  def run_flow(**selection) = CcProbe::ClubFlow.new(region: @region, pages: @pages, **selection).run

  test "Mitgliederliste mit eps=10 und 10 Einträgen ⇒ Hinweis, kein Probelauf" do
    paste(CcProbe::ClubFlowTest::LIST, "cbdet.php", eps: 100_000)
    paste(CcProbe::ClubFlowTest::DETAILS, "cbdet.php", a: 1001)
    paste(members_html(10), "cbmemdet.php", request_form: {"eps" => "10", "a" => "1001"}, a: 1001, eps: 100_000, m: 0)

    result = run_flow(club: "1001", members: "1")

    assert(result.hinweise.any? { |h| h.include?("Mitgliederliste abgeschnitten") }, result.hinweise.inspect)
    assert_nil result.dry_run
    assert_nil result.need
  end

  test "5 Mitglieder bei eps=10 ⇒ vollständig, Probelauf läuft" do
    paste(CcProbe::ClubFlowTest::LIST, "cbdet.php", eps: 100_000)
    paste(CcProbe::ClubFlowTest::DETAILS, "cbdet.php", a: 1001)
    paste(members_html(5), "cbmemdet.php", request_form: {"eps" => "10", "a" => "1001"}, a: 1001, eps: 100_000, m: 0)

    result = run_flow(club: "1001", members: "1")

    assert(result.hinweise.none? { |h| h.include?("abgeschnitten") }, result.hinweise.inspect)
    assert_equal "501", result.need.expected.form["m"] # erste Spielerdetailseite – der Probelauf ist unterwegs
  end

  test "Vereinsliste aus der ersten Browser-Ansicht (keine Felder) mit 10 Vereinen ⇒ Hinweis" do
    rows = (1..10).map { |i| "<tr><td><a href='#' onclick='return cp(0,#{2000 + i})' title='V#{i}' class='cc_bluelink'>V#{i}</a></td></tr>" }
    paste("<article><table class='silver'>#{rows.join}</table></article>", "cbdet.php", request_form: {}, eps: 100_000)

    result = run_flow

    assert(result.hinweise.any? { |h| h.include?("Vereinsliste abgeschnitten") }, result.hinweise.inspect)
    assert_equal 10, result.choices.size
  end
end
