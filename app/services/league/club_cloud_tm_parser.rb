# frozen_string_literal: true

# Parser der neuen ClubCloud-Liga-Seiten (POST, seit 28./29.11.2026 regionsweise; alte sb_spielplan.php → 403).
#
#   tmpla.php  (leer)                  → Liga-Liste + Detail der ersten Liga          → parse_overview / parse_league
#   tmpla.php  p=<f>|0|<Saison>|<Liga> → Liga: Kopf, Tabelle, Spielplan, Berichts-IDs  → parse_league
#   tmpla.php  p=…|<Liga>|<Staffel>    → eine Staffel (ohne Staffel-Feld: der erste Reiter) → parse_league
#   tmtea.php  p=<f>-0-<Saison>-<Liga>-0-<Team> → Kader (Verein, Spieler mit DBU-Nr.)  → parse_team
#   tmrep.php  p=…|<Bericht>&pdf=1     → Spielbericht als PDF                          → parse_report_pdf
#
# Reine Funktionen: kein Netz, keine DB. p-Werte werden aus den Formularen übernommen, nie gebaut — die
# Trenner unterscheiden sich je Seite (`|` bzw. `-`). Jede Antwort ohne erwartete Struktur wirft
# UnexpectedPage: eine Fehlerseite darf nie als „keine Ligen/Partien/Spieler" ankommen.
# Kontaktdaten (Mobil, Tel., E-Mail) der Kaderseite werden bewusst nicht gelesen.
# Feldzuordnung und Herkunft der Test-Fixtures: test/fixtures/html/cc_tm/README.md.
module League::ClubCloudTmParser
  class UnexpectedPage < StandardError; end

  # group: Teil der Wettbewerbszeile nach der Sparte („Pool - PBVM" ⇒ "PBVM"); unterscheidet gleichnamige Ligen
  # zweier Unterverbände in einer LV-Liste (BLMR: Verbandsliga PBVRW 570 / PBVM 591).
  LeagueEntry = Data.define(:cc_id, :name, :shortname, :staffeln, :teams, :branch, :group, :p)
  Overview = Data.define(:seasons, :leagues, :first_league)
  Standing = Data.define(:rank, :team_name, :team_cc_id, :played, :points, :diff, :partien)
  Team = Data.define(:cc_id, :name, :club_cc_id, :p)
  PartyRow = Data.define(:round_name, :day_seqno, :date, :team_a_name, :team_b_name,
    :club_a_cc_id, :club_b_cc_id, :result, :report_cc_id, :report_p, :remarks)
  # Plan 56-04b: Staffel-Reiter im Kopf (Zeile „Staffel“). cc_id2 = 5. Feld des p, identisch mit dem cc_id2 des
  # alten GET-Wegs (NBV 362: 12/13, BVBW 162: 153–163). active = die Staffel, die diese Seite zeigt.
  Staffel = Data.define(:cc_id2, :name, :p, :active)
  LeaguePage = Data.define(:name, :competition, :branch, :standings, :teams, :parties, :source, :staffeln)
  Member = Data.define(:name, :dbu_nr, :status, :rank)
  TeamPage = Data.define(:name, :club_cc_id, :members)
  Game = Data.define(:round_name, :seqno, :discipline, :pos_a, :player_a, :score_a, :score_b, :player_b, :pos_b,
    :points_a, :points_b, :innings_a, :avg_a, :hs_a, :innings_b, :avg_b, :hs_b)
  Report = Data.define(:party_no, :team_a_name, :team_b_name, :result, :date, :host_team_name,
    :location_name, :location_street, :location_town, :match_points, :games)

  # PDF-Disziplinkürzel → Name, wie ihn der alte Parser im PartyGame-Namen führt („Spiel 1::Dreiband groß").
  # Unbekanntes Kürzel ⇒ UnexpectedPage (nie raten: falsche Disziplin verfälscht GamePlan und Rangliste).
  DISCIPLINES = {
    "Dreiband (gr)" => "Dreiband groß"
  }.freeze

  module_function

  def parse_overview(html)
    doc = doc_for(html)
    table = find_table!(doc, "Übersicht", /\ALiga\s*Kürzel\s*Staffeln\s*Teams\z/)
    leagues = []
    group = nil
    table.css("> tr").each do |tr|
      if (th = tr.at_css("> th[colspan]")) && th.text =~ /Wettbewerb:\s*(.+)/
        group = $1.strip
        next
      end
      tds = tr.css("> td")
      next if tds.size < 4 || !(button = tds[0].at_css("button[form]"))

      p = form_p(doc, button, "tmpla.php")
      leagues << LeagueEntry.new(
        cc_id: p_field(p, 3), name: button.text.strip, shortname: tds[1].text.strip,
        staffeln: tds[2].text.strip.to_i, teams: tds[3].text.strip.to_i,
        branch: group.to_s.split(/\s+-\s+/).first&.strip, group: group.to_s.split(/\s+-\s+/, 2)[1]&.strip.presence, p: p
      )
    end
    raise UnexpectedPage, "Übersicht: keine Ligen in der Liga-Liste" if leagues.empty?

    seasons = doc.css("select[name=s] option").map { |o| o["value"].to_s.strip }.reject(&:empty?)
    Overview.new(seasons: seasons, leagues: leagues, first_league: parse_league(doc))
  end

  def parse_league(html)
    doc = doc_for(html)
    require_heading!(doc, "Liga-Seite", /SPIELPLAN/)
    # Kopf: „Dachverband" (DBU) bzw. „Verband" (Landesverbände). „Quelle" = Liga wird von einem anderen
    # Verband geführt und hier nur gespiegelt (z. B. DBU-Bundesliga in der NBV-Liste, eigene NBV-cc_id).
    head_table = find_table!(doc, "Liga-Seite (Kopf)", /\A(Dachverband|Verband)\b/)
    head = key_values(head_table)
    competition = head["Wettbewerb"] or raise UnexpectedPage, "Liga-Seite: Kopf ohne Wettbewerb"
    name = head["Liga"] or raise UnexpectedPage, "Liga-Seite: Kopf ohne Liga"

    source = head["Quelle"].presence
    branch = competition.split(":").first.strip
    staffeln = parse_staffeln(doc, head_table)
    # Gespiegelte Liga: Rumpf hat ein anderes Zeilenformat (ohne Berichtsformulare) und gehört dem Quell-Verband —
    # nicht lesen. Verbraucher müssen `source` prüfen, bevor sie die (leeren) Listen verwenden.
    if source
      return LeaguePage.new(name: name, competition: competition, branch: branch,
        standings: [], teams: [], parties: [], source: source, staffeln: staffeln)
    end

    # Team-Links (tmteapla) stehen nur in der Tabelle. Ohne Tabelle kommen Teams und Vereine aus dem Spielplan
    # (Name + Wappen), nur die Team-cc_id fehlt dann.
    standings = parse_standings(doc)
    LeaguePage.new(
      name: name, competition: competition, branch: branch,
      standings: standings, teams: standings.empty? ? [] : parse_teams(doc), parties: parse_schedule(doc), source: nil,
      staffeln: staffeln
    )
  end

  def parse_team(html)
    doc = doc_for(html)
    heading = require_heading!(doc, "Kader", /\AMANNSCHAFT \d{4}\/\d{4} - (.+)\z/)
    club_form = doc.css("form[action='cbdet.php']").find { |f| f.at_css("input[name=a]") }
    raise UnexpectedPage, "Kader: kein Vereinsformular (cbdet a=)" unless club_form

    members = doc.css("button[form]").filter_map do |button|
      next if button.text.strip.empty?

      form = doc.at_css("form##{button["form"]}")
      next unless form && form["action"] == "cbmemsta.php"

      [button.text.strip, form.at_css("input[name=m]")["value"].to_i]
    end.uniq.map do |name, dbu_nr|
      status, rank = member_details(doc, name)
      Member.new(name: name, dbu_nr: dbu_nr, status: status, rank: rank)
    end
    raise UnexpectedPage, "Kader: keine Spieler" if members.empty?

    TeamPage.new(name: heading[/ - (.+)\z/, 1], club_cc_id: club_form.at_css("input[name=a]")["value"].to_i,
      members: members)
  end

  # Spielbericht (POST tmrep.php … pdf=1). Das PDF ist Textlayout, kein Tabellenmodell: Spalten sind durch
  # mehrere Leerzeichen getrennt. Jede nicht erkannte Zeile im Spielblock ist ein Fehler, keine Auslassung.
  def parse_report_pdf(bytes)
    raise UnexpectedPage, "Spielbericht: kein PDF (HTML-Hülle statt pdf=1?)" unless bytes.to_s.start_with?("%PDF")

    parse_report_lines(PDF::Reader.new(StringIO.new(bytes)).pages.flat_map { |page| page.text.lines.map(&:rstrip) })
  end

  def parse_report_lines(lines)
    head = nil
    host = nil
    match_points = nil
    games = []
    round_name = nil
    lines.each do |line|
      text = line.strip
      next if text.empty?

      case text
      when /\APartie (\d+)\s{2,}(.+?)\s{2,}(\d+)\s*:\s*(\d+)\s{2,}(.+?)\s{2,}(\d{2}\.\d{2}\.\d{4}) · (\d{1,2}:\d{2})\z/
        head = {party_no: $1.to_i, team_a: $2, team_b: $5, result: "#{$3}:#{$4}", date: parse_datetime("#{$6} #{$7}")}
      when /\AGastgeber: (.+)\z/
        host = $1.split(" · ").map(&:strip)
      when /\A(RUNDE \d+)\b/
        round_name = $1
      when /\A(\d+)\s{2,}(.+?)\s{2,}\(H(\d+)\)\s{2,}(.+?)\s{2,}(\d+):(\d+)\s{2,}(.+?)\s{2,}\(G(\d+)\)\s{2,}(\d+):(\d+)\z/
        games << Game.new(round_name: round_name, seqno: $1.to_i, discipline: $2, pos_a: $3.to_i, player_a: $4,
          score_a: $5.to_i, score_b: $6.to_i, player_b: $7, pos_b: $8.to_i, points_a: $9.to_i, points_b: $10.to_i,
          innings_a: nil, avg_a: nil, hs_a: nil, innings_b: nil, avg_b: nil, hs_b: nil)
      when /\AAufnahmen: (\d+) · Ø: ([\d,]+) · Serie: (\d+)\s{2,}Aufnahmen: (\d+) · Ø: ([\d,]+) · Serie: (\d+)\z/
        raise UnexpectedPage, "Spielbericht: Aufnahmen-Zeile ohne Spiel" if games.empty? || games.last.innings_a

        games[-1] = games.last.with(innings_a: $1.to_i, avg_a: $2.tr(",", "."), hs_a: $3.to_i,
          innings_b: $4.to_i, avg_b: $5.tr(",", "."), hs_b: $6.to_i)
      when /\AMatchpunkte: (\d+:\d+)/
        match_points = $1
      else
        # Innerhalb des Spielblocks (nach RUNDE, vor Matchpunkte) darf nichts Unbekanntes stehen.
        raise UnexpectedPage, "Spielbericht: unbekannte Zeile im Spielblock: #{text.inspect}" if round_name && match_points.nil? && !text.match?(/\AHeim\b|\bHeim\s{2,}Gast\b/)
      end
    end
    raise UnexpectedPage, "Spielbericht: Kopfzeile „Partie …“ fehlt" unless head
    raise UnexpectedPage, "Spielbericht: keine Einzelspiele" if games.empty?
    raise UnexpectedPage, "Spielbericht: Spiel ohne Aufnahmen-Zeile" if games.any? { |g| g.innings_a.nil? }

    Report.new(party_no: head[:party_no], team_a_name: head[:team_a], team_b_name: head[:team_b], result: head[:result],
      date: head[:date], host_team_name: host&.first, location_name: host&.[](1), location_street: host&.[](2),
      location_town: host&.[](3), match_points: match_points, games: games)
  end

  # PartyGame#name wie im alten Parser: „Spiel <seqno>::<Disziplin>".
  def legacy_game_name(game)
    discipline = DISCIPLINES[game.discipline] or raise UnexpectedPage, "Spielbericht: unbekannte Disziplin #{game.discipline.inspect}"

    "Spiel #{game.seqno}::#{discipline}"
  end

  # PartyGame#data[:result] wie im alten Parser (Golden: Partie 9220). „Ergebnis:" ist Sieg/Remis/Niederlage
  # (1:0, 1:1, 0:1), nicht die Spielpunkte des PDF (2:0, 1:1, 0:2); „Aufn.:" eine Zahl, wenn beide gleich.
  def legacy_game_result(game)
    ergebnis = if game.points_a > game.points_b then "1:0"
    elsif game.points_a < game.points_b then "0:1"
    else
      "1:1"
    end
    {
      "Ergebnis:" => ergebnis,
      "Punkte:" => "#{game.score_a}:#{game.score_b}",
      "Aufn.:" => (game.innings_a == game.innings_b) ? game.innings_a.to_s : "#{game.innings_a}/#{game.innings_b}",
      "HS:" => "#{game.hs_a}/#{game.hs_b}",
      "GD:" => "#{game.avg_a}/#{game.avg_b}"
    }
  end

  # --- intern ---------------------------------------------------------------------------------------

  def doc_for(html)
    return html if html.is_a?(Nokogiri::HTML::Document)

    Nokogiri::HTML(html.to_s)
  end

  def require_heading!(doc, kind, pattern)
    heading = doc.css("h1,h2,h3,h4").map { |h| h.text.strip }.find { |t| t.match?(pattern) }
    raise UnexpectedPage, "#{kind}: Überschrift #{pattern.inspect} fehlt" unless heading

    heading
  end

  # Tabelle mit einer Zeile (direkte Kinder, keine Verschachtelung), die auf pattern passt. Bei mehreren die
  # größte: „AKTUELLE ERGEBNISSE" trägt denselben Spielplan-Kopf wie der vollständige Spielplan.
  def find_table!(doc, kind, pattern)
    doc.css("table").select do |t|
      t.css("> tr").any? { |tr| row_text(tr).match?(pattern) }
    end.max_by { |t| t.css("> tr").size } || raise(UnexpectedPage, "#{kind}: Tabelle #{pattern.inspect} fehlt")
  end

  def row_text(tr) = tr.element_children.select { |c| %w[th td].include?(c.name) }.map { |c| c.text.strip }.join(" ").squish

  def key_values(table)
    table.css("> tr").each_with_object({}) do |tr, h|
      tds = tr.css("> td")
      h[tds[0].text.strip] = tds[1].text.squish if tds.size >= 2
    end
  end

  def form_p(doc, button, action)
    form = doc.at_css("form##{button["form"]}")
    unless form && form["action"] == action && (input = form.at_css("input[name=p]"))
      raise UnexpectedPage, "Formular #{button["form"]} ist kein #{action} mit p"
    end

    input["value"]
  end

  # Reiter der Kopfzeile „Staffel“ in Anzeigereihenfolge; Einzelliga (keine Zeile) ⇒ [].
  def parse_staffeln(doc, head_table)
    row = head_table.css("> tr").find { |tr| tr.at_css("> td")&.text&.strip == "Staffel" }
    return [] unless row

    staffeln = row.css("ul.tabstrip li").map do |li|
      button = li.at_css("button[form]") or raise UnexpectedPage, "Liga-Seite: Staffel-Reiter ohne Formular"
      p = form_p(doc, button, "tmpla.php")
      Staffel.new(cc_id2: p_field(p, 4), name: button.text.strip, p: p, active: li["class"].to_s.include?("aktiverReiter"))
    end
    raise UnexpectedPage, "Liga-Seite: Staffel-Zeile ohne Reiter" if staffeln.empty?
    raise UnexpectedPage, "Liga-Seite: nicht genau ein aktiver Staffel-Reiter" unless staffeln.count(&:active) == 1

    staffeln
  end

  def p_field(p, index) = p.split(/[|-]/)[index].to_i

  def last_p_field(p) = p.split(/[|-]/).last.to_i

  STANDINGS_COLUMNS = %w[Platz Mannschaft S Pkt Diff Partien].freeze

  # Spalten über die Kopfzeile: mit Wappen-Spalte (DBU/NBV/BVBW, leerer Kopf vor „Mannschaft") oder ohne (BLVN).
  # Saison noch nicht begonnen ⇒ CC zeigt „Keine Tabelle verfügbar" statt der Tabelle ⇒ []. Jede andere
  # fehlende Tabelle bleibt ein Fehler.
  def parse_standings(doc)
    table = find_table!(doc, "Liga-Seite (Tabelle)", /\APlatz\s+Mannschaft\s+S\s+G\s+U\s+V/)
  rescue UnexpectedPage
    return [] if doc.css("td").any? { |td| td.text.strip == "Keine Tabelle verfügbar" }

    raise
  else
    header = table.css("> tr").find { |tr| tr.at_css("> th") }.css("> th").map { |th| th.text.strip.delete("¹²³.") }
    col = STANDINGS_COLUMNS.to_h { |name| [name, header.index(name)] }
    raise UnexpectedPage, "Liga-Seite: Tabellenkopf ohne #{col.select { |_, i| i.nil? }.keys.join(", ")}" if col.value?(nil)

    table.css("> tr").filter_map do |tr|
      tds = tr.css("> td")
      # Nur die benötigten Spalten zählen: BVS-Karambol hat im Kopf „MGD³“/„BEMD“, die Datenzeilen nicht.
      next if tds.size <= col.values.max

      button = tds[col["Mannschaft"]].at_css("button[form]")
      Standing.new(
        rank: tds[col["Platz"]].text.to_i, team_name: tds[col["Mannschaft"]].text.strip,
        team_cc_id: button && last_p_field(form_p(doc, button, "tmteapla.php")),
        played: tds[col["S"]].text.to_i, points: tds[col["Pkt"]].text.to_i,
        diff: tds[col["Diff"]].text.strip, partien: tds[col["Partien"]].text.strip
      )
    end.presence || raise(UnexpectedPage, "Liga-Seite: Tabelle ohne Zeilen")
  end

  def parse_teams(doc)
    wappen = doc.css("img[src*='images/wappen/']").to_h do |img|
      [img["title"].to_s.delete_prefix("Wappen ").strip, img["src"][/wappen\/(\d+)\./, 1].to_i]
    end
    doc.css("form[action='tmteapla.php']").filter_map do |form|
      p = form.at_css("input[name=p]")&.[]("value")
      button = doc.at_css("button[form='#{form["id"]}']")
      next unless p && button && !button.text.strip.empty?

      name = button.text.strip
      Team.new(cc_id: last_p_field(p), name: name, club_cc_id: wappen[name], p: p)
    end.uniq(&:cc_id).presence || raise(UnexpectedPage, "Liga-Seite: keine Teams")
  end

  def parse_schedule(doc)
    table = find_table!(doc, "Liga-Seite (Spielplan)", /\AST\s+TERMIN\s+HEIM/)
    round_name = nil
    shift = 0
    rows = table.css("> tr").filter_map do |tr|
      ths = tr.css("> th")
      if ths.size == 1 && ths[0]["colspan"]
        round_name = ths[0].text.strip
        next
      end
      # Spaltenkopf: „ST" über zwei Spalten ⇒ vorn eine Bemerkungsspalte (Memo-Knopf), wie `shift` im alten Parser.
      if ths.size > 1
        shift = (ths[0].text.strip == "ST" && ths[0]["colspan"].to_i == 2) ? 1 : 0
        next
      end
      tds = tr.css("> td")
      next if tds.size < 8 + shift

      c = tds.drop(shift)
      report_button = c[7].at_css("button[form]") || c[4].at_css("button[form]")
      raise UnexpectedPage, "Spielplan: Zeile ohne Berichtsformular (ST #{c[0].text.strip})" unless report_button

      report_p = form_p(doc, report_button, "tmrep.php")
      result = c[4].text.strip
      PartyRow.new(
        round_name: round_name, day_seqno: c[0].text.to_i, date: parse_datetime(c[1].inner_html),
        team_a_name: c[2].text.strip, team_b_name: c[6].text.strip,
        club_a_cc_id: wappen_id(c[3]), club_b_cc_id: wappen_id(c[5]),
        result: result.match?(/\A\d+:\d+\z/) ? result : nil,
        report_cc_id: last_p_field(report_p), report_p: report_p,
        remarks: (shift == 1) ? tds[0].at_css("button[title]")&.[]("title")&.delete_prefix("Memo:")&.strip : nil
      )
    end
    rows.presence || raise(UnexpectedPage, "Liga-Seite: Spielplan ohne Partien")
  end

  def wappen_id(td) = td.at_css("img[src*='images/wappen/']")&.[]("src")&.[](/wappen\/(\d+)\./, 1)&.to_i

  # Wie League::ClubCloudScraper#parse_cc_datetime: Wanduhrzeit als DateTime (UTC) — so speichert der alte Weg.
  def parse_datetime(raw)
    s = raw.to_s.gsub(/<br\s*\/?>/, " ").gsub(" Uhr", "")
    m = s.match(/(\d{1,2})\.(\d{1,2})\.(\d{4})(?:[^\d]+(\d{1,2}):(\d{2}))?/)
    return nil unless m && m[3].to_i.between?(2000, 2100)

    DateTime.new(m[3].to_i, m[2].to_i, m[1].to_i, (m[4] || 0).to_i, (m[5] || 0).to_i)
  end

  # Status („Kapitän"/„Stammspieler") und Rang aus der Spielertabelle, deren Name-Zeile den Spieler nennt.
  def member_details(doc, name)
    table = doc.css("table").find do |t|
      (tr = t.css("> tr").first) && tr.css("> td").first&.text&.strip == "Name" && tr.at_css("strong")&.text&.strip == name
    end
    return [nil, nil] unless table

    rows = key_values(table)
    [table.at_css("i")&.text&.delete("()")&.strip.presence, rows["Rang"]&.to_i]
  end
end
