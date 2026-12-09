# frozen_string_literal: true

# CC-Prüftool: der Request, den der Scraper an die CC geschickt hätte. Liga/Verein: POST-Formulare (tm*/cb*);
# Turnier: Dokument-GET (sb_*.php, Befund 09.12.2026: fertiges HTML ohne Ladehülle), form dann {}.
module CcProbe
  ExpectedRequest = Data.define(:method, :url, :form) do
    def content_type = (method == "POST") ? "application/x-www-form-urlencoded" : nil

    # Eindeutiger Schlüssel einer Seite: Methode + URL + sortierte Formularfelder (Werte als String).
    def key = [method, url, form.sort].to_json

    def to_h = {"method" => method, "url" => url, "form" => form, "content_type" => content_type}
  end
end
