# frozen_string_literal: true

# Sperre aller automatisierten ClubCloud-Zugriffe der Authority.
#
# Der Betreiber der ClubCloud hat am 2026-12-08 verlangt, alle automatisierten Abrufe einzustellen; eine
# Wiederaufnahme setzt seine ausdrückliche Freigabe voraus. Die Cron-Jobs allein reichen dafür nicht: über
# VersionsController (scrape_upcoming_tournaments, Turnier/Verein/Liga neu laden) lassen Regional-Server die
# Authority jederzeit scrapen, dazu die Admin-Knöpfe in Regions-/TournamentsController. Die ~40 Net::HTTP-Stellen
# einzeln abzusichern wäre lückenanfällig — gesperrt wird darum beim Verbindungsaufbau (Net::HTTP#connect), durch
# den jeder Abruf muss (Net::HTTP.get, get_response, start, #request).
#
# Wirkt nur auf der Authority (nicht local_server?). Regional-/Location-Server greifen nur im Auftrag ihrer
# Turnierleiter mit deren Zugang zu (Ergebnis-Upload) — nicht Gegenstand der Aufforderung.
# Der MCP-Server bleibt vorerst offen (Entscheidung des Betreibers 2026-12-08): bin/mcp-server setzt
# CLUB_CLOUD_ACCESS=allowed. In Tests aus, außer ein Test schaltet sie gezielt ein.
#
# Wieder öffnen (erst nach Freigabe): ENV CLUB_CLOUD_ACCESS=allowed für den jeweiligen Prozess.
module ClubCloudGuard
  class Blocked < StandardError; end

  # öffentliche Verbandsseiten (Region::SHORTNAMES_CC) laufen auf eigenen Domains; die Admin-Seiten auf
  # <hash>.club-cloud.de. billard-thueringen.de: TBV-CC vor dem LigaManager-Cutover (region_ccs.base_url).
  EXTRA_HOSTS = %w[billard-thueringen.de].freeze

  mattr_accessor :forced # nil = automatisch; true/false nur für Tests

  def self.active?
    return forced unless forced.nil?
    return false if Rails.env.test?
    return false if ENV["CLUB_CLOUD_ACCESS"] == "allowed"

    !ApplicationRecord.local_server?
  end

  def self.blocked_host?(host)
    host = host.to_s.downcase.delete_prefix("www.")
    return true if host == "club-cloud.de" || host.end_with?(".club-cloud.de")

    cc_hosts.include?(host)
  end

  def self.cc_hosts
    @cc_hosts ||= (Region::SHORTNAMES_CC.values.map { |url| URI(url).host.delete_prefix("www.") } + EXTRA_HOSTS).to_set
  end

  module NetHttpPatch
    private

    def connect
      if ClubCloudGuard.active? && ClubCloudGuard.blocked_host?(address)
        Rails.logger.warn "[ClubCloudGuard] Zugriff auf #{address} gesperrt (automatisierte CC-Abrufe ausgesetzt)"
        raise ClubCloudGuard::Blocked, "ClubCloud-Zugriff ausgesetzt (#{address}) — Freigabe durch den CC-Betreiber nötig"
      end
      super
    end
  end
end

Net::HTTP.prepend(ClubCloudGuard::NetHttpPatch)
