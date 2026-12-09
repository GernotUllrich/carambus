# frozen_string_literal: true

require "test_helper"

# Plan 58-02 Task 1: Der Turnier-Scraper holt seine Seiten über eine ersetzbare Stelle (opts[:http_get]).
# Festgehalten wird die heutige Seitenfolge (Details → Meldeliste → Einzelergebnisse → Rangliste) und dass mit
# http_get kein Netzzugriff stattfindet — das CC-Prüftool beantwortet die Abrufe aus eingefügten Seiten.
class Tournament::PublicCcScraperFetchTest < ActiveSupport::TestCase
  fixtures :all

  ID_BASE = 50_310_000

  setup do
    skip_unless_api_server
    @region = regions(:nbv)
    @region.update_column(:public_cc_url_base, "https://ndbv.de/")
    region_cc = RegionCc.find_or_initialize_by(context: "nbv")
    region_cc.assign_attributes(cc_id: 30, region_id: @region.id)
    region_cc.save!
    @season = seasons(:current)
    @tournament = Tournament.create!(id: ID_BASE + 1, title: "Fetch Test Turnier", season: @season, organizer: @region,
      organizer_type: "Region", discipline: disciplines(:carom_3band), state: "registration")
    @requested = []
  end

  def http_get = ->(uri) { @requested << uri.to_s and page_for(uri.to_s) }

  def page_for(url)
    url.include?("sb_meisterschaft") ? detail_html : "<html><body><aside><table class='silver'></table></aside></body></html>"
  end

  def detail_html
    "<html><body><aside><table class='silver'><tr><td>Kürzel</td><td>FT</td></tr></table></aside></body></html>"
  end

  def without_network(&)
    boom = ->(*) { flunk "Netzzugriff trotz http_get" }
    Net::HTTP.stub(:new, boom) do
      Net::HTTP.stub(:get, boom) do
        Net::HTTP.stub(:start, boom) { Version.stub(:http_get_with_ssl_bypass, boom, &) }
      end
    end
  end

  def with_cc_id(cc_id = 870)
    TournamentCc.create!(tournament: @tournament, name: @tournament.title, cc_id: cc_id, context: "nbv", season: @season.name)
    @tournament.reload
  end

  test "alle vier Seiten gehen in fester Reihenfolge an http_get, nie ans Netz" do
    with_cc_id
    without_network { Tournament::PublicCcScraper.call(tournament: @tournament, opts: {http_get: http_get}) }

    base = "https://ndbv.de/sb_%s.php?p=30--#{@season.name}-870----1-100000-"
    assert_equal %w[meisterschaft meldeliste einzelergebnisse einzelrangliste].map { |page| format(base, page) }, @requested
  end

  test "mit tournament_doc entfällt der Detailabruf (drei Seiten)" do
    with_cc_id
    doc = Nokogiri::HTML(detail_html)
    without_network do
      Tournament::PublicCcScraper.call(tournament: @tournament, opts: {http_get: http_get, tournament_doc: doc})
    end

    assert_equal %w[meldeliste einzelergebnisse einzelrangliste], @requested.map { |u| u[/sb_(\w+)\.php/, 1] }
  end

  test "ohne cc_id geht auch der Listenabruf über http_get" do
    without_network { Tournament::PublicCcScraper.call(tournament: @tournament, opts: {http_get: http_get}) }

    assert_equal "https://ndbv.de/sb_meisterschaft.php?p=30--#{@season.name}--0--2-1-100000-", @requested.first
    assert_equal 5, @requested.size
  end
end
