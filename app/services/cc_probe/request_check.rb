# frozen_string_literal: true

require "shellwords"

# CC-Prüftool: vergleicht den im Browser beobachteten Request („Copy as cURL" aus den DevTools) mit dem Request,
# den der Scraper geschickt hätte. Cookie und Authorization werden beim Einlesen verworfen und nie gespeichert.
#
# Seit ~09.12.2026 liefert die CC Seiten nur noch per JS-fetch (Header X-CC-View) mit einem sitzungsgebundenen
# View-Token: `render` trägt die Formularfelder (p=…), `restore` (Neuladen) nur `_cc_view=<Token>` – dort steckt die
# Ansicht im Token, fehlende Felder sind dann kein Fehler. Token-Werte werden geschwärzt (nie in der Ablage).
module CcProbe
  module RequestCheck
    DROPPED_HEADERS = %w[cookie authorization].freeze
    DATA_FLAGS = %w[-d --data --data-raw --data-binary --data-ascii --data-urlencode].freeze
    HEADER_FLAGS = %w[-H --header].freeze
    COOKIE_FLAGS = %w[-b --cookie].freeze
    ARG_FLAGS = %w[-u --user -o --output].freeze
    TOKEN_FIELD = "_cc_view"
    REDACTED = "[Token – nicht gespeichert]"

    Parsed = Data.define(:method, :url, :headers, :form)

    module_function

    def parse_curl(text)
      words = Shellwords.split(text.to_s.gsub(/\\\r?\n/, " ").gsub(/\^\r?\n/, " "))
      raise ArgumentError, "kein curl-Befehl" unless words.first == "curl"

      url = nil
      method = nil
      headers = {}
      data = []
      args = words.drop(1)
      until args.empty?
        word = args.shift
        case word
        when *HEADER_FLAGS
          name, value = args.shift.to_s.split(":", 2)
          name = name.to_s.strip.downcase
          headers[name] = value.to_s.strip unless DROPPED_HEADERS.include?(name)
        when *DATA_FLAGS then data << args.shift.to_s
        when "-X", "--request" then method = args.shift.to_s.upcase
        when "-A", "--user-agent" then headers["user-agent"] = args.shift.to_s
        when "-e", "--referer" then headers["referer"] = args.shift.to_s
        when *COOKIE_FLAGS, *ARG_FLAGS then args.shift # Cookies verwerfen, übrige Argumente überspringen
        else
          url = word if word.start_with?("http://", "https://")
        end
      end
      raise ArgumentError, "keine URL im curl-Befehl" if url.nil?

      method ||= data.any? ? "POST" : "GET"
      form = data.any? ? Rack::Utils.parse_query(data.join("&")).transform_values { |v| Array(v).last.to_s } : {}
      form[TOKEN_FIELD] = REDACTED if form.key?(TOKEN_FIELD)
      Parsed.new(method: method, url: url, headers: headers, form: form)
    end

    def compare(expected, parsed)
      findings = []
      findings << finding("Methode", expected.method, parsed.method)
      exp_uri = URI(expected.url)
      got_uri = URI(parsed.url)
      findings << finding("URL", "#{exp_uri.host}#{exp_uri.path}", "#{got_uri.host}#{got_uri.path}")
      if got_uri.query.present?
        findings << Finding.new(merkmal: "URL-Parameter", status: :info, erwartet: "–", gefunden: got_uri.query)
      end
      content_type = parsed.headers["content-type"].to_s
      findings << Finding.new(merkmal: "Content-Type", erwartet: expected.content_type, gefunden: content_type.presence || "–",
        status: content_type.start_with?(expected.content_type) ? :ok : :fehler)
      view = parsed.headers["x-cc-view"]
      restore = view == "restore" && parsed.form.key?(TOKEN_FIELD)
      findings << Finding.new(merkmal: "X-CC-View", status: :info, erwartet: "–",
        gefunden: view || "fehlt – vermutlich der Dokument-GET statt des fetch-POST der CC")
      expected.form.each do |name, value|
        got = parsed.form[name]
        in_token = got.nil? && restore
        status = if got == value
          :ok
        else
          (in_token ? :info : :fehler)
        end
        gefunden = if in_token
          "steckt im View-Token (restore)"
        else
          got || "fehlt"
        end
        findings << Finding.new(merkmal: "Feld #{name}", erwartet: value, status: status, gefunden: gefunden)
      end
      (parsed.form.keys - expected.form.keys).each do |name|
        findings << Finding.new(merkmal: "Feld #{name}", status: :info, erwartet: "–", gefunden: parsed.form[name])
      end
      findings
    end

    def finding(merkmal, erwartet, gefunden)
      Finding.new(merkmal: merkmal, erwartet: erwartet, gefunden: gefunden, status: (erwartet == gefunden) ? :ok : :fehler)
    end
  end
end
