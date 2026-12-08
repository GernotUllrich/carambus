# frozen_string_literal: true

# Kapselt die ClubCloud-Scraping-Logik für einzelne Ligen aus dem League-Modell.
# Verantwortlichkeiten:
#   - Eine einzelne League von ClubCloud scrapen (Mannschaften, Partien, Spielplan)
#   - Mannschaften, Spieler, Partien und PartyGames anlegen/aktualisieren
#   - GamePlan aus den gescrapten Daten erzeugen
#
# Verwendung:
#   League::ClubCloudScraper.call(league: league, league_details: true)
#
# ApplicationService gemäß D-07 des Extraktionsplans.
class League::ClubCloudScraper < ApplicationService
  def initialize(kwargs = {})
    @league = kwargs[:league]
    @opts = kwargs.except(:league)
  end

  def call
    scrape_league
  rescue => e
    Rails.logger.info "==== scrape ==== Fatal Error league_url: #{@league_url} #{e}, #{e.backtrace&.join("\n")}"
  end

  # Neuer Weg (Phase 56, Liga-Seiten per POST): Teams und Partien aus einer League::ClubCloudTmParser::LeaguePage.
  # Spielberichte (Einzelspiele) und Kader folgen separat. Lookup-Semantik wie der alte Weg: Team per Name in der Liga,
  # Verein per Wappen-cc_id (wie add_schedule_teams); Partie per Spieltag + Runde + Teams, Fallback per cc_id.
  def scrape_from_tm_page(page, league_url: nil)
    @region_id = ((@league.organizer_type == "Region") ? @league.organizer_id : nil)
    @global_context = @region_id == League::DBU_ID
    @league_url = league_url
    team_cc_ids = page.teams.to_h { |t| [t.name, t.cc_id] }
    pairs = page.teams.map { |t| [t.name, t.club_cc_id] } +
      page.parties.flat_map { |r| [[r.team_a_name, r.club_a_cc_id], [r.team_b_name, r.club_b_cc_id]] }
    teams = pairs.uniq(&:first).reject { |name, _| tm_bye?(name) }.filter_map do |name, club_cc_id|
      team = tm_league_team(name, club_cc_id, team_cc_ids[name])
      [name, team] if team
    end.to_h
    outcomes = page.parties.map { |row| tm_party(row, teams) }
    byes = outcomes.count(:bye)
    Rails.logger.info "==== scrape ==== #{@league.name}: #{byes} Freilos-Partien — keine Party" if byes.positive?
    {teams: teams.size, parties: page.parties.size, skipped: outcomes.count(:skipped), byes: byes}
  end

  REPORT_FAILED_TTL = 7.days
  REPORT_UNRESOLVED_TTL = 2.days # Spieler kommen über den nächtlichen Vereins-Scrape nach

  # Plan 56-03d: Einzelspiele aus dem PDF-Spielbericht — je Partie EINMAL: nur gespielte Partien (Ergebnis +
  # Berichts-ID) ohne PartyGames. Unabhängig vom Change-Gate (eine Partie mit Ergebnis ändert den Spielplan nicht
  # mehr, ihre Einzelspiele können trotzdem fehlen). `client.budget` ist das Berichts-Budget (auch Kader-POSTs).
  # Alles oder nichts je Partie: Prüfung (Ergebnis, Teams, Disziplin) und Spielerauflösung vor dem Schreiben;
  # es werden keine Player angelegt (Dubletten, 56-10/11). Fehlschlag ⇒ Sperre im Cache (keine DB-Änderung, keine Version).
  def scrape_reports_from_tm_page(page, client:, cache: Rails.cache)
    @region_id = ((@league.organizer_type == "Region") ? @league.organizer_id : nil)
    @global_context = @region_id == League::DBU_ID
    @tm_client = client
    @kader = {}
    @team_p = page.teams.to_h { |t| [t.name, t.p] }
    counts = Hash.new(0)
    rows = page.parties.select { |r| r.report_cc_id.to_i.positive? && r.report_p.present? && r.result.present? }
    parties = @league.parties.where(cc_id: rows.map(&:report_cc_id)).index_by(&:cc_id)
    done = PartyGame.where(party_id: parties.values.map(&:id)).distinct.pluck(:party_id).to_set
    rows.each do |row|
      party = parties[row.report_cc_id]
      next if party.nil? || done.include?(party.id) || cache.exist?(report_cache_key(party))

      if client.budget && client.budget[:left] < 1
        client.budget[:deferred] += 1
        counts[:deferred] += 1
        next
      end
      counts[:reports] += 1
      outcome = tm_report(party, row, cache)
      counts[outcome] += 1
    end
    counts
  end

  private

  def report_cache_key(party) = "tm_report_failed:#{party.id}"

  # :written / :unresolved / :failed / :deferred
  def tm_report(party, row, cache)
    parser = League::ClubCloudTmParser
    report = parser.parse_report_pdf(@tm_client.tm_report_pdf(row.report_p))
    tm_report_check!(party, report)
    disciplines = report.games.to_h do |g|
      name = parser.legacy_discipline(g)
      found = Discipline.where(name: name).to_a
      raise parser::UnexpectedPage, "Disziplin #{name.inspect} #{found.size}× vorhanden" unless found.size == 1

      [g.seqno, found.first]
    end
    missing = []
    games = report.games.map do |g|
      a = g.players_a.map { |n| tm_report_player(n, party.league_team_a, missing) }
      b = g.players_b.map { |n| tm_report_player(n, party.league_team_b, missing) }
      [g, a, b]
    end
    if missing.include?(:deferred) # Kader-POST ohne Budget: Bericht beim nächsten Lauf erneut
      @tm_client.budget[:deferred] += 1
      return :deferred
    end

    if missing.any?
      Rails.logger.info "==== scrape ==== Partie #{party.cc_id} (#{@league.name}): Spieler nicht auflösbar " \
                        "#{missing.uniq.join(", ")} — Einzelspiele nicht geschrieben"
      cache.write(report_cache_key(party), true, expires_in: REPORT_UNRESOLVED_TTL)
      return :unresolved
    end

    PartyGame.transaction do
      games.each do |g, a, b|
        game = PartyGame.find_or_initialize_by(party_id: party.id, seqno: g.seqno)
        game.assign_attributes(name: parser.legacy_game_name(g), discipline_id: disciplines[g.seqno].id,
          player_a_id: Player.team_from_players(a)&.id, player_b_id: Player.team_from_players(b)&.id,
          data: {"result" => parser.legacy_game_result(g)})
        next unless game.changed?

        game.region_id = @region_id
        game.global_context = @global_context
        game.save!
      end
    end
    :written
  rescue ClubCloudPublicClient::RateLimited => e
    # Zu dicht abgerufen: vorübergehend, keine Sperre. Weitere Berichte dieser Region würden ebenfalls 429 liefern
    # (je 3 Pausen à 30 s) ⇒ Berichts-Budget leeren, der Rest kommt im nächsten Lauf.
    Rails.logger.warn "==== scrape ==== Partie #{party.cc_id} (#{@league.name}): Spielbericht #{e.message} — " \
                      "Berichte dieser Region auf den nächsten Lauf verschoben"
    @tm_client.budget[:left] = 0
    @tm_client.budget[:deferred] += 1
    :deferred
  rescue League::ClubCloudTmParser::UnexpectedPage, ClubCloudPublicClient::Error => e
    Rails.logger.warn "==== scrape ==== Partie #{party.cc_id} (#{@league.name}): Spielbericht " \
                      "#{e.class.name.demodulize} #{e.message} — 7 Tage gesperrt"
    cache.write(report_cache_key(party), true, expires_in: REPORT_FAILED_TTL)
    :failed
  end

  def tm_report_check!(party, report)
    unexpected = League::ClubCloudTmParser::UnexpectedPage
    unless report.result == party.data["result"]
      raise unexpected, "Ergebnis #{report.result} ≠ Partie #{party.data["result"]}"
    end
    # Leerzeichen normalisiert: die Liga-Seite (HTML) liefert z. B. „PBC  Völklingen 4“, das PDF „PBC Völklingen 4“.
    teams = [party.league_team_a&.name, party.league_team_b&.name]
    unless teams.map(&:to_s).map(&:squish) == [report.team_a_name, report.team_b_name].map(&:squish)
      raise unexpected, "Teams #{report.team_a_name} / #{report.team_b_name} ≠ Partie #{teams.join(" / ")}"
    end
  end

  # Ohne POST: genau ein Spieler dieses Namens mit Saison-Teilnahme beim Verein des Teams. Sonst Kader (tmtea,
  # einmal je Team und Lauf): Name → DBU-Nr. → genau ein Spieler. Nicht auflösbar ⇒ Name in `missing`.
  def tm_report_player(name, team, missing)
    singles = Player.where("players.type IS NULL OR players.type <> 'Team'")
    by_season = singles.joins(:season_participations)
      .where(season_participations: {season_id: @league.season_id, club_id: team.club_id})
      .with_fl_name(name).distinct.to_a
    return by_season.first if by_season.size == 1

    member = tm_kader(team, missing)&.members&.find { |m| Player.normalize_fl_name(m.name) == Player.normalize_fl_name(name) }
    by_dbu = member&.dbu_nr.to_i.positive? ? singles.where(dbu_nr: member.dbu_nr).to_a : []
    return by_dbu.first if by_dbu.size == 1

    missing << name
    nil
  end

  def tm_kader(team, missing)
    return @kader[team.id] if @kader.key?(team.id)

    p = @team_p[team.name]
    return @kader[team.id] = nil unless p

    if @tm_client.budget && @tm_client.budget[:left] < 1
      missing << :deferred
      return nil
    end
    @kader[team.id] = League::ClubCloudTmParser.parse_team(@tm_client.tm_post("tmtea.php", p))
  rescue ClubCloudPublicClient::RateLimited
    raise # tm_report verschiebt den Bericht, statt ihn als unauflösbar zu sperren
  rescue League::ClubCloudTmParser::UnexpectedPage, ClubCloudPublicClient::Error => e
    Rails.logger.info "==== scrape ==== Kader #{team.name}: #{e.class.name.demodulize} #{e.message}"
    @kader[team.id] = nil
  end

  # Bestehendes Team per Name; nur ein neues Team braucht den Verein. Wappen-ID = Vereins-cc_id der Region-CC,
  # in der DBU-CC die DBU-Nr. (Vereine gehören dort zu ihren Landesverbänden, nicht zur DBU-Region).
  def tm_league_team(name, club_cc_id, team_cc_id)
    team = @league.league_teams.where(name: name).first
    unless team
      # Ohne Wappen-ID kein Vereinslookup: `where(cc_id: nil)` träfe irgendeinen Verein mit cc_id NULL.
      if club_cc_id.present?
        club = ClubCcEntry.club_for(@region_id, club_cc_id) || Club.where(cc_id: club_cc_id, region_id: @region_id).first
        club ||= Club.where(dbu_nr: club_cc_id).first if @global_context
      end
      if club.blank?
        Rails.logger.info "==== scrape ==== Team #{name}: Verein cc_id #{club_cc_id.inspect} unbekannt — übersprungen"
        return nil
      end
      team = @league.league_teams.new(name: name, club_id: club.id)
    end
    team.cc_id = team_cc_id if team_cc_id.present?
    team.source_url ||= @league_url
    if team.changed?
      team.region_id = @region_id
      team.global_context = @global_context
      team.save
    end
    team
  end

  # Freilos (Pokal-Spielpläne) bzw. Spielfrei (Liga mit ungerader Teamzahl): Pseudo-Gegner, keine Partie —
  # weder Team anlegen noch als „übersprungen" zählen.
  def tm_bye?(name) = name.to_s.strip.match?(/\A(FREILOS|SPIELFREI)\z/i)

  def tm_party(row, teams)
    return :bye if tm_bye?(row.team_a_name) || tm_bye?(row.team_b_name)

    team_a = teams[row.team_a_name]
    team_b = teams[row.team_b_name]
    unless team_a && team_b
      Rails.logger.info "==== scrape ==== Partie #{row.report_cc_id}: Team fehlt (#{row.team_a_name} / #{row.team_b_name}) — übersprungen"
      return :skipped
    end

    party = @league.parties.where(day_seqno: row.day_seqno, round_name: row.round_name,
      league_team_a: team_a, league_team_b: team_b).first
    party ||= @league.parties.where(cc_id: row.report_cc_id).first
    # CC hat Heim/Gast getauscht (Spielplanänderung): gleicher Spieltag + Runde, Teams vertauscht, noch ohne
    # Bericht (cc_id leer) ⇒ dieselbe Begegnung, nicht neu anlegen. Ein Team spielt je Spieltag nur einmal.
    swapped = party.nil? && @league.parties.where(day_seqno: row.day_seqno, round_name: row.round_name,
      league_team_a: team_b, league_team_b: team_a, cc_id: nil).first
    party ||= swapped || @league.parties.new(host_league_team: team_a)
    attrs = {day_seqno: row.day_seqno, round_name: row.round_name, league_team_a: team_a, league_team_b: team_b,
             cc_id: row.report_cc_id, date: row.date, source_url: @league_url}.compact
    attrs[:host_league_team] = team_a if swapped
    attrs[:data] = (party.data || {}).merge("result" => row.result) if row.result.present?
    attrs[:remarks] = {remarks: row.remarks} if row.remarks.present?
    party.assign_attributes(attrs)
    return unless party.changed?

    party.region_id = @region_id
    party.global_context = @global_context
    party.save
  end

  # Folgt HTTP-Redirects — Net::HTTP.get tut das NICHT. Nötig, weil manche ClubCloud-Tenants
  # (z.B. blmr.club-cloud.de) per 302 auf ihre öffentliche Verbandsdomain (billard-blmr.de)
  # umleiten; ohne Folgen bekäme der Scraper nur den leeren Redirect-Body (0 Tabellen → Abbruch).
  # Hosts ohne Redirect (z.B. ndbv.de) liefern den Body direkt → unverändertes Verhalten.
  def http_get(url, limit = 5)
    raise ArgumentError, "zu viele HTTP-Redirects für #{url}" if limit <= 0
    response = Net::HTTP.get_response(URI(url.to_s))
    case response
    when Net::HTTPSuccess
      response.body
    when Net::HTTPRedirection
      http_get(URI.join(url.to_s, response["location"]).to_s, limit - 1)
    else
      Rails.logger.info "==== scrape ==== HTTP #{response.code} für #{url}"
      response.body
    end
  end

  def scrape_league
    @region_id = ((@league.organizer_type == "Region") ? @league.organizer_id : nil)
    @global_context = @region_id == League::DBU_ID
    return unless @opts[:league_details]

    if @opts[:cleanup]
      destroy_method = (Rails.env == "production") ? :destroy_all : :delete_all
      @league.parties.map { |p| p.party_games.send(destroy_method) }
      @league.parties.send(destroy_method)
      @league.league_teams.send(destroy_method)
    end

    organizer = @league.organizer
    if organizer.is_a?(Region) && organizer.shortname == "BBV"
      # Phase 18-03: deprecated — BBV läuft über NuLiga (nu_liga:import_bbv). Alt-CC-Server abgeschaltet.
      # Notausgang: FORCE_LEGACY_BBV_SCRAPE=1. Andere Regionen: scrape_from_club_cloud (unverändert).
      unless ENV["FORCE_LEGACY_BBV_SCRAPE"] == "1"
        Rails.logger.warn("ClubCloudScraper(BBV league #{@league.id}): deprecated — BBV läuft über NuLiga. Übersprungen.")
        return nil
      end
      @league_url, _ = @league.scrape_single_bbv_league(organizer, @opts)
    else
      scrape_from_club_cloud
    end
    nil
  end

  def scrape_from_club_cloud
    @logger = @opts[:logger] || Logger.new("#{Rails.root}/log/scrape.log")
    season = @league.season
    organizer = @league.organizer
    @league_url = nil

    if organizer.blank? || !organizer.is_a?(Region)
      @logger.info "===== scrape ===== Problem scraping league - e146"
      return
    end

    url = organizer.public_cc_url_base
    league_p = "sb_spielplan.php?p=#{organizer.cc_id}--#{season.name}-#{@league.cc_id}#{"-#{@league.cc_id2}" if @league.cc_id2.present?}"
    @league_url = url + league_p
    Rails.logger.info "reading #{@league_url}"
    uri = URI(@league_url)
    league_html = http_get(uri)
    league_doc = Nokogiri::HTML(league_html)

    # TODO what's the following code about??
    if @league.source_url.present?
      staffel_link = @league.source_url
      Rails.logger.info "reading #{staffel_link}"
      uri = URI(staffel_link)
      staffel_html = http_get(uri)
      staffel_doc = Nokogiri::HTML(staffel_html)
      details_table = staffel_doc.css("aside > section > table")[0]
      skip = false
      details_table.css("tr").each do |tr|
        next unless tr.css("td")[0].text == "Quelle"

        skip = true
        ref = tr.css("a")[0].andand["href"]
        Rails.logger.info "==== scrape ==== This league must be scraped from source #{ref}"
        break
      end
      return if skip
    end

    parse_teams(league_doc, url)
    parse_parties(league_doc, url)
    build_game_plan(@disciplines)

    if @game_plan_data && @game_plan_data[:rows].present?
      save_game_plan
    end
  end

  def parse_teams(league_doc, url)
    # scrape league teams
    team_entries = cc_team_entries(league_doc)
    @clubs_cache = []
    @league_teams_cache = []
    @league_team_players = nil
    parse_linked_teams(team_entries, url)
    add_schedule_teams(league_doc)
    Rails.logger.info "==== scrape ==== Error - No Teams for league #{@league.name}" if @league_teams_cache.blank?
  end

  def parse_linked_teams(team_entries, url)
    ## scrape Team Table
    team_entries.each do |team_name, team_link|
      team_url = url + team_link
      Rails.logger.info "reading #{team_url}"
      uri = URI(team_url)
      team_html = http_get(uri)
      team_doc = Nokogiri::HTML(team_html)
      team_club_table = team_doc.css("aside > section > table")[2]
      if team_club_table.blank?
        team_club_name = team_name.gsub(/\(.*\)$/, "").strip.gsub(/\s+\d+$/, "").gsub(/\s+[IVX]+$/, "").gsub("1.", "1. ").gsub("1.  ",
          "1. ")
        club = Club.where("synonyms ilike ?", "%#{team_club_name}%").to_a.find do |c|
          c.synonyms.split("\n").include?(team_club_name)
        end
      else
        team_club = team_club_table.css("td a")[0]
        team_club_name = team_club.text.strip
        team_club_link = team_club["href"]
        team_club_url = url + team_club_link
        Rails.logger.info "reading #{team_club_url}"
        uri = URI(team_club_url)
        team_club_html = http_get(uri)
        team_club_doc = Nokogiri::HTML(team_club_html)
        team_club_dbu_nr = nil
        # Vereinsseite kann fehlen (BLVN 2022/23: verein-details 3065 → HTTP 410). Dann ohne DBU-Nr.
        # weiter über cc_id/Name/Synonym — sonst bricht der ganze Liga-Scrape vor den Partien ab.
        team_club_doc.css("aside section table")[0]&.css("tr")&.each do |tr__|
          team_club_dbu_nr = tr__.css("td")[1].text.strip.to_i if tr__.css("td")[0].text.strip == "DBU-Nr."
        end
        params_club = team_club_link.split("p=")[1].split(/[|-]/)
        club_cc_id = params_club[3].to_i
        club_region_id = params_club[0].to_i
        club = team_club_dbu_nr&.positive? ? Club.where(dbu_nr: team_club_dbu_nr).first : nil
        club ||= ClubCcEntry.club_for(@region_id, club_cc_id)
        club ||= Club.where(cc_id: club_cc_id, region_id: club_region_id).first
        club ||= Club.where(name: team_club_name).first
        if club.blank?
          club = Club.where("synonyms ilike ?", "%#{team_club_name}%").to_a.find do |cb|
            cb.synonyms.split("\n").include?(team_club_name)
          end
        end
      end
      if club.blank?
        Rails.logger.info "Error club #{team_club_name} unknown"
        next
      end

      if /billard-union.net/.match?(url)
        # Nur eine gelesene DBU-Nr. übernehmen: bei fehlender Vereinsseite (410) ist sie nil und hätte die
        # bekannte dbu_nr gelöscht (DBU-Rescrape 2026-11-25: 34 Vereine).
        club.dbu_nr = team_club_dbu_nr if team_club_dbu_nr&.positive?
      elsif club.region_id.nil? || club.region_id == @region_id
        # Nur in der Heimat-Region: Die cc_id einer Fremdlistung (Doppelmitgliedschaft, ClubCcEntry) gehört
        # nicht in clubs.cc_id — sonst kippt sie bei jedem Liga-Scrape der anderen Region.
        club.cc_id = club_cc_id
      end
      if club.changed?

        # usually clubs have a region_id, because they are scraped from the region
        club.region_id ||= @region_id

        club.global_context = @global_context
        club.save
      end
      @clubs_cache << club if club.present?
      params = team_link.split("p=")[1].split(/[-|]/)
      team_cc_id = params[5].to_i
      league_team = @league.league_teams.where(cc_id: team_cc_id).first
      # vorab aus dem Spielplan angelegtes Team (add_schedule_teams, ohne cc_id) übernehmen statt doppeln
      league_team ||= @league.league_teams.where(cc_id: nil, name: team_name).first
      league_team ||= @league.league_teams.new(cc_id: team_cc_id)
      attrs = {
        cc_id: team_cc_id,
        name: team_name,
        club_id: club.id,
        league_id: @league.id
      }
      league_team.assign_attributes(attrs)
      league_team.source_url = @league_url
      league_team.region_id = @region_id
      league_team.global_context = @global_context
      league_team.save
      @league_teams_cache << league_team
      @league_team_players ||= {}
      @league_team_players[team_name] = {}
      # scrape players of team
      players_table = team_doc.css("aside > section > table")[2]
      if players_table.present?
        players_table.css("tr").each do |tr_p|
          next unless tr_p.css("td a").present?
          next if /^(verein-details|location)/.match?(tr_p.css("a")[0]["href"])

          a_ = tr_p.css("td > a")[1]
          player_link = a_["href"]
          # squish: die CC liefert Namen teils mit Tabulatoren ("Jan\t\t Fischer", BLVN 2022/23)
          fl_name = a_.text.squish
          params = player_link.split("p=")[1].split("-")
          player_dbu_nr = params[5].to_i
          player = @league_team_players[team_name][fl_name]
          if player.blank?
            if @league.organizer.shortname == "DBU"
              player = Player.find_by_dbu_nr(player_dbu_nr)
              if player.blank?
                player = Player.find_by_fl_name_and_cc_id(fl_name, player_dbu_nr)
                if player.blank?
                  Rails.logger.info "==== scrape ==== Player #{fl_name} with dbu_nr #{player_dbu_nr}, league cc_id: #{@league.cc_id}, #{@league.name} not in dbu?! Try search by name only"
                  player = Player.find_by_fl_name(fl_name)
                end
                if player.blank?
                  Rails.logger.info "==== scrape ==== Player #{fl_name} with dbu_nr #{player_dbu_nr}, league cc_id: #{@league.cc_id}, #{@league.name} not in dbu?! Looking up or creating..."

                  # Use PlayerFinder to prevent duplicates
                  firstname = fl_name.split(/\s+/)[0]
                  lastname = fl_name.split(/\s+/)[1..].join(" ")
                  player = Player.find_or_create_player(
                    firstname: firstname,
                    lastname: lastname,
                    dbu_nr: player_dbu_nr,
                    club_id: club&.id,
                    region_id: @region_id,
                    season_id: @league.season_id,
                    allow_create: true
                  )

                  if player.present?
                    Rails.logger.info "==== scrape ==== Player #{fl_name} (ID: #{player.id}) found/created with dbu_nr #{player_dbu_nr}"
                    player.source_url ||= team_url if player.source_url.blank?
                    player.global_context = @global_context
                    player.save if player.changed?
                  else
                    Rails.logger.error "==== scrape ==== Failed to find/create player #{fl_name} with dbu_nr #{player_dbu_nr}"
                  end
                  sp_args = {
                    season_id: @league.season_id,
                    player_id: player.id,
                    club_id: club.id
                  }
                  SeasonParticipation.where(sp_args).first ||
                    (sp = SeasonParticipation.new(sp_args)
                     sp.region_id = @region_id
                     sp.global_context = @global_context
                     sp.save)
                else
                  player.assign_attributes(dbu_nr: player_dbu_nr)
                  if player.new_record?
                    player.source_url ||= team_url
                  end
                  if player.changed?
                    player.region_id = @region_id
                    player.global_context = @global_context
                    player.save
                  end
                end
              end
            else
              player = Player.find_by_fl_name_and_cc_id(fl_name, player_dbu_nr)
              player ||= Player.find_by_fl_name_and_dbu_nr(fl_name, player_dbu_nr)
              # Nur über den Namen: nur wenn eindeutig — sonst bekäme ein Namensvetter die fremde cc_id
              # (global, repliziert an alle Server; „Jan Fischer“ gibt es 6×).
              by_name = Player.where(fl_name: fl_name).limit(2).to_a
              player ||= by_name.first if by_name.size == 1
              if player.blank?
                # Früher: raise → der ganze Liga-Scrape brach vor den Partien ab. Jetzt: Spieler auslassen,
                # seine Einzelspiele stehen ohne Spieler; die Liga läuft weiter.
                Rails.logger.info "==== scrape ==== Player #{fl_name} (cc #{player_dbu_nr}) in region #{@league.organizer.shortname}, " \
                  "league cc_id: #{@league.cc_id}, #{@league.name}: #{(by_name.size > 1) ? "mehrdeutig" : "unbekannt"} — übersprungen"
                next
              else
                player.assign_attributes(cc_id: player_dbu_nr)
              end
            end
          end
          @league_team_players[team_name][fl_name] = player

          seeding = Seeding.where(league_team: league_team, player: player).first
          seeding ||= league_team.seedings.new(player: player)
          tr_p.css("table > tr > td").each do |td|
            next unless /#{fl_name}/.match?(td.text)

            role = td.text.match(/#{fl_name}.*\((.*)\)/).andand[1]
            seeding.role = role
            break
          end
          if seeding.changed?
            seeding.region_id = @region_id
            seeding.global_context = @global_context
            seeding.save!
          end
        end
      end
      league_team.reload
    end
  end

  # Mannschaften der Staffel als [[name, sb_mannschaft-Link], ...]. Zwei Quellen:
  # 1. Tabellen-Übersicht (Platz/Mannschaft) — sobald Spiele gewertet sind.
  # 2. Vor Saisonbeginn zeigt die ClubCloud statt der Tabelle eine „Mannschaft"-Liste (in <center>,
  #    daher vom Tabellen-Selektor nicht erfasst) mit verein-mannschaften-Links. Die Team-ID daraus
  #    führt zur gleichen Teamseite (sb_mannschaft.php?p=<Staffel>-<Team>) wie der Tabellen-Link.
  def cc_team_entries(league_doc)
    team_table = league_doc.css("aside > section > table > tr > td > table")[0]
    if team_table.present?
      return team_table.css("tr").filter_map do |tr|
        next unless tr.css("td").count.positive?

        team_a = tr.css("td")[1].css("a").andand[0] || tr.css("td")[2].css("a").andand[0]
        [team_a.text.strip, team_a["href"].gsub("mannschaftsplan", "mannschaft")]
      end
    end

    list_table = league_doc.css("aside > section table").find do |t|
      t.css("th").map { |th| th.text.strip } == ["Mannschaft"]
    end
    return [] if list_table.blank?

    staffel_p = cc_staffel_param(league_doc)
    list_table.css("a[href^='verein-mannschaften']").map do |a|
      team_cc_id = a["href"].split("p=")[1].split(/[-|]/)[5]
      [a.text.strip, "sb_mannschaft.php?p=#{staffel_p}-#{team_cc_id}"]
    end
  end

  # Teams, die im Spielplan stehen, aber (noch) nicht verlinkt sind: Sobald erste Spiele gewertet sind,
  # ersetzt die ClubCloud die „Mannschaft"-Liste durch die Tabelle — die enthält aber nur Teams, die schon
  # gespielt haben. Die übrigen stehen nur im Spielplan, als Name + Vereinswappen (images/wappen/<Verein-cc_id>).
  # Daraus ein LeagueTeam ohne cc_id anlegen, damit alle Begegnungen sofort entstehen; cc_id, Kader und
  # Seedings trägt parse_linked_teams nach, sobald das Team in der Tabelle verlinkt ist (Match per Name).
  def add_schedule_teams(league_doc)
    league_doc.css("aside > section table img[src*='images/wappen/']").each do |img|
      team_name = img["title"].to_s.sub(/\AWappen\s+/, "").strip
      next if team_name.blank? || @league_teams_cache.any? { |lt| lt.name == team_name }

      club_cc_id = img["src"][%r{wappen/(\d+)}, 1].to_i
      club = ClubCcEntry.club_for(@region_id, club_cc_id) || Club.where(cc_id: club_cc_id, region_id: @region_id).first
      if club.blank?
        Rails.logger.info "==== scrape ==== Team #{team_name}: Verein cc_id #{club_cc_id} unbekannt — übersprungen"
        next
      end

      league_team = @league.league_teams.where(name: team_name).first
      league_team ||= @league.league_teams.new(name: team_name, club_id: club.id)
      if league_team.new_record?
        league_team.source_url = @league_url
        league_team.region_id = @region_id
        league_team.global_context = @global_context
        league_team.save
      end
      @league_teams_cache << league_team
      @league_team_players ||= {}
      @league_team_players[team_name] ||= {}
    end
  end

  # p-Parameter der Staffel (<Verband>--<Saison>-<Liga>-<Staffel>). Die Seite kennt die Staffel auch
  # dann, wenn die League kein cc_id2 hat (z.B. ndbv Landesliga Pool: "-359" → Staffel 11).
  def cc_staffel_param(league_doc)
    href = league_doc.at_css("a[href^='sb_spielplan_drucken.php']")&.[]("href")
    return href.split("p=")[1] if href.present?

    league_p = @league_url.split("p=")[1]
    @league.cc_id2.present? ? league_p : "#{league_p}-0"
  end

  # Robustes Datums-Parsing für CC-Spielplan-Zellen. `DateTime.parse` ist zu lax und erzeugt bei malformten
  # Zellen stille Garbage-Datteln: "21.02.206"→0206-02-21, "21.02.20"→2021, "9.1.1"→2009, "21.2."→HEUTE,
  # "01.01.1970"→1970. Wir extrahieren nur ein echtes DD.MM.YYYY (+optional HH:MM) mit 4-stelligem, plausiblem
  # Jahr (2000..2100) — alles andere → nil (statt Garbage, das dann als Party-Datum landet).
  def parse_cc_datetime(raw)
    s = raw.to_s.gsub("<br>", " ").gsub(" Uhr", "")
    m = s.match(/(\d{1,2})\.(\d{1,2})\.(\d{4})(?:[^\d]+(\d{1,2}):(\d{2}))?/)
    return nil unless m
    return nil unless m[3].to_i.between?(2000, 2100)

    DateTime.parse("#{m[1]}.#{m[2]}.#{m[3]} #{m[4] || "00"}:#{m[5] || "00"}")
  rescue
    nil
  end

  def parse_parties(league_doc, url)
    header = []
    # Liga ohne Teams (z.B. Relegation): parse_teams returnt früh und setzt @league_teams_cache NICHT
    # → war nil → `.find` crashte (Z.397). Ohne Teams gibt es nichts zu matchen → überspringen.
    return if @league_teams_cache.blank?
    # Spielplan-Tabelle per Inhalt finden (Zeile mit HEIM- UND GAST-Header) statt per hartem Index [2].
    # Grund: manche Ligen (z.B. Senioren) führen das Wort "Location" in der Spielplan-Tabelle selbst →
    # die alte Heuristik (/Location/ → [3]) wechselte auf die nicht existente Tabelle [3] → nil →
    # Liga übersprungen → 0 Ergebnisse (Standings all-zero). Inhaltsbasiert ist das robust.
    tables = league_doc.css("aside > section > table")
    table = tables.find do |t|
      t.css("tr").any? do |tr|
        hs = tr.css("th").map { |x| x.text.strip.downcase }
        hs.include?("heim") && hs.include?("gast")
      end
    end
    table ||= tables[2] # Fallback auf alten Index, falls keine HEIM/GAST-Zeile gefunden
    if table.nil?
      Rails.logger.info "==== scrape ==== parse_parties: keine Spielplan-Tabelle für #{url} — Liga übersprungen"
      return
    end
    @game_plan_data = League::GAME_PARAMETER_DEFAULTS[@league.branch.name.downcase.to_sym].compact
    @game_plan_data[:rows] = []
    @disciplines = {}
    last_cc_id = 0
    remarks = nil
    round_name = nil
    non_shootout_games = 0
    # scrape game results
    shift = 0
    party_count = 0
    table.css("tr").each do |tr|
      th_texts = tr.css("th").map { |th_| th_.text.strip }
      # Spalten-Header per Inhalt erkennen (HEIM + GAST) — unabhaengig von der th-Klasse. Manche
      # ClubCloud-Instanzen (z.B. blmr.club-cloud.de) geben AUCH der Spalten-Header-Zeile class='bb1',
      # wodurch sie sonst von der naechsten Regel als Rundenname verschluckt wuerde (header bleibt []
      # -> jede Datenzeile "ScrapeError problem with header []", nichts importiert). ndbv.de unveraendert.
      is_column_header = th_texts.any? { |t| t.casecmp?("heim") } && th_texts.any? { |t| t.casecmp?("gast") }
      if is_column_header
        header = th_texts
        header.pop while header.last == "" # nachgestellte Leer-Spalten weg -> Pattern-Match Z.319/344
        shift = (tr.css("th")[0]["colspan"].to_i == 2) ? 1 : 0
      elsif tr.css("th").count > 0 && tr.css("th")[0][:class] == "bb1"
        round_name = tr.css("th").text
      elsif tr.css("th").count > 1
        header = tr.css("th").map(&:text)
        shift = (tr.css("th")[0]["colspan"].to_i == 2) ? 1 : 0
      elsif tr.css("td").count.positive?
        next if tr.css("td").count < 3

        if [%w[Spieltag Termin Heim Erg. Gast
          Punkte], %w[Spieltag Termin Heim Erg. Gast Punkte Gastgeber]].include?(header)
          shift = tr.css("td")[0].text.to_i.zero? ? 1 : 0
          if shift == 1
            td_ = tr.css("td")[0]
            if (remark_a = td_.css("a")).present?
              remarks = remark_a[0]["title"].gsub("Memo: ", "")
            end
          end
          next if tr.css("td").count < 8

          day_seqno = tr.css("td")[0 + shift].text.to_i
          date = parse_cc_datetime(tr.css("td")[1 + shift].inner_html)
          league_team_a_name = tr.css("td")[2 + shift].text.strip
          league_team_a = @league_teams_cache.find { |lt| lt.name == league_team_a_name }
          league_team_b_name = tr.css("td")[6 + shift].text.strip
          league_team_b = @league_teams_cache.find { |lt| lt.name == league_team_b_name }
          next if league_team_a.nil? || league_team_b.nil?
          result_a = tr.css("td")[4 + shift].css("a")[0]
          result_text = tr.css("td")[4 + shift].text.strip
          points = tr.css("td")[7 + shift].text.strip
        elsif header == ["ST", "TERMIN", "HEIM", "", "GAST"] || header == ["ST", "TERMIN", "HEIM", "", "GAST", "GASTGEBER"]
          if shift == 1
            td_ = tr.css("td")[0]
            if (remark_a = td_.css("a")).present?
              remarks = remark_a[0]["title"].gsub("Memo: ", "")
            end
          end
          # Zeile ohne vollständige HEIM/Erg./GAST-Spalten (spielfrei/Trenner) überspringen. GAST steht in
          # td[shift + 6]; GASTGEBER/Punkte sind optional — ohne GASTGEBER-Spalte (z.B. ndbv Pool) hat eine
          # vollständige Zeile nur 7 + shift td (vorher starr < 8 → jede Pool-Begegnung verworfen).
          next if tr.css("td").count < shift + 7
          day_seqno = tr.css("td")[shift + 0].text.to_i
          date = parse_cc_datetime(tr.css("td")[shift + 1].inner_html)
          league_team_a_name = tr.css("td")[shift + 2].text.strip
          league_team_a = @league_teams_cache.find { |lt| lt.name == league_team_a_name }
          league_team_b_name = tr.css("td")[shift + 6].text.strip
          league_team_b = @league_teams_cache.find { |lt| lt.name == league_team_b_name }
          next if league_team_a.nil? || league_team_b.nil?
          result_a = tr.css("td")[shift + 4].css("a")[0]
          result_text = tr.css("td")[shift + 4].text.strip
          points = tr.css("td")[shift + 8].andand.text.andand.strip
        else
          Rails.logger.info "Error - ScrapeError problem with header #{header}"
          next
        end
        party_url = @league_url
        # scrape game result details
        if result_a.present?
          result = result_a.text
          remarks = nil
          club = nil
          game_report_link = result_a.andand["href"]
          params = game_report_link.split("p=")[1].split(/[-|]/)
          party_cc_id = params[5].to_i # 10--2022/2023-46-0-4181
          party_cc_id ||= last_cc_id + 1
          # Find party by teams/date, regardless of cc_id
          party = @league.parties.where(
            day_seqno: day_seqno,
            round_name: round_name,
            league_team_a: league_team_a,
            league_team_b: league_team_b
          ).first
          # Fallback: bestehende Party per (ligaweit eindeutiger) cc_id finden, falls round_name
          # zwischen Scrape und Bestand abweicht — verhindert Dubletten mit gleicher cc_id.
          party ||= @league.parties.where(cc_id: party_cc_id).first if party_cc_id.present?
          # If a result/cc_id is now available, update the party
          if party && party.cc_id.nil? && party_cc_id.present?
            party.assign_attributes(cc_id: party_cc_id, round_name: round_name, data: {result: result, points: points}.compact)
            party.save if party.changed?
          elsif party.nil?
            party = @league.parties.new(
              day_seqno: day_seqno,
              round_name: round_name,
              league_team_a: league_team_a,
              league_team_b: league_team_b,
              cc_id: party_cc_id,
              data: {result: result, points: points}.compact,
              region_id: @region_id,
              global_context: @global_context
            )
            party.save
          elsif party && result.to_s =~ /\d/ &&
                (party.data&.dig("result") || party.data&.dig(:result)).to_s != result.to_s
            # Re-Scrape-Reparatur: bestehende Party MIT cc_id hatte leeres/abweichendes Ergebnis.
            # Der alte Code setzte data NUR beim Erst-Import (cc_id.nil?), nie beim Re-Scrape →
            # einmal leer angelegte Parties blieben für immer leer (Standings zählte sie ungespielt).
            # Jetzt: bei vorliegendem Ziffern-Ergebnis nachtragen/korrigieren.
            party.assign_attributes(data: {result: result, points: points}.compact)
            party.save if party.changed?
          end
          last_cc_id = party_cc_id
          game_report_url = url + game_report_link
          Rails.logger.info "reading #{game_report_url}"
          uri = URI(game_report_url)
          game_report_html = http_get(uri)
          party_url = game_report_url
          game_report_doc = Nokogiri::HTML(game_report_html)
          game_report_table = game_report_doc.css("aside > section > table")[2]
          td_ = game_report_table.css("tr > td").find { |td| td.text =~ /Gastgeber:/ }
          if td_.present?
            club_name = td_.css("strong")[0].text.strip.gsub("1.", "1. ").gsub("1.  ", "1. ").gsub(/\s\s+/, " ")
            club = @clubs_cache.find { |c| c.synonyms.split("\n").include?(club_name) }
            club ||= Club.where("synonyms ilike '%#{club_name}%'").first
            if club.blank?
              Rails.logger.info "Format Error 0 Party[#{party&.id}]"
              next
            end
            location_a = td_.css("a")[0]
            location_link = location_a["href"]
            location_text = td_.text
            _t, _club_name, location_name, location_street, location_town, location_tel =
              location_text.match(/Gastgeber: (.*) Location:\s*(.*) - (.*) in ([^(]*)(\(.*\))/).to_a.map(&:strip)
            if location_name.present?
              location_params = location_link.split("p=")[1].split(/[-|]/)
              location_dbu_nr = location_params[1].to_i
              location = Location.where("address ilike ?", "#{location_street}%").first
              unless location.present?
                location = Location.new(
                  name: location_name,
                  address: "#{location_street}, #{location_town}#{" #{location_tel}".presence}",
                  organizer: club
                )
              end
              location.dbu_nr = location_dbu_nr if /billard-union.net/.match?(url)
              location.source_url ||= url + location_link unless /billard-union.net/.match?(url)
              if location.changed?
                location.region_id = @region_id
                location.global_context = @global_context
                location.save
              end
              club_location = ClubLocation.where(club: club, location: location).first
              unless club_location.present?
                (cl = ClubLocation.new(club: club, location: location)
                 cl.region_id = @region_id
                 cl.global_context = @global_context
                 cl.save)
              end
            end
          end

          if party.blank? || party.party_games.blank? || !@opts[:optimize_api_access]
            party ||= @league.parties.new(
              cc_id: party_cc_id,
              day_seqno: day_seqno,
              round_name: round_name,
              league_team_a: league_team_a,
              league_team_b: league_team_b
            )
            party_attrs = {
              day_seqno: day_seqno,
              round_name: round_name,
              date: date,
              remarks: {remarks: remarks.to_s},
              cc_id: party_cc_id,
              data: {result: result, points: points}.compact,
              league_team_a: league_team_a,
              league_team_b: league_team_b,
              source_url: party_url,
              host_league_team: @league_teams_cache.find { |lt| lt.club_id == club.andand.id } || league_team_a,
              location: league_team_a.andand.club.andand.location
            }.compact
            party.assign_attributes(party_attrs)
            if party.changed?
              party.region_id = @region_id
              party.global_context = @global_context
              party.save
            end
            party_count += 1
            if @opts[:only_first_n_parties].present? && party_count > @opts[:only_first_n_parties].to_i
              break
            end

            Party.where({
              day_seqno: day_seqno,
              round_name: round_name,
              league_team_a: league_team_a,
              league_team_b: league_team_b,
              cc_id: nil,
              league: @league
            }).destroy_all

            # read Game Report
            game_detail_table = game_report_doc.css("aside > section > table")[3]
            if /MGD \(Heim\)/.match?(game_detail_table.text)
              game_detail_table = game_report_doc.css("aside > section > table")[4]
            end
            structure = ""
            seqno = nil
            party_games = {}
            players_a = []
            players_b = []
            row_index = -1
            game_seqno = 0
            # scrape party game details
            games_per_round = 0
            tables = @game_plan_data[:tables].presence || 0
            game_detail_table.css("tr").each do |tr_g|
              max_balls = {}
              if tr_g.css("th").count.positive?
                if tr_g.css("th").count == 1 && tr_g.css("th").text.strip == "SPIELBERICHT"
                  structure = ""
                else
                  header_g = tr_g.css("th").map(&:text)
                  if header_g == %w[Spieltag Termin Heim Erg. Gast Punkte]
                    header_g
                  elsif header_g == ["Partie-Nr.", "Heim-Mannschaft", "", "Gast-Mannschaft", "Datum"]
                    structure = "party"
                  elsif header_g.include?("Heim-Spieler") && header_g.include?("Gast-Spieler") &&
                      (brett_label = header_g.find { |h| h == "Paarung" || h == "Brett" })
                    # runde+brett: praesenzbasiert (Heim-/Gast-Spieler + Brett/Paarung), robust gegen
                    # Instanz-Varianten — z.B. billard-niederrhein.de: Rundenname in header_g[1] und
                    # "Erg."-Spalte leer ("") statt beschriftet. Nur Spaltenpraesenz zaehlt, nicht das
                    # exakte Label-Array; td-Layout ist identisch (7 Spalten, Erg. an gleicher Position).
                    @game_plan_data[:bez_brett] = brett_label
                    raise StandardError, "Format Error 1 Party[#{party.id}] header_g=#{header_g.inspect}" unless (m = header_g[1].match(/Runde (\d+)/))

                    structure = "runde+brett"
                    r_no = m[1].to_i

                    seqno = nil
                    row_index += 1
                    @game_plan_data[:rows][row_index] = {type: "Neue Runde", r_no: r_no}
                    tables = [tables, games_per_round].max
                    games_per_round = 0

                  elsif header_g.include?("Heim-Spieler") && header_g.include?("Gast-Spieler")
                    raise StandardError, "Format Error 2 Party[#{party.id}] header_g=#{header_g.inspect}" unless (m = header_g[1].match(/Runde (\d+)/))

                    structure = "runde"
                    r_no = m[1].to_i
                    seqno = nil
                    row_index += 1
                    @game_plan_data[:rows][row_index] = {type: "Neue Runde", r_no: r_no}
                    tables = [tables, games_per_round].max
                    games_per_round = 0

                  else
                    raise StandardError, "Format Error 3 Party[#{party.id}] unbekanntes header_g=#{header_g.inspect}"
                  end
                end
              elsif tr_g.text.match(/(MGD \(Heim\)|MGD \(Gast\)|BED)/).present?
                case tr_g.text
                when /MGD \(Heim\)/
                  # TODO: MDG
                when /MGD \(Gast\)/
                  # TODO: MDG
                when /BED/
                  # TODO: BED
                else
                  raise StandardError, "Format Error Party[#{party.id}]"
                end
              elsif tr_g.text.strip.blank?
                # ignore
              elsif structure == "party"
                party_attrs.merge!(
                  party_no: tr_g.css("td")[0].text.strip.to_i,
                  reported_at: (
                    DateTime.parse(tr_g.css("td")[8].text.strip) unless /Termin folgt/.match?(tr_g.css("td")[8].text))
                )
              elsif %w[runde runde+brett].include?(structure)

                if structure == "runde" && tr_g.css("td")[2]&.text&.match(/\d-\d/)
                  structure = "runde+brett"
                end
                shift2 = (structure == "runde+brett") ? 1 : 0
                seqno = tr_g.css("td")[0].text.strip.to_i if tr_g.css("td")[0].text.strip.present?
                if tr_g.css("td")[0].text.strip.blank? && tr_g.css("td")[1].text.strip.present?
                  if /Bälle:|Punkte:/.match?(tr_g.text)
                    result_detail = tr_g.text.strip.split(/\u00A0+/).map { |s| s.split(/\s+/) }.to_h
                    party_games[seqno][:data][:result].merge!(result_detail).compact!
                    @game_plan_data[:rang_mgd] = true
                    dis_name = @game_plan_data[:rows][row_index][:type]
                    max_balls[round_name_to_s] = (result_detail["Bälle:"] || result_detail["Punkte:"]).split(/\s*:\s*/).map(&:to_i).max
                    @disciplines[dis_name][:score] || {}
                    @disciplines[dis_name][:score][round_name.to_s] = max_balls[round_name.to_s] if @disciplines[dis_name][:score][round_name.to_s].to_i < max_balls
                    if result_detail["Aufn.:"].present?
                      innings = result_detail["Aufn.:"].split(/\s*:\s*/).map(&:to_i).first
                      if @disciplines[dis_name][:inning].to_i < innings
                        @disciplines[dis_name][:inning] = innings
                        @disciplines[dis_name][:inning_occurence] = 1
                      elsif @disciplines[dis_name][:inning].to_i == innings
                        @disciplines[dis_name][:inning_occurence] += 1
                      end
                    end
                  end
                elsif tr_g.css("td")[0].text.strip.blank? && tr_g.css("td")[1].text.strip.blank?
                  if /Frame \d+:/.match?(tr_g.text)
                    res = tr_g.text.strip.split(":").map(&:strip)
                    party_games[seqno].merge!(
                      res[0] => res[1]
                    )
                  elsif /Bälle:|Punkte:/.match?(tr_g.text)
                    map_ = tr_g.text.strip.encode("UTF-8", invalid: :replace, undef: :replace, replace: "")
                      .split(/\u00A0+/u) # Split on any positive number of NBSP
                      .reject { |s| s =~ /\(x\d+\)/u }
                      .map { |s| s.split(/\s+/u) }
                    Rails.logger.info "map is '#{map_.inspect}'"
                    result_detail = map_.to_h
                    party_games[seqno][:data][:result].merge!(result_detail).compact!
                    @game_plan_data[:rang_mgd] = true
                    dis_name = @game_plan_data[:rows][row_index][:type]
                    max_balls[round_name.to_s] = (result_detail["Bälle:"].presence || result_detail["Punkte:"].presence).split(/\s*:\s*/).map(&:to_i).max
                    @disciplines[dis_name][:score] ||= {}
                    @disciplines[dis_name][:score][round_name.to_s] = max_balls[round_name.to_s] if @disciplines[dis_name][:score][round_name.to_s].to_i < max_balls[round_name.to_s]
                    innings = result_detail["Aufn.:"].to_s.split(/\s*:\s*/).map(&:to_i).first.to_i
                    if innings.positive?
                      if @disciplines[dis_name][:inning].to_i < innings
                        @disciplines[dis_name][:inning] = innings
                        @disciplines[dis_name][:inning_occurence] = 1
                      elsif @disciplines[dis_name][:inning].to_i == innings
                        @disciplines[dis_name][:inning_occurence] += 1
                      end
                    end
                  else
                    player_a_fl_name = tr_g.css("td")[2].andand.text.andand.squish
                    player_b_fl_name = tr_g.css("td")[3].andand.text.andand.squish
                    player_a = @league_team_players[league_team_a.name][player_a_fl_name]
                    if player_a.blank?
                      player_a = Player.joins(:season_participations).where(season_participations: {
                        club_id: league_team_a.club_id, season_id: @league.season_id
                      }).where(fl_name: player_a_fl_name).first
                      @league_team_players[league_team_a.name][player_a_fl_name] = player_a
                    end
                    player_b = @league_team_players[league_team_b.name][player_b_fl_name]
                    if player_b.blank?
                      player_b = Player.joins(:season_participations).where(season_participations: {
                        club_id: league_team_b.club_id, season_id: @league.season_id
                      }).where(fl_name: player_b_fl_name).first
                      @league_team_players[league_team_b.name][player_b_fl_name] = player_b
                    end
                    players_a << player_a
                    players_b << player_b
                    party_games[seqno].merge!(
                      player_a_id: players_a.compact,
                      player_b_id: players_b.compact
                    )
                  end
                elsif tr_g.css("td")[0].text.strip == "Endstand:"
                  row_index += 1
                  @game_plan_data[:rows][row_index] = {type: "Gesamtsumme"}
                else
                  players_a = []
                  players_b = []
                  discipline_name = tr_g.css("td")[1].text.strip
                  discipline = Discipline.where("synonyms ilike ?", "%#{discipline_name}%").to_a.find do |dis|
                    dis.synonyms.split("\n").include?(discipline_name)
                  end
                  raise StandardError, "ERROR discipline #{discipline_name} unknown Party[#{party&.id}]" if discipline.blank?

                  @disciplines[discipline_name] ||= {}
                  addx = /:/.match?(tr_g.css("td")[5].text.strip) ? 1 : 0
                  point_relult = tr_g.css("td")[4 + addx].text.strip.split(/\s*:\s*/).map(&:to_i)
                  max_game_points = point_relult.max
                  min_game_points = point_relult.min
                  draw_game_points = (point_relult[0] == point_relult[1]) ? point_relult[0] : 0
                  row_index += 1
                  game_seqno += 1
                  home_brett = visitor_brett = nil
                  if /-/.match?(tr_g.css("td")[2].text.strip)
                    home_brett, visitor_brett = tr_g.css("td")[2].text.strip.split(/\s*-\s*/).map(&:to_i)
                  end
                  @game_plan_data[:rows][row_index] = {
                    type: discipline_name,
                    seqno: game_seqno,
                    home_brett: home_brett,
                    game_points: {
                      win: max_game_points,
                      draw: draw_game_points,
                      lost: min_game_points
                    },
                    visitor_brett: visitor_brett,
                    player_a: "TBD",
                    player_b: "TBD"
                  }
                  games_per_round += 1
                  if /shootout/i.match?(discipline_name)
                    @game_plan_data[:victory_to_nil] = [@game_plan_data[:victory_to_nil].to_i, non_shootout_games].max
                    non_shootout_games = 0
                  else
                    non_shootout_games += 1
                  end

                  player_a_fl_name = tr_g.css("td")[2 + shift2].text.squish
                  player_b_fl_name = tr_g.css("td")[4 + shift2].text.squish
                  result = tr_g.css("td")[3 + shift2].text.strip
                  result = "0:0" if result == ":"

                  if result.present?
                    sets = result.split(/\s*:\s*/).map(&:to_i).max
                    dis_name = @game_plan_data[:rows][row_index][:type]
                    if @disciplines[dis_name][:sets].blank? && @disciplines[dis_name][:sets_no].blank? && @disciplines[dis_name][:sets].to_i < sets
                      @disciplines[dis_name][:sets] = sets
                      @disciplines[dis_name][:sets_occurence] = 1
                    elsif @disciplines[dis_name][:sets].present? && @disciplines[dis_name][:sets].to_i != sets
                      @disciplines[dis_name][:sets_no] = party.cc_id
                    elsif @disciplines[dis_name][:sets].present? && @disciplines[dis_name][:sets].to_i == sets
                      @disciplines[dis_name][:sets_occurence] += 1
                    end
                  end

                  points = tr_g.css("td")[5 + shift2].text.strip
                  point_values = points.split(/\s*:\s*/).map(&:to_i)
                  if point_values.present?
                    if point_values[0] == point_values[1] && point_values[0].positive?
                      @disciplines[discipline_name][:ppu] = point_values[0]
                    elsif point_values.max > 1
                      @disciplines[discipline_name][:ppg] =
                        ([@disciplines[discipline_name][:ppg].to_i] + point_values).max
                      @disciplines[discipline_name][:ppv] =
                        ([@disciplines[discipline_name][:ppv].to_i] + point_values).min
                    end
                  end
                  player_a = nil
                  if league_team_a.present?
                    player_a = @league_team_players[league_team_a.name].andand[player_a_fl_name]
                    if player_a.blank?
                      player_a = Player.joins(:season_participations).where(season_participations: {
                        club_id: league_team_a.club_id, season_id: @league.season_id
                      }).where(fl_name: player_a_fl_name).first
                      if player_a.present? && league_team_a.present?
                        @league_team_players[league_team_a.name][player_a_fl_name] =
                          player_a
                      end
                    end
                  end
                  player_b = nil
                  if league_team_b.present?
                    if league_team_b.present?
                      player_b = @league_team_players[league_team_b.name].andand[player_b_fl_name]
                    end
                    if player_b.blank?
                      player_b = Player.joins(:season_participations).where(season_participations: {
                        club_id: league_team_b.club_id, season_id: @league.season_id
                      }).where(fl_name: player_b_fl_name).first
                      if player_b.present? && league_team_b.present?
                        @league_team_players[league_team_b.name][player_b_fl_name] =
                          player_b
                      end
                    end
                  end
                  players_a << player_a
                  players_b << player_b
                  players_a.compact!
                  players_b.compact!
                  party_games[seqno] ||= {}
                  party_games[seqno].merge!(
                    seqno: seqno,
                    discipline_id: discipline.id,
                    data: {result: {"Ergebnis:" => result, "Punkte:" => points}},
                    player_a_id: players_a.compact,
                    player_b_id: players_b.compact,
                    name: "Spiel #{seqno}::#{discipline.name}"
                  ).compact!
                end
              else
                raise StandardError, "Unexpected Format Error Party[#{party.id}]"
              end
            end
            @game_plan_data[:tables] = tables
            # save party games
            party_games.each do |seqno2, data|
              attrs = {
                party_id: party.id,
                discipline_id: data[:discipline_id],
                seqno: seqno2,
                player_a_id: Player.team_from_players(data[:player_a_id].compact).andand.id,
                player_b_id: Player.team_from_players(data[:player_b_id].compact).andand.id,
                data: data[:data],
                name: data[:name]
              }
              party_game = PartyGame.where(
                party_id: party.id,
                seqno: seqno2
              ).first || PartyGame.new(party_id: party.id, seqno: seqno2)
              party_game.assign_attributes(attrs)
              if party_game.changed?
                party_game.region_id = @region_id
                party_game.global_context = @global_context
                party_game.save
              end
            end
            # look for shootout
            res = party.data[:points].andand.split(":")&.map(&:strip)&.map(&:to_i)&.sort
            if res.present?
              @game_plan_data[:match_points][:win] = [@game_plan_data[:match_points][:win].to_i, res[1]].max
              @game_plan_data[:match_points][:lost] = [@game_plan_data[:match_points][:lost].to_i, res[0]].min
              party_games_select = party_games.select { |_k, v| v[:name] =~ /shootout/i }
              if party_games_select.present?
                data_result = party_games_select.to_a[0][1][:data][:result]["Ergebnis:"]
                if data_result != "0:0"
                  @game_plan_data[:extra_shootout_match_points] = {
                    win: res[1] - res[0],
                    lost: 0
                  }
                  @game_plan_data[:match_points][:draw] = res.min
                end
              end
            end
          end
        else
          # 46.5-02: Ungespielte Termine (kein Ergebnis-Link) über den region-scoped NATÜRLICHEN
          # Schlüssel suchen — wie der gespielte Pfad oben (Z.376) —, NICHT über einen synthetischen
          # cc_id (last_cc_id+1). Der war iterationsabhängig instabil und erzeugte bei JEDEM Re-Scrape
          # ein neues Phantom (vgl. project_cc_id_not_unique). cc_id bleibt nil, bis ein Ergebnis
          # vorliegt; der gespielte Pfad setzt dann die echte cc_id (gleicher natürlicher Schlüssel →
          # sauberer Übergang ungespielt → gespielt).
          party_attrs = {
            day_seqno: day_seqno,
            round_name: round_name,
            remarks: {remarks: remarks.to_s},
            data: {result: result_text}.compact,
            league_team_a_id: league_team_a.andand.id,
            league_team_b_id: league_team_b.andand.id,
            source_url: party_url,
            host_league_team: nil,
            location: defined?(location) ? location : league_team_a.andand.club.andand.location
          }.compact
          party = @league.parties.where(
            day_seqno: day_seqno,
            round_name: round_name,
            league_team_a: league_team_a,
            league_team_b: league_team_b
          ).first
          party ||= @league.parties.new
          party.assign_attributes(party_attrs.merge(date: date))
          if party.changed?
            party.region_id = @region_id
            party.global_context = @global_context
            party.save!
          end
          # Mehrfach-nil-cc_id-Einträge desselben Termins entfernen (den gerade upserteten behalten);
          # synthetische-cc_id-Altlast-Phantome bleiben unberührt → das räumt der Cleanup-Rake (46.5-03).
          @league.parties.where(
            day_seqno: day_seqno,
            round_name: round_name,
            league_team_a: league_team_a,
            league_team_b: league_team_b,
            cc_id: nil
          ).where.not(id: party.id).destroy_all
        end
        party
      end
    end
  end

  def build_game_plan(disciplines)
    return unless @game_plan_data && @game_plan_data[:rows].present?

    disciplines.each do |k, v|
      v_ = v.dup
      if v_[:inning_occurence].present?
        v_.delete(:inning) if v_[:inning_occurence] < 3
        v_.delete(:inning_occurence)
      end
      if v_[:sets_occurence].present?
        if v_[:sets_occurence] < 3 # || v_[:sets_no] TODO e.g. in Partie 2202 wurden nur 8 Sätze im 9-Ball gespielt!!
          v_.delete(:sets)
        end
        v_.delete(:sets_occurence)
        v_.delete(:sets_no)
      end
      @game_plan_data[:rows] = @game_plan_data[:rows].map do |row|
        row_ = row
        row_ = row_.merge(v_).compact if row_[:type] == k
        row_.sort.to_h
      end
    end
    @game_plan_data = @game_plan_data.sort.to_h
  end

  def save_game_plan
    footprint = Digest::MD5.hexdigest(@game_plan_data.inspect)
    gp_name = "#{@league.name} - #{@league.branch.name} - #{@league.organizer.shortname}"
    gp = GamePlan.find_by_name(gp_name) || GamePlan.new(name: gp_name)
    gp.assign_attributes(footprint: footprint, data: @game_plan_data)
    gp.data_will_change! if gp.changes["data"].present? && gp.changes["data"][0] != gp.changes["data"][1]
    if gp.changed?
      gp.region_id = @region_id
      gp.global_context = @global_context
      gp.save
    end
    @league.game_plan = gp
    if @league.changed?
      @league.global_context = @global_context
    end
    @league.save!
  end
end
