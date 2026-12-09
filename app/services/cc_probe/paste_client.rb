# frozen_string_literal: true

# CC-Prüftool (Phase 58): „Der Scraper fragt, du holst."
#
# Ersetzt das Netz des ClubCloudPublicClient (`http:`-Callable). Jede Anfrage des echten Scrapers wird nur aus den
# Seiten beantwortet, die der Betreiber im eigenen Browser geholt und eingefügt hat. Fehlt eine Seite, bricht der
# Lauf mit NeedPage ab — die Ausnahme trägt den Request, den der Scraper geschickt hätte; das Tool bietet ihn als
# nächste Test-URL an. Kein Netzverkehr: Carambus ruft die CC hier nie selbst ab (CC-Stopp seit 2026-12-08).
module CcProbe
  class PasteClient
    attr_reader :served, :last_body

    # pages: {key => {"status" => 200, "body" => "<html>…"}} (Schlüssel siehe ExpectedRequest#key)
    def initialize(pages)
      @pages = pages
      @served = []
    end

    def self.expected(uri, form)
      ExpectedRequest.new(method: "POST", url: uri.to_s,
        form: form.to_h.to_h { |k, v| [k.to_s, v.to_s] })
    end

    # Signatur wie ClubCloudPublicClient#post_form: (uri, form) → [code, body]
    def call(uri, form)
      expected = self.class.expected(uri, form)
      page = @pages[expected.key] or raise NeedPage.new(expected)

      @served << expected unless @served.include?(expected)
      @last_body = page["body"].to_s
      [page["status"].to_i, @last_body]
    end

    def self.expected_get(uri) = ExpectedRequest.new(method: "GET", url: uri.to_s, form: {})

    # Signatur wie Tournament::PublicCcScraper opts[:http_get]: (uri) → html
    def get(uri)
      expected = self.class.expected_get(uri)
      page = @pages[expected.key] or raise NeedPage.new(expected)

      @served << expected unless @served.include?(expected)
      @last_body = page["body"].to_s
    end

    # Formularfelder, die der Browser für diese Seite tatsächlich geschickt hat (aus dem eingefügten cURL), oder nil.
    def observed_form(expected) = @pages.dig(expected.key, "request", "form")

    # Echter Client mit diesem Netz-Ersatz; kein Warten (MIN_INTERVAL/429-Pause), es gibt kein Netz.
    def client_for(region)
      ClubCloudPublicClient.new(base_url: region.public_cc_url_base, fed_id: region.cc_id, http: self, sleeper: ->(_) {})
    end
  end
end
