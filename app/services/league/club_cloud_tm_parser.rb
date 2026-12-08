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
  # players_a/players_b: Namen von oben nach unten (Doppel: zwei). Leeres Spiel (nicht ausgetragen): keine Namen,
  # score/points nil. innings_* nil ⇒ Bericht ohne Aufnahmen-Zeile (8/9/10-Ball, Snooker).
  Game = Data.define(:round_name, :seqno, :discipline, :pos_a, :players_a, :score_a, :score_b, :players_b, :pos_b,
    :points_a, :points_b, :innings_a, :avg_a, :hs_a, :innings_b, :avg_b, :hs_b) do
    def player_a = players_a.join(" / ").presence
    def player_b = players_b.join(" / ").presence
  end
  Report = Data.define(:party_no, :team_a_name, :team_b_name, :result, :date, :host_team_name,
    :location_name, :location_street, :location_town, :match_points, :games)
  # Ein positioniertes Textstück des PDF (Punkte, y wächst nach oben; Folgeseiten um PAGE_OFFSET tiefer).
  Run = Data.define(:x, :y, :text)

  # PDF-Disziplinkürzel → Name, wie ihn der alte Parser im PartyGame-Namen führt („Spiel 1::Dreiband groß").
  # Unbekanntes Kürzel ⇒ UnexpectedPage (nie raten: falsche Disziplin verfälscht GamePlan und Rangliste).
  # Belegt durch die Fixtures (README); „Biatholon Doppel“ ist die Schreibweise der CC.
  DISCIPLINES = {
    "Dreiband (gr)" => "Dreiband groß",
    "Dreiband (kl)" => "Dreiband klein",
    "Freie Partie (kl)" => "Freie Partie klein",
    "Einband (kl)" => "Einband klein",
    "Cadre 35/2" => "Cadre 35/2",
    "Cadre 38/2" => "Cadre 38/2",
    "Cadre 52/2" => "Cadre 52/2",
    "Biathlon" => "Biathlon",
    "Biatholon Doppel" => "Biathlon Doppel",
    "14/1e" => "14.1 endlos",
    "8-Ball" => "8-Ball",
    "9-Ball" => "9-Ball",
    "10-Ball" => "10-Ball",
    "8-Ball Doppel" => "8-Ball Doppel",
    "Snooker (15reds)" => "Snooker (15reds)",
    "15-reds" => "Snooker (15reds)" # NBV/BBBV/SBV-Schreibweise (Nacht 08.12.2026); alter Weg: „Snooker (15reds)“
  }.freeze
  # Der alte Weg übernahm die HTML-Detailzeile; bei Biathlon trug sie keine Aufnahmen (Golden BVW 16631).
  WITHOUT_INNINGS = ["Biathlon", "Biathlon Doppel"].freeze
  PAGE_OFFSET = 1000
  ROW = 9 # Spielzeile ± ROW pt: Disziplin, Positionen, Namen (Doppel ±7), Stand, Punkte
  SAME_LINE = 2.5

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

      [button.text.strip, form.at_css("input[name=m]")&.[]("value").to_s.strip.presence&.to_i]
    end.uniq.map do |name, dbu_nr|
      status, rank = member_details(doc, name)
      Member.new(name: name, dbu_nr: dbu_nr, status: status, rank: rank)
    end
    raise UnexpectedPage, "Kader: keine Spieler" if members.empty?

    TeamPage.new(name: heading[/ - (.+)\z/, 1], club_cc_id: club_form.at_css("input[name=a]")["value"].to_i,
      members: members)
  end

  # Spielbericht (POST tmrep.php … pdf=1). Das PDF ist Textlayout: page.text setzt Zeilen je nach Namenslänge
  # verschieden zusammen (Doppel-Namen eine Zeile höher, umbrechende Teamnamen). Darum über die positionierten
  # Textstücke (Spalten aus der Kopfzeile „Heim / Gast / Punkte“). Jedes nicht zugeordnete Stück im Spielblock
  # ist ein Fehler, keine Auslassung.
  def parse_report_pdf(bytes)
    raise UnexpectedPage, "Spielbericht: kein PDF (HTML-Hülle statt pdf=1?)" unless bytes.to_s.start_with?("%PDF")

    runs = PDF::Reader.new(StringIO.new(bytes)).pages.each_with_index.flat_map do |page, ix|
      page.runs(merge: true).map { |r| Run.new(x: r.x, y: r.y - ix * PAGE_OFFSET, text: r.text.strip) }
    end
    parse_report_runs(runs.reject { |r| r.text.empty? })
  end

  def parse_report_runs(runs)
    runs = runs.sort_by { |r| [-r.y, r.x] }
    partie = runs.find { |r| r.text.match?(/\APartie \d+\z/) } or raise UnexpectedPage, "Spielbericht: Kopfzeile „Partie …“ fehlt"
    date = runs.find { |r| r.text.match?(/\A\d{2}\.\d{2}\.\d{4} · \d{1,2}:\d{2}\z/) && (r.y - partie.y).abs <= ROW }
    result = runs.find { |r| r.text.match?(/\A\d+ : \d+\z/) && (r.y - partie.y).abs <= ROW }
    raise UnexpectedPage, "Spielbericht: Kopf ohne Datum oder Ergebnis" unless date && result

    host_run = runs.find { |r| r.text.start_with?("Gastgeber: ") }
    host = host_run&.text&.delete_prefix("Gastgeber: ")&.split(" · ")&.map(&:strip)
    # Teamnamen links/rechts vom Ergebnis; lange Namen brechen um (eine Zeile darüber/darunter).
    head = runs.select { |r| (r.y - partie.y).abs <= 12 } - [partie, date, result, host_run]
    match_run = runs.find { |r| r.text.match?(/\AMatchpunkte: \d+:\d+\z/) } or raise UnexpectedPage, "Spielbericht: „Matchpunkte“ fehlt"
    top = (host_run || result).y - SAME_LINE
    games = parse_report_games(runs.select { |r| r.y < top && r.y > match_run.y + SAME_LINE })

    Report.new(party_no: partie.text[/\d+/].to_i, team_a_name: head_name(head.select { |r| r.x < result.x }),
      team_b_name: head_name(head.select { |r| r.x > result.x }), result: result.text.delete(" "),
      date: parse_datetime(date.text), host_team_name: host&.first, location_name: host&.[](1),
      location_street: host&.[](2), location_town: host&.[](3), match_points: match_run.text[/\d+:\d+/], games: games)
  end

  # PartyGame#name wie im alten Parser: „Spiel <seqno>::<Disziplin>".
  def legacy_game_name(game)
    "Spiel #{game.seqno}::#{legacy_discipline(game)}"
  end

  def legacy_discipline(game)
    DISCIPLINES[game.discipline] or raise UnexpectedPage, "Spielbericht: unbekannte Disziplin #{game.discipline.inspect}"
  end

  # PartyGame#data[:result] wie im alten Parser, der die HTML-Detailzeile übernahm (Goldens: README cc_tm).
  # Mit Aufnahmen (Karambol, 14.1): „Ergebnis:" = Sieg/Remis/Niederlage aus der Punkte-Spalte (2:0 ⇒ 1:0),
  # „Punkte:" = Bälle; „Aufn.:" eine Zahl, wenn beide gleich (Biathlon: ohne). Ohne Aufnahmen (8/9/10-Ball,
  # Snooker): „Ergebnis:" = Racks/Frames, „Punkte:" = Punkte-Spalte. Nicht ausgetragen: beides „0:0".
  def legacy_game_result(game)
    return {"Ergebnis:" => "0:0", "Punkte:" => "0:0"} if game.score_a.nil?
    return {"Ergebnis:" => "#{game.score_a}:#{game.score_b}", "Punkte:" => "#{game.points_a}:#{game.points_b}"} if game.innings_a.nil?

    ergebnis = if game.points_a > game.points_b then "1:0"
    elsif game.points_a < game.points_b then "0:1"
    else
      "1:1"
    end
    result = {"Ergebnis:" => ergebnis, "Punkte:" => "#{game.score_a}:#{game.score_b}"}
    unless WITHOUT_INNINGS.include?(legacy_discipline(game))
      result["Aufn.:"] = (game.innings_a == game.innings_b) ? game.innings_a.to_s : "#{game.innings_a}/#{game.innings_b}"
    end
    result.merge("HS:" => "#{game.hs_a}/#{game.hs_b}", "GD:" => "#{game.avg_a}/#{game.avg_b}")
  end

  # --- intern ---------------------------------------------------------------------------------------

  def head_name(runs)
    runs.sort_by { |r| [-r.y, r.x] }.map(&:text).join(" ").presence or raise UnexpectedPage, "Spielbericht: Teamname fehlt"
  end

  # Spielblock zwischen Gastgeber und Matchpunkte. Rundenköpfe „RUNDE n  Heim  Gast  Punkte“ liefern die Spalten.
  # Jede Spielzeile beginnt mit der Spielnummer (x < 50); ihr gehört alles bis knapp über die nächste Spielzeile.
  def parse_report_games(block)
    headers = block.select { |r| r.text.match?(/\ARUNDE \d+\z/) }
    raise UnexpectedPage, "Spielbericht: kein Rundenkopf „RUNDE n“" if headers.empty?

    header_rows = headers.flat_map { |h| block.select { |r| (r.y - h.y).abs <= SAME_LINE } }
    first_row = header_rows.select { |r| (r.y - headers.first.y).abs <= SAME_LINE }
    gast_x = first_row.find { |r| r.text == "Gast" }&.x
    punkte_x = first_row.find { |r| r.text == "Punkte" }&.x
    raise UnexpectedPage, "Spielbericht: Rundenkopf ohne Spalten „Gast“/„Punkte“" unless gast_x && punkte_x

    rest = block - header_rows
    anchors = rest.select { |r| r.x < 50 && r.text.match?(/\A\d+\z/) }.sort_by { |r| -r.y }
    raise UnexpectedPage, "Spielbericht: keine Einzelspiele" if anchors.empty?

    stray = rest.select { |r| r.y > anchors.first.y + ROW }
    raise UnexpectedPage, "Spielbericht: unbekannte Zeile im Spielblock: #{stray.first.text.inspect}" if stray.any?

    frame_ys = rest.select { |r| r.text.match?(/\AFrame \d+\z/) }.map(&:y)
    anchors.each_with_index.map do |anchor, ix|
      lower = anchors[ix + 1] ? anchors[ix + 1].y + ROW : -Float::INFINITY
      band = rest.select { |r| r.y <= anchor.y + ROW && r.y > lower } - [anchor]
      round_name = headers.select { |h| h.y > anchor.y }.min_by(&:y).text
      parse_report_game(anchor, band, round_name, gast_x, punkte_x, frame_ys)
    end
  end

  def parse_report_game(anchor, band, round_name, gast_x, punkte_x, frame_ys)
    seqno = anchor.text.to_i
    unknown = ->(r) { raise UnexpectedPage, "Spielbericht: unbekannte Zeile im Spielblock (Spiel #{seqno}): #{r.text.inspect}" }
    g = {discipline: nil, pos_a: nil, pos_b: nil, score: nil, points: nil, names_a: [], names_b: [], innings_a: nil, innings_b: nil}
    set = ->(key, value, r) { g[key].nil? ? g[key] = value : unknown.call(r) }
    row, below = band.partition { |r| (r.y - anchor.y).abs <= ROW }
    row.each do |r|
      case r.text
      when /\A\(x\d+\)\z/ then next # Vorgabe-Faktor (Handicap)
      when /\A\(H(\d+)\)\z/ then set.call(:pos_a, $1.to_i, r)
      when /\A\(G(\d+)\)\z/ then set.call(:pos_b, $1.to_i, r)
      when /\A(\d+):(\d+)\z/
        if r.x >= punkte_x - 20 then set.call(:points, [$1.to_i, $2.to_i], r)
        elsif r.x < gast_x then set.call(:score, [$1.to_i, $2.to_i], r)
        else
          unknown.call(r)
        end
      else
        if r.x < 125 then set.call(:discipline, r.text, r)
        elsif r.x < gast_x then g[:names_a] << r
        elsif r.x < punkte_x - 20 then g[:names_b] << r
        else
          unknown.call(r)
        end
      end
    end
    below.each do |r|
      next if r.text.match?(/\A\(x\d+\)\z/) || frame_ys.any? { |fy| (r.y - fy).abs <= SAME_LINE }

      m = r.text.match(/\AAufnahmen: (\d+) · Ø: ([\d,]+) · Serie: (\d+)\z/) or unknown.call(r)
      set.call((r.x < gast_x) ? :innings_a : :innings_b, [m[1].to_i, m[2].tr(",", "."), m[3].to_i], r)
    end
    raise UnexpectedPage, "Spielbericht: Spiel #{seqno} ohne Disziplin" unless g[:discipline]

    played = g[:score] || g[:points] || g[:names_a].any? || g[:names_b].any?
    if played && !(g[:score] && g[:points] && g[:names_a].any? && g[:names_b].any?)
      raise UnexpectedPage, "Spielbericht: Spiel #{seqno} unvollständig (Stand, Punkte oder Spieler fehlt)"
    end
    raise UnexpectedPage, "Spielbericht: Spiel #{seqno} mit Aufnahmen nur einer Seite" if g[:innings_a].nil? != g[:innings_b].nil?
    raise UnexpectedPage, "Spielbericht: Spiel #{seqno} ohne Ergebnis, aber mit Aufnahmen" if !played && g[:innings_a]

    names = ->(rs) { rs.sort_by { |r| [-r.y, r.x] }.map(&:text) }
    ia = g[:innings_a] || []
    ib = g[:innings_b] || []
    Game.new(round_name: round_name, seqno: seqno, discipline: g[:discipline], pos_a: g[:pos_a],
      players_a: names.call(g[:names_a]), score_a: g[:score]&.first, score_b: g[:score]&.last,
      players_b: names.call(g[:names_b]), pos_b: g[:pos_b], points_a: g[:points]&.first, points_b: g[:points]&.last,
      innings_a: ia[0], avg_a: ia[1], hs_a: ia[2], innings_b: ib[0], avg_b: ib[1], hs_b: ib[2])
  end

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
