# frozen_string_literal: true

# CC-Prüftool: liest die eingefügten Response-Header (DevTools „Copy response headers" oder abgetippt) und prüft
# Status und Content-Type. Die Drossel-Header (X-WS-RateLimit-*, Retry-After) werden nur angezeigt.
module CcProbe
  module ResponseCheck
    Parsed = Data.define(:status, :headers)

    DROPPED_HEADERS = %w[set-cookie cookie authorization].freeze
    REDACTED_HEADERS = %w[x-cc-view-token].freeze
    # GET-Antwort der CC seit ~09.12.2026: nur ein Ladeskript, die Seite selbst kommt per fetch-POST (X-CC-View).
    # Echte Seiten tragen dasselbe Skript im Modus "navigate" (fängt Klicks ab) – erkennbar ist die Hülle nur am
    # Modus "restore"/"bridge" bzw. am <noscript>-Text (gemessen 09.12.: Hülle 13,7 KB, Seiten ~123 KB).
    SHELL_PATTERN = /\}\)\(\{"mode":"(?:restore|bridge)"|Für diese Ansicht muss JavaScript aktiviert sein/
    RATE_HEADERS = /\A(x-ws-ratelimit-|x-ratelimit-|retry-after\z)/
    STATUS_TEXT = {
      403 => "Seite gesperrt oder umgestellt (so kündigte sich 11/2026 der Umzug von sb_spielplan.php an)",
      404 => "Seite nicht gefunden",
      410 => "Seite entfernt (so verschwand 11/2026 verein-details.php)",
      429 => "gedrosselt – langsamer klicken (die CC zählt Abrufe je Anschluss)"
    }.freeze

    module_function

    # status_override: Statusfeld des Formulars (Chrome kopiert die Statuszeile nicht immer mit).
    def parse_headers(text, status_override: nil)
      status = nil
      headers = {}
      text.to_s.each_line do |line|
        line = line.strip
        next if line.empty?

        if (m = line.match(%r{\AHTTP/[\d.]+\s+(\d{3})}))
          status = m[1].to_i
        elsif (m = line.match(/\A:status:\s*(\d{3})/))
          status = m[1].to_i
        elsif (m = line.match(/\A([^:\s][^:]*):\s?(.*)\z/))
          name = m[1].strip.downcase
          next if DROPPED_HEADERS.include?(name)

          headers[name] = REDACTED_HEADERS.include?(name) ? RequestCheck::REDACTED : m[2].strip
        end
      end
      Parsed.new(status: status_override.presence&.to_i || status || 200, headers: headers)
    end

    def shell?(body) = body.to_s.match?(SHELL_PATTERN)

    def check(parsed, body: nil)
      findings = []
      if shell?(body)
        findings << Finding.new(merkmal: "Body", status: :fehler, erwartet: "die CC-Seite",
          gefunden: "Ladehülle (JS) – das ist der Dokument-GET. In den DevTools den POST mit Header X-CC-View " \
                    "nehmen (Filter Fetch/XHR): beim Klick kommt er vor dem GET, beim Laden/Neuladen direkt danach.")
      end
      findings << Finding.new(merkmal: "Status", erwartet: 200, gefunden: parsed.status,
        status: (parsed.status == 200) ? :ok : :fehler)
      if (text = STATUS_TEXT[parsed.status])
        findings << Finding.new(merkmal: "Bedeutung", status: :info, erwartet: "–", gefunden: text)
      end
      content_type = parsed.headers["content-type"]
      if content_type
        findings << Finding.new(merkmal: "Content-Type", erwartet: "text/html", gefunden: content_type,
          status: content_type.start_with?("text/html") ? :ok : :fehler)
      end
      parsed.headers.select { |name, _| name.match?(RATE_HEADERS) || name.start_with?("x-cc-view") }.each do |name, value|
        findings << Finding.new(merkmal: name, status: :info, erwartet: "–", gefunden: value)
      end
      findings
    end
  end
end
