# frozen_string_literal: true

require "test_helper"

# 57-01: anonyme Massenabrufe der öffentlichen Datenseiten bremsen (Zusage an den ClubCloud-Betreiber).
class PublicRateLimitTest < ActionDispatch::IntegrationTest
  PUBLIC_IP = "203.0.113.7" # TEST-NET-3
  OTHER_IP = "198.51.100.9"
  LIMIT = PublicRateLimit::DEFAULT_PER_MINUTE

  setup { PublicRateLimit.store = ActiveSupport::Cache::MemoryStore.new }
  teardown { PublicRateLimit.store = nil }

  def hit(path, ip: PUBLIC_IP, times: 1)
    times.times { get path, env: {"REMOTE_ADDR" => ip} }
    response
  end

  test "anonym: bis zum Limit 200, danach 429 mit Retry-After und Hinweistext" do
    hit(seasons_path, times: LIMIT)
    assert_response :success

    hit(seasons_path)
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
    assert_match "Zu viele Anfragen", response.body
  end

  # Prod nutzt den FileStore (cache_store nicht gesetzt) — dort muss increment ab dem ersten Aufruf zählen.
  test "zählt auch mit dem FileStore (Prod-Cache)" do
    Dir.mktmpdir do |dir|
      PublicRateLimit.store = ActiveSupport::Cache::FileStore.new(dir)
      hit(seasons_path, times: LIMIT + 1)
      assert_response :too_many_requests
    end
  end

  test "Zähler je IP getrennt" do
    hit(seasons_path, times: LIMIT + 1)
    assert_response :too_many_requests
    hit(seasons_path, ip: OTHER_IP)
    assert_response :success
  end

  test "show zählt mit, andere Aktionen nicht" do
    season = Season.first || Season.create!(name: "2025/2026")
    hit(season_path(season), times: LIMIT + 1)
    assert_response :too_many_requests
  end

  test "angemeldete Nutzer werden nie gebremst" do
    sign_in users(:valid)
    hit(seasons_path, times: LIMIT + 5)
    assert_response :success
  end

  test "LAN und localhost werden nie gebremst (Vereins-Raspis, Scoreboards)" do
    hit(seasons_path, ip: "192.168.1.50", times: LIMIT + 5)
    assert_response :success
    hit(seasons_path, ip: "127.0.0.1", times: LIMIT + 5)
    assert_response :success
  end

  test "Sync-Endpunkte binden den Concern nicht ein" do
    hit(last_version_versions_path, times: LIMIT + 5)
    refute_equal 429, response.status
    refute VersionsController.include?(PublicRateLimit)
    refute LocationsController.include?(PublicRateLimit), "Locations = Scoreboard-Seiten"
    refute ApplicationController.include?(PublicRateLimit)
  end
end
