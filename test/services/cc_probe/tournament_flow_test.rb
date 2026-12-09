# frozen_string_literal: true

require "test_helper"

# Ablauf Turnier des CC-Prüftools (Plan 58-02): Details → Meldeliste → Einzelergebnisse → Rangliste als Dokument-GET,
# Trockenlauf über Tournament::PublicCcScraper mit opts[:http_get] = eingefügte Seiten.
class CcProbe::TournamentFlowTest < ActiveSupport::TestCase
  fixtures :all

  BASE = "https://ndbv.de/"

  setup do
    @region = regions(:nbv)
    @region.update_column(:public_cc_url_base, BASE)
    region_cc = RegionCc.find_or_initialize_by(context: "nbv")
    region_cc.assign_attributes(cc_id: 30, region_id: @region.id)
    region_cc.save!
    @season = Season.current_season
    @tournament = Tournament.create!(id: 50_320_001, title: "Probe-Pokal", shortname: "ALT", season: @season,
      organizer: @region, organizer_type: "Region", discipline: disciplines(:carom_3band), state: "registration")
    TournamentCc.create!(tournament: @tournament, name: @tournament.title, cc_id: 870, context: "nbv", season: @season.name)
    @pages = {}
  end

  def url(page) = "#{BASE}sb_#{page}.php?p=30--#{@season.name}-870----1-100000-"

  def paste(page, body)
    @pages[CcProbe::PasteClient.expected_get(URI(url(page))).key] = {"status" => 200, "body" => body}
  end

  def detail(title: "Probe-Pokal", kuerzel: "NEU")
    <<~HTML
      <html><body><aside><table class="silver">
        <tr><td>Turnier</td><td>#{title}</td></tr>
        <tr><td>Kürzel</td><td>#{kuerzel}</td></tr>
      </table>
      <div class="stanne"><table class="silver"><tr><th>TEILNEHMERLISTE</th></tr>
        <tr><th>Nr</th><th></th><th>Name</th></tr>
        <tr><td>1</td><td></td><td><strong>Muster, Max</strong><br>BC Alt</td></tr></table></div>
      </aside></body></html>
    HTML
  end

  EMPTY = "<html><body><aside><table class='silver'></table></aside></body></html>"

  def paste_all(**detail_opts)
    paste("meisterschaft", detail(**detail_opts))
    %w[meldeliste einzelergebnisse einzelrangliste].each { |page| paste(page, EMPTY) }
  end

  def run_flow(**selection)
    boom = ->(*) { flunk "Netzzugriff im Prüftool" }
    Net::HTTP.stub(:new, boom) do
      Net::HTTP.stub(:get, boom) do
        Net::HTTP.stub(:start, boom) do
          Version.stub(:http_get_with_ssl_bypass, boom) do
            CcProbe::TournamentFlow.new(region: @region, pages: @pages, season: @season, **selection).run
          end
        end
      end
    end
  end

  test "Auswahl: bekannte Turniere mit CC-Nummer; nach Wahl wird die Detailseite als GET angefordert" do
    result = run_flow
    assert_includes result.choices.map(&:wert), @tournament.id.to_s
    assert_match(/Probe-Pokal .* \[870\]/, result.choices.find { |c| c.wert == @tournament.id.to_s }.label)
    assert_nil result.need

    result = run_flow(tournament: @tournament.id.to_s)
    assert_equal "GET", result.need.expected.method
    assert_equal url("meisterschaft"), result.need.expected.url
    assert_equal({}, result.need.expected.form)
    assert_match(/Meisterschaftsliste.*Probe-Pokal/, result.need.hint)
  end

  test "Seiten nacheinander; Kennzahlen der Detailseite" do
    paste("meisterschaft", detail)
    result = run_flow(tournament: @tournament.id.to_s)

    assert_equal url("meldeliste"), result.need.expected.url
    assert_match(/Reiter „Meldeliste“/, result.need.hint)
    summary = result.steps.first.summary
    assert_equal "Probe-Pokal", summary["turnier"]
    assert_equal 1, summary["teilnehmerliste"].size
  end

  test "alle Seiten: Trockenlauf zeigt Änderungen, DB danach unverändert" do
    skip_unless_api_server
    paste_all
    result = run_flow(tournament: @tournament.id.to_s)

    assert_nil result.need
    assert_equal %w[Details Meldeliste Einzelergebnisse Rangliste], result.steps.map(&:titel)
    assert result.dry_run, result.steps.map(&:fehler).inspect
    change = result.dry_run[:changes].find { |c| c.model == "Tournament" && c.event == "update" }
    assert_equal %w[ALT NEU], change.fields["shortname"]
    assert CcProbe::DryRun.unchanged?(result.dry_run)
    assert_equal "ALT", @tournament.reload.shortname
  end

  test "abweichender Seitentitel ⇒ Hinweis statt stillem „auf dem Stand“" do
    paste("meisterschaft", detail(title: "Fremdes Turnier"))
    result = run_flow(tournament: @tournament.id.to_s)

    assert result.hinweise.any? { |h| h.include?("Fremdes Turnier") && h.include?("cc_id-Drift") }
  end

  test "Scraper bricht ab ⇒ Fehler-Schritt „Trockenlauf“, kein Absturz" do
    skip_unless_api_server
    @tournament.tournament_cc.update_column(:name, "Anderer Listentitel")
    paste_all
    result = run_flow(tournament: @tournament.id.to_s)

    step = result.steps.find { |s| s.titel == "Trockenlauf" }
    assert step, "Abbruch muss sichtbar sein (der Scraper fängt ihn selbst ab und ruft reset_tournament)"
    assert_match(/Fatal mismatch.*reset_tournament/, step.fehler)
    assert CcProbe::DryRun.unchanged?(result.dry_run)
  end

  test "fehlende Seite im Trockenlauf wird nicht vom Scraper verschluckt" do
    skip_unless_api_server
    paste_all
    flow = CcProbe::TournamentFlow.new(region: @region, pages: @pages, season: @season, tournament: @tournament.id.to_s)
    missing = CcProbe::NeedPage.new(CcProbe::PasteClient.expected_get(URI("#{BASE}sb_x.php")))
    paste_client = flow.instance_variable_get(:@paste)
    paste_client.define_singleton_method(:get) do |uri|
      raise missing if uri.to_s.include?("einzelrangliste") && caller.any?(/public_cc_scraper/)

      super(uri)
    end

    result = flow.run
    assert_equal missing.expected, result.need&.expected
    assert_equal "ALT", @tournament.reload.shortname
  end
end
