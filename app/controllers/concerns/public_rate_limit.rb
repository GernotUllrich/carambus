# frozen_string_literal: true

# Bremse für anonymes Massen-Abrufen der öffentlichen Datenseiten (index/show).
#
# Zusage an den ClubCloud-Betreiber (2026-12-08): Carambus soll nicht zum Umweg werden, um CC-Daten trotz der
# CC-Kontingente massenhaft abzugreifen. Menschen merken davon nichts (60 Seiten/Minute je IP); ein Scraper, der alle
# ~70 000 Spieler abrufen will, braucht damit > 19 Stunden.
#
# Nicht gebremst: angemeldete Nutzer; Anfragen aus dem LAN/localhost (Vereins-Raspis, Scoreboards — topologie-
# basiertes Modell); alles, was diesen Concern nicht einbindet (Sync/VersionsController, /api, Reflexes,
# ActionCable, Devise, Locations = Scoreboard-Seiten). Darum bewusst NICHT im ApplicationController.
#
# Grenzwert per carambus.yml `public_rate_limit_per_minute` überschreibbar. Zähler im Rails.cache (Prod: FileStore
# in shared/tmp/cache, von allen Puma-Workern geteilt).
module PublicRateLimit
  extend ActiveSupport::Concern

  DEFAULT_PER_MINUTE = 60

  # Tests setzen einen eigenen MemoryStore (Test-Env hat :null_store, der nie zählt).
  mattr_accessor :store

  # rate_limit legt den Store beim Laden der Klasse fest; der Proxy löst ihn erst je Anfrage auf.
  class StoreProxy
    def increment(...) = (PublicRateLimit.store || Rails.cache).increment(...)
  end

  def self.per_minute
    Integer(Carambus.config.try(:public_rate_limit_per_minute).presence || DEFAULT_PER_MINUTE)
  rescue ArgumentError, TypeError
    DEFAULT_PER_MINUTE
  end

  included do
    rate_limit to: PublicRateLimit.per_minute, within: 1.minute,
      only: %i[index show],
      unless: :public_rate_limit_exempt?,
      store: StoreProxy.new,
      with: -> { public_rate_limit_exceeded }
  end

  private

  def public_rate_limit_exempt?
    return true if current_user.present?

    ip = IPAddr.new(request.remote_ip)
    ip.private? || ip.loopback? || ip.link_local?
  rescue IPAddr::InvalidAddressError
    false
  end

  def public_rate_limit_exceeded
    Rails.logger.warn "[PublicRateLimit] ip=#{request.remote_ip} path=#{request.fullpath}"
    response.set_header("Retry-After", "60")
    render plain: I18n.t("public_rate_limit.too_many_requests"), status: :too_many_requests
  end
end
