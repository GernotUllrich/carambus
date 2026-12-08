# frozen_string_literal: true

require "test_helper"

# Sperre der automatisierten ClubCloud-Zugriffe (config/initializers/club_cloud_guard.rb).
class ClubCloudGuardTest < ActiveSupport::TestCase
  teardown { ClubCloudGuard.forced = nil }

  test "ClubCloud-Hosts: öffentliche Verbandsdomains und Admin-Subdomains" do
    assert ClubCloudGuard.blocked_host?("ndbv.de")
    assert ClubCloudGuard.blocked_host?("www.billard-bvbw.de")
    assert ClubCloudGuard.blocked_host?("e12112e2454d41f1824088919da39bc0.club-cloud.de")
    assert ClubCloudGuard.blocked_host?("billard-thueringen.de")
  end

  test "andere Quellen bleiben offen" do
    refute ClubCloudGuard.blocked_host?("bbv-billard.liga.nu")
    refute ClubCloudGuard.blocked_host?("ligen.billard.center")
    refute ClubCloudGuard.blocked_host?("files.umb-carom.org")
    refute ClubCloudGuard.blocked_host?("evil-club-cloud.de")
  end

  test "aktiv: Verbindung zu einem CC-Host wird vor dem Aufbau abgelehnt" do
    ClubCloudGuard.forced = true
    http = Net::HTTP.new("ndbv.de", 443)
    assert_raises(ClubCloudGuard::Blocked) { http.send(:connect) }
  end

  # WebMock/VCR fangen Requests sonst vor connect ab; die Sperre greift vor dem TCP-Aufbau — es verlässt nichts
  # die Maschine.
  test "aktiv: auch der übliche Weg Net::HTTP.get" do
    ClubCloudGuard.forced = true
    VCR.turned_off do
      WebMock.allow_net_connect!
      assert_raises(ClubCloudGuard::Blocked) { Net::HTTP.get(URI("https://ndbv.de/sb_spielplan.php")) }
    ensure
      WebMock.disable_net_connect!(allow_localhost: true, allow: %w[chromedriver.storage.googleapis.com api.stripe.com rails-app selenium]) # wie test_helper
    end
  end

  test "Schalter: nur auf der Authority, MCP/Freigabe per ENV, nie in Tests" do
    refute ClubCloudGuard.active?, "in Tests standardmäßig aus"

    Rails.env.stub(:test?, false) do
      ApplicationRecord.stub(:local_server?, false) do
        assert ClubCloudGuard.active?
        ENV["CLUB_CLOUD_ACCESS"] = "allowed"
        refute ClubCloudGuard.active?
      ensure
        ENV.delete("CLUB_CLOUD_ACCESS")
      end
      ApplicationRecord.stub(:local_server?, true) { refute ClubCloudGuard.active? }
    end
  end
end
