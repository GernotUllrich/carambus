# frozen_string_literal: true

# CC-Prüftool, Ablauf Turnier (sb_*.php, Dokument-GET): Details → Meldeliste → Einzelergebnisse → Rangliste.
# Trockenlauf über Tournament::PublicCcScraper mit opts[:http_get] = eingefügte Seiten – nur für Turniere, die
# Carambus schon kennt (tournament_cc.cc_id vorhanden; die Neuanlage läuft über die Meisterschaftsliste).
# Die Links bildet der Ablauf wie der Scraper; weichen sie ab, fordert der Trockenlauf eine andere Seite an (sichtbar).
#
# Auswahl: tournament: <Carambus-ID des Turniers>.
module CcProbe
  class TournamentFlow < Flow
    NBSP = " "
    PAGES = [
      ["meisterschaft", "Details", "In der Meisterschaftsliste das Turnier „%s“ anklicken."],
      ["meldeliste", "Meldeliste", "Beim Turnier „%s“ den Reiter „Meldeliste“ öffnen."],
      ["einzelergebnisse", "Einzelergebnisse", "Beim Turnier „%s“ den Reiter „Ergebnisse“ öffnen."],
      ["einzelrangliste", "Rangliste", "Beim Turnier „%s“ den Reiter „Rangliste“ öffnen."]
    ].freeze

    private

    def walk
      tournaments = known_tournaments
      offer(:tournament, tournaments.map { |t| Choice.new(wert: t.id.to_s, label: label(t)) })
      if tournaments.empty?
        @hinweise << "Carambus kennt für #{region.shortname} in der Saison #{season.name} kein Turnier mit CC-Nummer."
        return
      end
      tournament = tournaments.find { |t| t.id.to_s == @selection[:tournament].to_s } or return
      region_cc = region.region_cc or return @hinweise << "Region #{region.shortname} hat keinen RegionCc-Eintrag."

      base = "#{region.public_cc_url_base}sb_%s.php?p=#{region_cc.cc_id}--#{tournament.season.name}-" \
             "#{tournament.tournament_cc.cc_id}----1-100000-"
      all_read = PAGES.all? do |page, titel, hint|
        step(titel, format(hint, tournament.title)) do
          doc = Nokogiri::HTML(@paste.get(URI(format(base, page))))
          [doc, summary(page, doc, tournament)]
        end
      end
      return unless all_read

      if Carambus.config.carambus_api_url.present?
        @hinweise << "carambus_api_url ist gesetzt (Local-Server-Modus) – der Scraper kehrt dort sofort zurück, kein Trockenlauf."
        return
      end
      dry_run(tournament)
    end

    def known_tournaments
      Tournament.where(organizer: region, season: season).joins(:tournament_cc)
        .where.not(tournament_ccs: {cc_id: nil}).includes(:tournament_cc).order(:date, :title).to_a
    end

    def label(t) = "#{t.title} · #{t.date&.to_date&.strftime("%d.%m.%Y") || "ohne Datum"} [#{t.tournament_cc.cc_id}]"

    def summary(page, doc, tournament)
      case page
      when "meisterschaft" then details_summary(doc, tournament)
      when "einzelergebnisse" then {"zeilen" => data_rows(doc.css("aside table.silver")[1])}
      else {"zeilen" => data_rows(doc.css("aside table.silver table")[0])}
      end
    end

    def details_summary(doc, tournament)
      rows = doc.css("aside table.silver")[0]&.css("tr").to_a
      cell = ->(key) { rows.find { |tr| norm(tr.css("td")[0]&.text) == key }&.css("td")&.[](1) }
      title = norm(cell.call("Turnier")&.text)
      start = cell.call("Datum") && Tournament::PublicCcScraper.parse_start_time(cell.call("Datum").inner_html)
      entries = Tournament::PublicCcScraper.participant_entries(doc)
      if title.present? && title != norm(tournament.title)
        @hinweise << "Seitentitel „#{title}“ ≠ Carambus „#{tournament.title}“: Der Scraper übernimmt den Titel nur bei " \
                     "belegter Umbenennung (gleiches Datum, Listentitel), sonst bricht er ab (cc_id-Drift-Schutz) – " \
                     "„0 Änderungen“ hieße dann nicht „auf dem Stand“."
      end
      {"turnier" => title.presence || "–", "datum" => start&.strftime("%d.%m.%Y %H:%M") || "–",
       "teilnehmerliste" => entries.map { |e| e[:pair] ? e[:pair].join(" / ") : [e[:lname], e[:fname]].compact.join(", ") }}
    end

    def data_rows(table) = table ? table.css("tr").count { |tr| tr.css("td").any? } : 0

    def norm(text) = text.to_s.tr(NBSP, " ").squish

    # Der Scraper fängt jeden StandardError selbst ab, protokolliert ihn und ruft reset_tournament (Ende von #call) –
    # ein Abbruch wäre von außen unsichtbar, und die Folgen des Resets erschienen als „Änderungen“. Deshalb wird
    # reset_tournament nur an DIESER Instanz umhüllt: Die Hülle merkt sich die gerade behandelte Ausnahme ($!) und
    # ruft dann das Original (Verhalten unverändert, alles im zurückgerollten Trockenlauf).
    def dry_run(tournament)
      aborted = []
      tournament.singleton_class.prepend(Module.new do
        define_method(:reset_tournament) do |*args|
          aborted << $! if $!
          super(*args)
        end
      end)
      dry do
        Tournament::PublicCcScraper.call(tournament: tournament, opts: {http_get: @paste.method(:get)})
        :fertig
      end
      aborted.each do |e|
        raise e if e.is_a?(NeedPage)

        @steps << Step.new(titel: "Trockenlauf", expected: nil, summary: nil,
          fehler: "Scraper brach ab (#{e.class.name}: #{e.message}) – danach lief reset_tournament; " \
                  "die Änderungen unten stammen vom Reset, nicht von der CC.")
      end
    rescue NeedPage
      raise
    rescue => e
      @steps << Step.new(titel: "Trockenlauf", expected: nil, summary: nil, fehler: "#{e.class.name}: #{e.message}")
    end
  end
end
