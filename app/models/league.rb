# frozen_string_literal: true

# == Schema Information
#
# Table name: leagues
#
#  id                 :bigint           not null, primary key
#  ba_id2             :integer
#  cc_id2             :integer
#  game_parameters    :text
#  game_plan_locked   :boolean          default(FALSE), not null
#  name               :string
#  organizer_type     :string
#  registration_until :date
#  shortname          :string
#  source_url         :string
#  staffel_text       :string
#  sync_date          :datetime
#  type               :string
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  ba_id              :integer
#  cc_id              :integer
#  discipline_id      :integer
#  game_plan_id       :integer
#  organizer_id       :integer
#  season_id          :integer
#
# Indexes
#
#  index_leagues_on_ba_id_and_ba_id2  (ba_id,ba_id2) UNIQUE
#
class League < ApplicationRecord
  include LocalProtector
  include SourceHandler
  include ProvenanceStamped
  include RegionTaggable
  include BranchTaggable

  self.ignored_columns = ["region_ids"]

  belongs_to :discipline, optional: true
  belongs_to :season, optional: true
  has_one :league_cc, -> { where(context: "nbv") }, dependent: :destroy
  # restrict statt destroy: Ein League#destroy liess die Teams sonst still stehen (2026-11-24: 3 378 Waisen aus
  # dem BA-Import 2022, abgeräumt per leagues:purge_orphan_teams). Wer eine Liga löscht, räumt Partien und Teams
  # ausdrücklich vorher ab (DuplicatePurger, CcGhostPurger, cleanup.rake) — eine Kaskade würde aus einem Klick
  # Tausende Versionen machen.
  has_many :league_teams, dependent: :restrict_with_error
  has_many :parties, dependent: :restrict_with_error
  has_many :tournaments
  belongs_to :organizer, polymorphic: true, optional: true
  belongs_to :game_plan, optional: true

  serialize :game_parameters, coder: YAML, type: Hash

  # Validations to ensure proper uniqueness
  validates :name, presence: true

  # `on: :create` GRANDFATHERT DEN ALTBESTAND (gemessen 2026-08-16: 4 430 von 6 436 Region-Ligen
  # ohne shortname, ausnahmslos `source_kind == "ba"`, Saisons 2009/10-2021/22, angelegt beim
  # einmaligen BillardArea-Import 2022). `shortname` ist ein ClubCloud-Feld — die BillardArea hat es
  # nie geliefert (fehlender shortname korreliert exakt mit fehlender cc_id). Ohne diese
  # Einschraenkung kippt jeder Massenlauf ueber Ligen an Records, die die Regel nie erfuellen
  # konnten; der source_kind-Backfill musste deshalb auf `save(validate: false)` ausweichen.
  # NICHT NACHTRAGEN: CC-Kuerzel sind Freitext und selbst inkonsistent (dieselbe Liga heisst je nach
  # Saison "BL A" oder "BZLA", "KK C"/"KKC"/"KKL C"), fuer 81 % der Faelle gibt es keine Quelle.
  validates :shortname, presence: true, if: -> { organizer_type == 'Region' }, on: :create

  # Primary uniqueness: CC IDs are the most important identifiers from scraping
  validates :cc_id, uniqueness: {
    scope: [:cc_id2, :organizer_id, :organizer_type, :season_id],
    message: "must be unique within the same organizer (cc_id + cc_id2 - season_id combination)"
   }, if: -> { cc_id.present? && organizer_type == 'Region' }

  # Secondary uniqueness: Ensure no duplicate leagues with same name and staffel
  # This is mainly for cases where cc_id might not be set yet
  #
  # `discipline_id` GEHOERT IN DEN SCOPE: ohne sie kollidieren legitim verschiedene Ligen. "Oberliga"
  # Pool und "Oberliga" Snooker derselben NBV-Saison sind zwei Ligen, ebenso "Oberliga" Karambol
  # gross/klein (gemessen: 384 Altbestands-Records in 157 solchen Gruppen). NuLiga::Importer umgeht
  # den zu engen Scope bis heute, indem es die Sparte an den Namen haengt.
  validates :name, uniqueness: {
    scope: [:season_id, :organizer_id, :organizer_type, :staffel_text, :discipline_id],
    message: "must be unique within the same region, season, and staffel"
  }, if: -> { organizer_type == 'Region' && cc_id.blank? }

  DBU_ID = Region.find_by_shortname("DBU")&.id.freeze

  GAME_PARAMETER_DEFAULTS = {
    pool: {
      substitutes: true,
      kickoff_switches_with: "set",
      match_points: {
        win: 0,
        draw: 0,
        lost: 0
      },
      extra_shootout_match_points: {
        win: 0,
        lost: 0
      },
      victory_to_nil: -1, # (*) Es werden {victory_to_nil}:0 Partie-Punkte bei einem Nichtantritt erfasst.
      handicap: nil, # (Diese Einstellung ermöglicht es, ein Handycap einzugeben.)
      plausi: nil, # (Warnung, falls ein Spieler mindestens zweimal in der screen Disziplin eingesetzt wird.)
      bez_partie: nil, # (Bezeicher in Rundenzeile: z.B. Frames, Legs, Partien, ...)
      bez_brett: nil, # (Bezeicher in Rundenzeile: z.B. Brett, Paarung, ...)
      rang_partie: nil, # (Aktivierung erlaubt, dass z.B. Partien, Frames oder Legs in der Tabelle als zusätzliche Spalte angezeigt und gewertet werden.)
      rang_mgd: nil, # (Aktivierung erlaubt, dass z.B. Mannschaftsgesamtdurchschnitt (Karambol-MGD) in der Tabelle als zusätzliche Spalte angezeigt und gewertet wird.)
      rang_kegel: nil, # (Aktivierung erlaubt, dass z.B. zusätzliche, Billard-Kegel spezifische Spalten in der Tabelle angezeigt und gewertet werden.)
      ersatzspieler_regel: 0,
      # 0: Keine Ersatzspieler-Regelung
      # 1: Ersatzspieler NUR aus direkt nachfolgender Mannschaft möglich
      # 2: Ersatzspieler aus ALLEN nachfolgenden Mannschaften möglich
      row_type_id: nil
      # 20; 10-Ball
      # 21: 10-Ball Doppel
      # 1: 14/1e
      # 2: 8-Ball
      # 25: 8-Ball Doppel
      # 22: 8-Ball Sudden Death
      # 3: 9-Ball
      # 52: 9-Ball (5er Team)
      # 23: 9-Ball Doppel
      # 26: Ausstoßen
      # 4: Gesamtsumme
      # 5: Neue Runde
      # 51: Shootout (3er Team)
      # 24: Shootout (4er Team)
    },
    karambol: {
      substitutes: true,
      match_points: {
        win: 0,
        draw: 0,
        lost: 0
      },
      kickoff_switches_with: "set",
      victory_to_nil: -1, # (*) Es werden {victory_to_nil}:0 Partie-Punkte bei einem Nichtantritt erfasst.
      handicap: nil, # (Diese Einstellung ermöglicht es, ein Handycap einzugeben.)
      plausi: nil, # (Warnung, falls ein Spieler mindestens zweimal in der selben Disziplin eingesetzt wird.)
      bez_partie: nil, # (Bezeicher in Rundenzeile: z.B. Frames, Legs, Partien, ...)
      bez_brett: nil, # (Bezeicher in Rundenzeile: z.B. Brett, Paarung, ...)
      rang_partie: nil, # (Aktivierung erlaubt, dass z.B. Partien, Frames oder Legs in der Tabelle als zusätzliche Spalte angezeigt und gewertet werden.)
      rang_mgd: nil, # (Aktivierung erlaubt, dass z.B. Mannschaftsgesamtdurchschnitt (Karambol-MGD) in der Tabelle als zusätzliche Spalte angezeigt und gewertet wird.)
      rang_kegel: nil, # (Aktivierung erlaubt, dass z.B. zusätzliche, Billard-Kegel spezifische Spalten in der Tabelle angezeigt und gewertet werden.)
      ersatzspieler_regel: 0,
      # 0: Keine Ersatzspieler-Regelung
      # 1: Ersatzspieler NUR aus direkt nachfolgender Mannschaft möglich
      # 2: Ersatzspieler aus ALLEN nachfolgenden Mannschaften möglich
      row_type_id: nil
      # 20; 10-Ball
      # 21: 10-Ball Doppel
      # 1: 14/1e
      # 2: 8-Ball
      # 25: 8-Ball Doppel
      # 22: 8-Ball Sudden Death
      # 3: 9-Ball
      # 52: 9-Ball (5er Team)
      # 23: 9-Ball Doppel
      # 26: Ausstoßen
      # 4: Gesamtsumme
      # 5: Neue Runde
      # 51: Shootout (3er Team)
      # 24: Shootout (4er Team)
    },
    snooker: {
      substitutes: true,
      match_points: {
        win: 0,
        draw: 0,
        lost: 0
      },
      victory_to_nil: -1, # (*) Es werden {victory_to_nil}:0 Partie-Punkte bei einem Nichtantritt erfasst.
      handicap: nil, # (Diese Einstellung ermöglicht es, ein Handycap einzugeben.)
      plausi: nil, # (Warnung, falls ein Spieler mindestens zweimal in der selben Disziplin eingesetzt wird.)
      bez_partie: nil, # (Bezeicher in Rundenzeile: z.B. Frames, Legs, Partien, ...)
      bez_brett: nil, # (Bezeicher in Rundenzeile: z.B. Brett, Paarung, ...)
      rang_partie: nil, # (Aktivierung erlaubt, dass z.B. Partien, Frames oder Legs in der Tabelle als zusätzliche Spalte angezeigt und gewertet werden.)
      rang_mgd: nil, # (Aktivierung erlaubt, dass z.B. Mannschaftsgesamtdurchschnitt (Karambol-MGD) in der Tabelle als zusätzliche Spalte angezeigt und gewertet wird.)
      rang_kegel: nil, # (Aktivierung erlaubt, dass z.B. zusätzliche, Billard-Kegel spezifische Spalten in der Tabelle angezeigt und gewertet werden.)
      ersatzspieler_regel: 0,
      # 0: Keine Ersatzspieler-Regelung
      # 1: Ersatzspieler NUR aus direkt nachfolgender Mannschaft möglich
      # 2: Ersatzspieler aus ALLEN nachfolgenden Mannschaften möglich
      row_type_id: nil
      # 20; 10-Ball
      # 21: 10-Ball Doppel
      # 1: 14/1e
      # 2: 8-Ball
      # 25: 8-Ball Doppel
      # 22: 8-Ball Sudden Death
      # 3: 9-Ball
      # 52: 9-Ball (5er Team)
      # 23: 9-Ball Doppel
      # 26: Ausstoßen
      # 4: Gesamtsumme
      # 5: Neue Runde
      # 51: Shootout (3er Team)
      # 24: Shootout (4er Team)
    },
    kegel: {
      substitutes: true,
      match_points: {
        win: 0,
        draw: 0,
        lost: 0
      },
      victory_to_nil: -1, # (*) Es werden {victory_to_nil}:0 Partie-Punkte bei einem Nichtantritt erfasst.
      handicap: nil, # (Diese Einstellung ermöglicht es, ein Handycap einzugeben.)
      plausi: nil, # (Warnung, falls ein Spieler mindestens zweimal in der selben Disziplin eingesetzt wird.)
      bez_partie: nil, # (Bezeicher in Rundenzeile: z.B. Frames, Legs, Partien, ...)
      bez_brett: nil, # (Bezeicher in Rundenzeile: z.B. Brett, Paarung, ...)
      rang_partie: nil, # (Aktivierung erlaubt, dass z.B. Partien, Frames oder Legs in der Tabelle als zusätzliche Spalte angezeigt und gewertet werden.)
      rang_mgd: nil, # (Aktivierung erlaubt, dass z.B. Mannschaftsgesamtdurchschnitt (Karambol-MGD) in der Tabelle als zusätzliche Spalte angezeigt und gewertet wird.)
      rang_kegel: nil, # (Aktivierung erlaubt, dass z.B. zusätzliche, Billard-Kegel spezifische Spalten in der Tabelle angezeigt und gewertet werden.)
      ersatzspieler_regel: 0,
      # 0: Keine Ersatzspieler-Regelung
      # 1: Ersatzspieler NUR aus direkt nachfolgender Mannschaft möglich
      # 2: Ersatzspieler aus ALLEN nachfolgenden Mannschaften möglich
      row_type_id: nil
      # 20; 10-Ball
      # 21: 10-Ball Doppel
      # 1: 14/1e
      # 2: 8-Ball
      # 25: 8-Ball Doppel
      # 22: 8-Ball Sudden Death
      # 3: 9-Ball
      # 52: 9-Ball (5er Team)
      # 23: 9-Ball Doppel
      # 26: Ausstoßen
      # 4: Gesamtsumme
      # 5: Neue Runde
      # 51: Shootout (3er Team)
      # 24: Shootout (4er Team)
    },
    row: {
      type: nil, # discipline etc (row_type_id)
      home_brett: nil, # e.g home-brett 2 - visitor_brett 3 : An 2 gesetzter gegen an 3 gesetzter
      visitor_brett: nil,
      player_a: "Freilos", # Name Spieler (Heim)
      player_b: "Freilos", # Name Spieler (Gast)
      sets: nil, # Gewinnsätze (default ist 1)
      score: nil, # Gewinnspiele bzw. Ausspielziel Bälle (14.1e z.B. 120)
      ppg: nil, # Partie-Punkte G - U - V
      ppu: nil,
      ppv: nil,
      mpg: nil, # Extra Match-Punkte G - V
      mpv: nil,
      inning: nil # Ausspielziel Aufnahmen (14.1e)
    },
    rows: [
      { type: "Neue Runde", r_no: 1 },
      { type: "14/1", seqno: 1,
        home_brett: nil,
        visitor_brett: nil,
        player_a: "TBD", # Name Spieler (Heim)
        player_b: "TBD", # Name Spieler (Gast)
        sets: 1, # Gewinnsätze
        score: 100, # Gewinnspiele bzw. Ausspielziel Bälle (14.1e)
        ppg: 1, # Partie-Punkte G - U - V
        ppu: 0,
        ppv: 0,
        mpg: 3, # Match-Punkte G - V
        mpv: 0,
        inning: nil } # Ausspielziel Aufnahmen (14.1e)
    ]
  }.freeze

  DEBUG = true

  DEBUG_LOGGER = Logger.new("#{Rails.root}/log/debug.log")

  REFLECTION_KEYS = %w[versions league_teams parties tournaments organizer league_plan discipline season
                       league_cc].freeze
  COLUMN_NAMES = {
    "Name" => "leagues.name",
    "Organizer" => "regions.shortname", # inner join on organizer of type region
    "Season" => "seasons.name",
    "BA_ID" => "leagues.ba_id",
    "CC_ID" => "leagues.cc_id",
    "BA_ID2" => "leagues.ba_id2",
    "CC_ID2" => "leagues.cc_id2",
    "Discipline" => "disciplines.name"
  }.freeze

  def self.search_hash(params)
    {
      model: League,
      sort: params[:sort],
      direction: sort_direction(params[:direction]),
      search: "#{[params[:sSearch], params[:search]].compact.join("&")}",
      column_names: League::COLUMN_NAMES,
      raw_sql: "(leagues.name ilike :search)
 or (regions.name ilike :search)
 or (regions.shortname ilike :search)
 or (seasons.name ilike :search)
 or (disciplines.name ilike :search)
 or (leagues.cc_id = :isearch)",
      joins: [
        :season,
        :discipline,
        "Left outer join regions on leagues.organizer_id = regions.id and leagues.organizer_type = 'Region'",
      ]
    }
  end

  def name
    "#{read_attribute(:name)}#{" #{staffel_text}" if staffel_text.present?}"
  end

  # Ligen-Reihen: dieselbe Liga heißt über die Saisons verschieden ("Bezirksliga", "Bezirksliga Pool",
  # "Bezirksliga - Pool", "Pool Bezirksliga", "Ersatzbank Ligen Pool", BLVN: "BLVN Oberliga Dreiband").
  # Schlüssel ohne Disziplinwort, Regionskürzel, Füllwort "Ligen", Bindestrich, Schrägstrich und
  # Mehrfach-Leerzeichen. Gemeinsam genutzt von League::SeriesUnifier und den Scraper-Lookups.
  def self.series_name_key(name, discipline_name = nil, region_shortname = nil)
    key = name.to_s.downcase
    [discipline_name, region_shortname].compact_blank.each do |word|
      key = key.gsub(/(?<![[:alnum:]])#{Regexp.escape(word.downcase)}(?![[:alnum:]])/, " ")
    end
    key.gsub(/(?<![[:alnum:]])ligen(?![[:alnum:]])/, " ").gsub(%r{[\s\-–/]+}, " ").strip
  end

  # Bezirks-Kürzel eines Verbands (Kürzel → Langform). BLVN schrieb bis 2021/22 "OH", "WE West",
  # "WB Nord", "2 OH", der CC-Backfill 2021/22 sogar "OH - Kreisliga" bzw. "Nord  Weserbergland";
  # ab 2022/23 ausgeschrieben mit dem Bezirk vorn.
  STAFFEL_ABBREVIATIONS = {
    "BLVN" => {"OH" => "Osnabrück / Huntegau", "WE" => "Weser / Ems", "WB" => "Weserbergland"}
  }.freeze

  def self.staffel_abbreviations(region)
    STAFFEL_ABBREVIATIONS.fetch(region.respond_to?(:shortname) ? region.shortname : region.to_s, {})
  end

  # Staffel in der Schreibweise des Verbands: Kürzel ausgeschrieben, Bezirk vorn, "n OH" →
  # "Osnabrück / Huntegau n" (eine führende 1 ist die implizite erste Staffel und entfällt),
  # "OH / A" → "Osnabrück / Huntegau A". "Neue Staffel" ist ein BA-Platzhalter → nil.
  def self.expand_staffel(staffel, region = nil)
    s = staffel.to_s.squish.presence
    return nil if s.nil? || s.casecmp?("Neue Staffel")

    abbrevs = staffel_abbreviations(region)
    return s if abbrevs.empty?

    tokens = s.split
    long_of = ->(t) { abbrevs.find { |k, _| k.casecmp?(t.to_s) }&.last }
    number = tokens.shift if tokens.size > 1 && tokens[0].match?(/\A\d+\z/) && long_of.call(tokens[1])
    if (long = long_of.call(tokens[0]))
      tokens[0] = long
      tokens.delete_at(1) if tokens[1] == "/"
      tokens << number if number && number != "1"
    end
    s = tokens.join(" ")
    long = abbrevs.values.find { |v| s.match?(/[\s\-–]#{Regexp.escape(v)}\z/i) }
    s = "#{long} #{s.sub(/[\s\-–]*#{Regexp.escape(long)}\z/i, "")}".strip if long
    s
  end

  # Staffel-Schlüssel: BA schrieb "Staffel A", die CC schreibt "A"; eine führende 1 ist die implizite
  # erste Staffel ("1 OH" = "OH"). Ligakürzel vor der Nummer entfallen (BVW/WPBV: "BL-1", "KL-2", "LL-1",
  # "- 3" = "Staffel 1/2/3"), ebenso eine Sortiernummer vor einem Rundennamen (BBV-Bayernpokal ab 2017/18:
  # "2 Achtelfinale" = "Achtelfinale"). Mit `region` (Region oder Kürzel) zusätzlich über expand_staffel.
  ROUND_NAMES = /(?:runde|last|achtelfinale|viertelfinale|halbfinale|finale)(?![[:alpha:]])/
  def self.staffel_key(staffel, region = nil)
    expand_staffel(staffel, region).to_s.downcase.sub(/\Astaffel\s+/, "").sub(/\A1\s+(?=[[:alpha:]])/, "")
      .sub(/\A\d+\s+(?=#{ROUND_NAMES})/, "")
      .sub(/\A(?:[[:alpha:]]{2}-|-\s*)(?=\d)/, "").gsub(%r{[\s\-–/]+}, " ").strip.presence
  end

  def synonym_list
    synonyms.to_s.split("\n").map(&:strip).reject(&:blank?)
  end

  # Ligen des aktuellen Scopes, deren Name-Spalte oder eines der Synonyme exakt `title` ist.
  # Nach der Reihen-Bereinigung tragen alte Ligen den jüngsten Namen; ein Rescrape einer alten
  # Saison liefert aber den damaligen — ohne diesen Lookup entstünde eine Dublette.
  def self.with_name_or_synonym(title)
    t = title.to_s.strip
    where(name: t).or(where("leagues.synonyms ILIKE ?", "%#{sanitize_sql_like(t)}%")).to_a
      .select { |l| l.read_attribute(:name) == t || l.synonym_list.include?(t) }
  end

  def branch
    branch = discipline
    branch = branch.super_discipline while branch.andand.super_discipline.present?
    branch
  end

  def competition
    Competition.where(super_discipline_id: discipline_id).where("name ilike '%Mannschaft%'").first
  end

  # scrape_leagues_from_cc
  # Folgt HTTP-Redirects (302) — manche ClubCloud-Tenants (z.B. blmr.club-cloud.de) leiten auf ihre
  # oeffentliche Verbandsdomain um; plain Net::HTTP.get folgt nicht und liefert leeren Body
  # -> Liga-Liste leer -> 0 Ligen gescraped. Pendant zu http_get im ClubCloudScraper-Service.
  def self.cc_http_get(url, limit = 5) = cc_http_get_with_status(url, limit).last

  # Wie cc_http_get, liefert aber [HTTP-Code, Body] der letzten Antwort (nach Redirects) — für Aufrufer,
  # die eine Fehlerseite (403/410) von einer leeren Seite unterscheiden müssen.
  def self.cc_http_get_with_status(url, limit = 5)
    raise ArgumentError, "zu viele HTTP-Redirects für #{url}" if limit <= 0
    response = Net::HTTP.get_response(URI(url.to_s))
    case response
    when Net::HTTPRedirection then cc_http_get_with_status(URI.join(url.to_s, response["location"]).to_s, limit - 1)
    else [response.code.to_i, response.body]
    end
  end

  def self.scrape_leagues_from_cc(region, season, opts = {})
    if region.shortname == "BBV"
      # Phase 18-03: BBV läuft über NuLiga (nu_liga:import_bbv / nu_liga:daily_import). Der Alt-BBV-CC-Scrape
      # (League::BbvScraper, Billardarea) ist DEPRECATED; der Alt-CC-Server ist abgeschaltet. Notausgang für
      # Reproduktion: FORCE_LEGACY_BBV_SCRAPE=1 (Muster wie FORCE_DERIVATION_RETAG).
      unless ENV["FORCE_LEGACY_BBV_SCRAPE"] == "1"
        Rails.logger.warn("League.scrape_leagues_from_cc(BBV): deprecated — BBV läuft über NuLiga " \
                          "(nu_liga:import_bbv). Übersprungen. Notfall: FORCE_LEGACY_BBV_SCRAPE=1.")
        return
      end
      scrape_bbv_leagues(region, season, opts)
    else
      # Seit 28./29.11.2026 liefert sb_spielplan.php regionsweise 403 — Liga-Seiten dann per POST (tm*.php).
      return scrape_leagues_from_cc_tm(region, season, opts) if region.cc_tm_league_pages?

      # Rollover-Guard (CC-Incident 2026-07-16): fehlt die Saison im CC-Saison-Selektor, liefert
      # sb_spielplan.php Daten einer anderen Saison (Links tragen trotzdem die angefragte Saison,
      # der season_name-Filter unten greift also NICHT). Siehe Region#cc_season_available?.
      unless region.cc_season_available?(season)
        Rails.logger.warn "===== scrape ===== League.scrape_leagues_from_cc(#{region.shortname}): " \
                          "#{region.cc_season_guard_reason(season)} — übersprungen (Rollover-Guard)"
        return
      end
      # return unless region.shortname == "BVBW"
      url = region.public_cc_url_base
      leagues_url = "#{url}sb_spielplan.php?eps=100000&s=#{season.name}"
      Rails.logger.info "reading #{leagues_url} - region #{region.shortname} league tournaments season #{season.name}"
      leagues_html = cc_http_get(leagues_url)
      leagues_doc = Nokogiri::HTML(leagues_html)
      table = leagues_doc.css("article table.silver")[1]

      cc_list_count = 0         # Listeneinträge für diese Region/Saison (0 = Verdacht auf leere Liste)
      if table.present?
        cc_gate_deep = 0        # Change-Gate-Metrik (Phase 22): tief gescrapte Ligen
        cc_gate_skipped = 0     # Change-Gate-Metrik: unveränderte, übersprungene Ligen
        table.css("tr").each do |tr|
          cc_id2s = []
          staffel_texts = []
          next unless (a = tr.css("td a.cc_bluelink")).present?

          link = a[0]["href"]
          params = link.split("p=")[1].split(/[-|]/)
          region_cc_id = params[0].to_i
          season_name = params[2]
          league_cc_id = params[3].to_i
          next if region_cc_id != region.cc_id || season_name != season.name

          cc_list_count += 1
          title = a[0].text.strip
          short = tr.css("td")[1].text.strip
          n_staffel = tr.css("td")[2].text.strip.to_i
          staffel_link = url + link
          Rails.logger.info "reading #{staffel_link}"
          staffel_html = cc_http_get(staffel_link)
          staffel_doc = Nokogiri::HTML(staffel_html)
          details_table = staffel_doc.css("aside > section > table")[0]
          branch = nil
          skip = false
          details_table.css("tr").each do |trx|
            if trx.css("td")[0].text == "Wettbewerb"
              branch_str = trx.css("td")[1].text.split(":")[0].strip
              branch = Branch.find_by_name(branch_str)
              # do NOT break here, so we can still check for 'Quelle'
            end
            if trx.css("td")[0].text == "Quelle"
              skip = true
              break
            end
          end
          next if skip

          if n_staffel > 1
            tabstrip_a = staffel_doc.css("aside > section > table.silver ul.tabstrip li a")
            tabstrip_a.each do |ax|
              cc_id2s << ax["href"].split("p=")[1].split(/[-|]/)[4].to_i
              staffel_texts << ax.text.strip
            end
          end
          cc_id2s = cc_id2s.presence || [nil]
          cc_id2s.each_with_index do |cc_id2, ix|
            # Primary lookup: Find by CC IDs (most specific and reliable)
            # Staffel über League.staffel_key vergleichen: nach der Reihen-Bereinigung
            # (League::SeriesUnifier) steht dort evtl. "A" statt der CC-Schreibweise "Staffel A".
            league = find_or_initialize_cc_league(region, season, league_cc_id, cc_id2, title, branch, staffel_texts[ix])

            # Update league attributes - cc_id and cc_id2 are the primary identifiers
            # Vereinheitlichte Staffel-Schreibweise nicht auf die CC-Variante zurückdrehen.
            staffel = staffel_texts[ix]
            staffel = league.staffel_text if League.staffel_key(league.staffel_text, region) == League.staffel_key(staffel, region)
            attrs = { shortname: short, cc_id: league_cc_id, cc_id2: cc_id2, discipline: branch,
                      staffel_text: staffel }.compact
            league.assign_attributes(attrs)
            league.source_url = staffel_link
            if league.changed?
              league.region_id = region.id
              Rails.logger.info "League[#{league.attributes.inspect}]"
              league.save!
            end

            if opts[:league_details]
              # Change-Gate (21-02, Ebene C): unveränderte Standings → teuren Deep-Scrape überspringen.
              # Content aus dem BEREITS gefetchten staffel_doc (fetch-frei). Guard cc_season_available?
              # lief bereits oben (VOR dem Gate). commit erst NACH erfolgreichem Deep (all-or-nothing) —
              # eine Deep-Exception (siehe rescue der Methode) verhindert den commit → nächster Lauf prüft erneut.
              content = cc_standings_content(staffel_doc)
              if ScrapeFingerprint.deep?(league, "standings", content)
                cc_gate_deep += 1
                # Collect all records from league details for batch tagging
                league.scrape_single_league_from_cc(opts)
                ScrapeFingerprint.for(league, "standings").commit!(content)
              else
                cc_gate_skipped += 1
              end
            end
          end
        end
        Rails.logger.info "===== scrape ===== CC-Change-Gate #{region.shortname}: " \
                          "deep=#{cc_gate_deep} skipped_unchanged=#{cc_gate_skipped}"
      end
      ScrapeListGuard.warn_if_empty("Leagues #{region.shortname} #{season.name}", cc_list_count,
                                    League.where(season: season, organizer: region).count)
    end
  rescue StandardError => e
    Rails.logger.info "====== problem with leagues in region #{region.name} - leagues_url: #{leagues_url} e93 \
#{e} #{e.backtrace&.to_a&.join("/n")}"
    raise StandardError, "====== problem with leagues in region #{region.name} - leagues_url: #{leagues_url} e93 \
#{e} #{e.backtrace&.to_a&.join("/n")}"
  end

  # Liga-Lookup des CC-Scrapes (alter GET- und neuer POST-Weg gemeinsam): zuerst per CC-IDs, dann per Name ODER
  # Synonym (umbenannte Ligen alter Saisons tragen den damaligen CC-Titel als Synonym), sonst neu. Staffel über
  # League.staffel_key vergleichen: nach der Reihen-Bereinigung (League::SeriesUnifier) steht dort evtl. "A" statt
  # der CC-Schreibweise "Staffel A".
  def self.find_or_initialize_cc_league(region, season, league_cc_id, cc_id2, title, branch, staffel_text)
    skey = League.staffel_key(staffel_text, region)
    staffel_match = ->(l) { skey.nil? || League.staffel_key(l.staffel_text, region) == skey }
    attrs = {cc_id: league_cc_id, organizer: region, season: season, cc_id2: cc_id2}.compact
    league = League.where(attrs).detect(&staffel_match)
    return league if league.present?

    attrs = {season: season, discipline: branch, organizer: region}.compact
    League.where(attrs).with_name_or_synonym(title).detect(&staffel_match) ||
      League.new(season: season, name: title, staffel_text: staffel_text, discipline: branch, organizer: region)
  end

  # Neuer Weg (Phase 56): Liga-Seiten per POST (tmpla.php), gelesen von League::ClubCloudTmParser.
  # Eine Liga = ein POST (Kopf, Tabelle, Spielplan mit Ergebnissen); Spielberichte/Kader folgen separat.
  # POST-Budget geteilt mit dem Vereins-Scrape, wenn übergeben (opts[:post_budget]); sonst eigenes je Region.
  # Fehlerseite/HTTP-Fehler einer Liga ⇒ nur diese Liga übersprungen, nichts geschrieben, kein Fingerprint-Commit.
  TM_DEFAULT_POST_BUDGET = 60
  # Plan 56-03d: Spielberichte (PDF) + Kader je Region und Lauf, getrennt vom Liga-Budget (Rückstand ~944 am 07.12.).
  TM_DEFAULT_REPORT_BUDGET = 50
  TM_SCRAPER_OPTS_EXCLUDED = %i[tm_client post_budget tm_reports report_budget report_failure_cache].freeze

  def self.scrape_leagues_from_cc_tm(region, season, opts = {})
    parser = League::ClubCloudTmParser
    budget = opts[:post_budget] || {left: TM_DEFAULT_POST_BUDGET, deferred: 0}
    client = opts[:tm_client] ||
      ClubCloudPublicClient.new(base_url: region.public_cc_url_base, fed_id: region.cc_id).tap { |c| c.budget = budget }
    begin
      overview = parser.parse_overview(client.tm_overview)
    rescue parser::UnexpectedPage, ClubCloudPublicClient::Error => e
      # Nicht nach oben werfen: der Nachtlauf iteriert alle Regionen in einem Block.
      Rails.logger.warn "===== scrape ===== League.scrape_leagues_from_cc_tm(#{region.shortname}): Übersicht nicht lesbar " \
                        "(#{e.class.name.demodulize}: #{e.message}) — Region übersprungen"
      return
    end
    unless overview.seasons.first == season.name
      Rails.logger.warn "===== scrape ===== League.scrape_leagues_from_cc_tm(#{region.shortname}): Saison #{season.name} " \
                        "ist nicht die aktuelle der tm-Übersicht (#{overview.seasons.first.inspect}) — übersprungen (Rollover-Guard)"
      return
    end

    counts = Hash.new(0)
    report_budget = opts[:report_budget] || {left: TM_DEFAULT_REPORT_BUDGET, deferred: 0}
    reports = {client: client, budget: report_budget, cache: opts[:report_failure_cache] || Rails.cache, counts: Hash.new(0)}
    opts = opts.merge(tm_reports: reports)
    # Gleichnamige Ligen derselben Sparte in verschiedenen Wettbewerbs-Gruppen (BLMR: „Verbandsliga" je für PBVRW und
    # PBVM) sind verschiedene Ligen. Ohne Unterscheidung fände der Namens-Lookup beide im selben Record ⇒ cc_id-Ping-Pong
    # und vermischte Teams/Partien. Die Gruppe wird dann zur Staffel — nur dann, damit eindeutige Ligen unverändert bleiben.
    ambiguous = overview.leagues.group_by { |e| [e.name, e.branch] }.select { |_, es| es.size > 1 }.keys.to_set
    overview.leagues.each_with_index do |entry, ix|
      # Erst die Detailseite, dann die Liga: nur sie verrät, ob die Liga dieser Region gehört. Eine „Quelle"
      # (z. B. DBU-Bundesliga in der NBV-Liste, eigene NBV-cc_id) ist eine Spiegelung — wie im alten Weg nicht übernehmen.
      page = nil
      if opts[:league_details]
        page =
          if ix.zero? && overview.first_league.name == entry.name
            overview.first_league
          elsif budget[:left] < 1
            budget[:deferred] += 1
            counts[:deferred] += 1
            next
          else
            parser.parse_league(client.tm_post("tmpla.php", entry.p))
          end
        if page.source
          counts[:foreign] += 1
          Rails.logger.info "===== scrape ===== #{region.shortname} #{entry.name}: Quelle #{page.source.truncate(60)} — übersprungen"
          next
        end
      end
      branch = Branch.find_by_name(entry.branch)
      if entry.staffeln > 1
        scrape_cc_tm_staffeln(region, season, entry, branch, page, client, parser, budget, counts, opts)
      else
        staffel = entry.group if ambiguous.include?([entry.name, entry.branch])
        result = scrape_cc_tm_league_page(region, season, entry, branch, page, client.url_for("tmpla.php", p: entry.p),
          opts, staffel: staffel)
        counts[result] += 1 if result
      end
    rescue parser::UnexpectedPage, ClubCloudPublicClient::Error => e
      counts[:failed] += 1
      Rails.logger.warn "===== scrape ===== #{region.shortname} #{entry.name}: #{e.class.name.demodulize} #{e.message} — Liga übersprungen"
    end
    Rails.logger.info "===== scrape ===== CC-Change-Gate #{region.shortname} (tm): deep=#{counts[:deep]} " \
                      "skipped_unchanged=#{counts[:skipped]} deferred=#{counts[:deferred]} failed=#{counts[:failed]} " \
                      "foreign=#{counts[:foreign]} reports=#{reports[:counts][:reports]} " \
                      "written=#{reports[:counts][:written]} unresolved=#{reports[:counts][:unresolved]} " \
                      "report_failed=#{reports[:counts][:failed]} deferred_reports=#{reports[:counts][:deferred]}"
    ScrapeListGuard.warn_if_empty("Leagues #{region.shortname} #{season.name}", overview.leagues.size,
      League.where(season: season, organizer: region).count)
  end

  # Plan 56-04b: Liga mit mehreren Staffeln — die Liga-Seite zeigt den ersten Reiter, jede weitere Staffel ist ein
  # eigener POST. Jede Staffel ist eine eigene Carambus-Liga (cc_id + cc_id2, wie im alten GET-Weg) mit eigenem Gate.
  # Nur mit Detailseite: ohne sie ist die Zuordnung Staffel → Liga unbekannt. Weicht die Reiterzahl von der Übersicht
  # ab, ist die Seite nicht die erwartete ⇒ ganze Liga übersprungen, nichts geschrieben.
  def self.scrape_cc_tm_staffeln(region, season, entry, branch, page, client, parser, budget, counts, opts)
    return if page.nil?

    unless page.staffeln.size == entry.staffeln
      raise parser::UnexpectedPage, "#{page.staffeln.size} Staffel-Reiter statt #{entry.staffeln} laut Übersicht"
    end

    page.staffeln.each do |staffel|
      staffel_page =
        if staffel.active
          page
        elsif budget[:left] < 1
          budget[:deferred] += 1
          counts[:deferred] += 1
          next
        else
          parser.parse_league(client.tm_post("tmpla.php", staffel.p))
        end
      if staffel_page.source
        counts[:foreign] += 1
        next
      end
      result = scrape_cc_tm_league_page(region, season, entry, branch, staffel_page,
        client.url_for("tmpla.php", p: staffel.p), opts, staffel: staffel.name, cc_id2: staffel.cc_id2)
      counts[result] += 1 if result
    rescue parser::UnexpectedPage, ClubCloudPublicClient::Error => e
      counts[:failed] += 1
      Rails.logger.warn "===== scrape ===== #{region.shortname} #{entry.name} #{staffel.name}: " \
                        "#{e.class.name.demodulize} #{e.message} — Staffel übersprungen"
    end
  end

  # Eine Liga-Seite (Einzelliga oder Staffel) → Carambus-Liga pflegen → Change-Gate → Deep-Scrape.
  # Ergebnis :deep / :skipped, nil = nichts zu tun (Nur-Liste ohne bestehende Liga oder ohne Detailseite).
  def self.scrape_cc_tm_league_page(region, season, entry, branch, page, url, opts, staffel: nil, cc_id2: nil)
    league = find_or_initialize_cc_league(region, season, entry.cc_id, cc_id2, entry.name, branch, staffel)
    # Nur-Liste (ohne Detailseite): Quelle unbekannt ⇒ keine neuen Ligen, nur bestehende pflegen.
    return nil if league.new_record? && page.nil?

    attrs = {shortname: entry.shortname.presence, cc_id: entry.cc_id, discipline: branch}
    if cc_id2
      # Vereinheitlichte Staffel-Schreibweise nicht auf die CC-Variante zurückdrehen (wie im alten Weg).
      same = League.staffel_key(league.staffel_text, region) == League.staffel_key(staffel, region)
      attrs[:cc_id2] = cc_id2
      attrs[:staffel_text] = same ? league.staffel_text : staffel
    end
    league.assign_attributes(attrs.compact)
    league.source_url ||= url
    if league.changed?
      league.region_id = region.id
      league.save!
    end
    return nil unless page

    content = cc_tm_standings_content(page)
    unless ScrapeFingerprint.deep?(league, "standings", content)
      cc_tm_reports(league, page, opts)
      return :skipped
    end

    stats = League::ClubCloudScraper.new(league: league, **opts.except(*TM_SCRAPER_OPTS_EXCLUDED))
      .scrape_from_tm_page(page, league_url: url)
    # Nur committen, wenn nichts übersprungen wurde — sonst gälte die Liga beim nächsten Lauf als „unverändert".
    if stats[:skipped].zero?
      ScrapeFingerprint.for(league, "standings").commit!(content)
    else
      Rails.logger.warn "===== scrape ===== #{region.shortname} #{league.name}: #{stats[:skipped]} von #{stats[:parties]} " \
                        "Partien übersprungen (Team/Verein fehlt) — Gate nicht committet"
    end
    cc_tm_reports(league, page, opts)
    :deep
  end

  # Plan 56-03d: fehlende Einzelspiele aus den Spielberichten — nach Gate bzw. Deep-Scrape, für jede Liga mit
  # Detailseite. Der Client zählt in dieser Zeit gegen das Berichts-Budget (gleicher Client ⇒ gleicher Abstand/429).
  def self.cc_tm_reports(league, page, opts)
    reports = opts[:tm_reports] or return

    client = reports[:client]
    league_budget = client.budget
    client.budget = reports[:budget]
    stats = League::ClubCloudScraper.new(league: league, **opts.except(*TM_SCRAPER_OPTS_EXCLUDED))
      .scrape_reports_from_tm_page(page, client: client, cache: reports[:cache])
    stats.each { |key, n| reports[:counts][key] += n }
  ensure
    client.budget = league_budget if client
  end

  # Gate-Content des neuen Wegs: Tabelle + Spielplanzeilen (Termin, Teams, Ergebnis, Bemerkung), deterministisch.
  def self.cc_tm_standings_content(page)
    rows = page.standings.map { |s| [s.rank, s.team_name, s.played, s.points, s.diff, s.partien].join("|") } +
      page.parties.map { |r| [r.round_name, r.day_seqno, r.date, r.team_a_name, r.team_b_name, r.result, r.remarks, r.report_cc_id].join("|") }
    rows.join("\n")
  end

  # Change-Gate-Content (21-02, Ebene C): normalisierte, ergebnistragende Zellen der HEIM/GAST-Spielplan-
  # Tabelle des Staffel-Dokuments (Selektor-Muster wie League::ClubCloudScraper#parse_parties). Eine
  # neue/geänderte Begegnung ändert eine Zeile → digest kippt → Deep-Scrape läuft. Leere/fehlende Tabelle
  # → "" (führt zu stale → deep, kein Fehl-Skip). Deterministisch sortiert = fetch-freier, stabiler Hash-Input.
  def self.cc_standings_content(staffel_doc)
    return "" if staffel_doc.nil?

    tables = staffel_doc.css("aside > section > table")
    table = tables.find do |t|
      t.css("tr").any? do |tr|
        hs = tr.css("th").map { |x| x.text.strip.downcase }
        hs.include?("heim") && hs.include?("gast")
      end
    end
    return "" if table.nil?

    table.css("tr").filter_map do |tr|
      tds = tr.css("td").map { |td| td.text.strip.gsub(/\s+/, " ") }
      next if tds.empty?

      tds.join("|")
    end.sort.join("\n")
  end
  private_class_method :cc_standings_content

  # scrape_single_league_from_cc
  def scrape_single_league_from_cc(opts = {})
    League::ClubCloudScraper.call(league: self, **opts)
  end

  def cc_id_link
    "#{organizer.public_cc_url_base}sb_spielplan.php?p=#{organizer.region_cc.andand.cc_id}--#{season.name}-#{cc_id}#{
      "-#{cc_id2}" if cc_id2.present?}"
  end

  def source
    season.id > 13 ? "ClubCloud" : "BillardArea"
  end

  @@scraping = []

  def self.scraping
    @@scraping
  end

  def self.set_scraping(ix, val)
    return unless val && @@scraping[ix].blank?

    Rails.logger.info "========== start scraping #{ix}"
    @@scraping[ix] ||= val
  end

  def fix_seqnos
    seqno = 0
    date = nil
    parties.order(:date, :id).each do |party|
      if party.date != date
        seqno += 1
        date = party.date
      end
      party.update(day_seqno: seqno)
    end
  end

  def self.logger
    DEBUG_LOGGER
  end

  # Gibt die Tabelle für Karambol-Ligen zurück
  def standings_table_karambol
    League::StandingsCalculator.new(self).karambol
  end

  # Gibt die Tabelle für Snooker-Ligen zurück
  def standings_table_snooker
    League::StandingsCalculator.new(self).snooker
  end

  # Gibt die Tabelle für Pool-Ligen zurück
  def standings_table_pool
    League::StandingsCalculator.new(self).pool
  end

  # Gibt den Spielplan gruppiert nach Hin- und Rückrunde zurück
  def schedule_by_rounds
    League::StandingsCalculator.new(self).schedule_by_rounds
  end

  def reconstruct_game_plan_from_existing_data
    League::GamePlanReconstructor.call(league: self, operation: :reconstruct)
  end

  private

  # Thin private delegation for characterization tests that call this via .send
  def analyze_game_plan_structure(party, game_plan, disciplines)
    League::GamePlanReconstructor.new(league: self).send(:analyze_game_plan_structure, party, game_plan, disciplines)
  end

  def self.scrape_bbv_leagues(region, season, opts = {})
    League::BbvScraper.scrape_all(region: region, season: season, opts: opts)
  end

  def scrape_single_bbv_league(region, opts = {})
    League::BbvScraper.call(league: self, region: region, **opts)
  end


  def self.reconstruct_game_plans_for_season(season, opts = {})
    League::GamePlanReconstructor.call(season: season, operation: :reconstruct_for_season, **opts)
  end

  def self.delete_game_plans_for_season(season, opts = {})
    League::GamePlanReconstructor.call(season: season, operation: :delete_for_season, **opts)
  end

end
