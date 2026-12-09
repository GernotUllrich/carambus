# frozen_string_literal: true

# CC-Prüftool: der Request, den der Scraper an die CC geschickt hätte (alle CC-Seiten des Scrapers sind POST-Formulare).
module CcProbe
  ExpectedRequest = Data.define(:method, :url, :form) do
    def content_type = "application/x-www-form-urlencoded"

    # Eindeutiger Schlüssel einer Seite: Methode + URL + sortierte Formularfelder (Werte als String).
    def key = [method, url, form.sort].to_json

    def to_h = {"method" => method, "url" => url, "form" => form, "content_type" => content_type}
  end
end
