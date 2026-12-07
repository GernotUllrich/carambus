# frozen_string_literal: true

require "open-uri"

# == Schema Information
#
# Table name: regions
#
#  id                 :bigint           not null, primary key
#  address            :text
#  dbu_name           :string
#  email              :string
#  fax                :string
#  logo               :string
#  name               :string
#  opening            :string
#  public_cc_url_base :string
#  shortname          :string
#  source_url         :string
#  sync_date          :datetime
#  telefon            :string
#  website            :string
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  cc_id              :integer
#  country_id         :integer
#
# Indexes
#
#  index_regions_on_country_id  (country_id)
#  index_regions_on_shortname   (shortname) UNIQUE
#
# noinspection SpellCheckingInspection
class Region < ApplicationRecord
  include LocalProtector
  include SourceHandler
  include RegionTaggable
  include Searchable
  # TODO: check country association, because RuboCop complains
  # Unable to find an associated Rails Model for the ':country' association field
  belongs_to :country, optional: true
  has_many :clubs, dependent: :destroy
  has_many :tournaments, as: :organizer, dependent: :destroy
  has_many :player_rankings
  has_many :locations, as: :organizer, dependent: :destroy
  has_many :tables, through: :locations
  has_many :organized_tournaments, as: :organizer, class_name: "Tournament", foreign_key: :organizer_id
  has_many :organized_leagues, as: :organizer, class_name: "League", dependent: :destroy
  has_one :setting, dependent: :destroy
  has_many :leagues, as: :organizer, class_name: "League", dependent: :destroy
  has_many :players, dependent: :destroy
  has_many :season_participations, through: :players
  has_many :league_teams, through: :clubs
  has_one :region_cc, dependent: :destroy

  serialize :scrape_data, coder: YAML, type: Hash

  self.ignored_columns = ["location_url", "region_ids"]

  NON_CC = {
    "BBV" => "https://billardbayern.de/",
    "BLVSA" => "https://www.blv-sa.de/",
  }

  NON_CC_ADMIN = {
    "BBV" => "https://bbv-billard.liga.nu/cgi-bin/WebObjects/nuLigaBILLARDDE.woa/wa/home"
  }

  SHORTNAMES_CC = {
    "DBU" => "https://billard-union.net/",
    # was 'BBBV' => 'https://bbbv.club-cloud.de/',
    "BBBV" => "https://billard-brandenburg.net/",
    # "BBV",##
    # was 'BLMR' => 'https://blmr.club-cloud.de/', (302-Redirect auf eigene Domain)
    "BLMR" => "https://billard-blmr.de/",
    "BLVN" => "https://billard-niedersachsen.de/",
    "BVB" => "https://billardverband-berlin.net/",
    "BVBW" => "https://billard-bvbw.de/",
    "BVNR" => "https://billard-niederrhein.de/",
    "BVNRW" => "https://bvnrw.net/",
    "BVRP" => "https://billardverband-rlp.de/",
    "BVS" => "https://billard-ergebnisse.de/",
    "BVW" => "https://westfalenbillard.net/",
    # "HBU",
    "NBV" => "https://ndbv.de/",
    "SBV" => "https://billard-sachsen.de/"
    # Phase 12 (v0.4 TBV-Cutover): TBV auf LigaManager migriert — CC-URL entfernt,
    # damit scrape_regions public_cc_url_base=nil setzt und scrape_region_public überspringt.
  }.freeze

  #  BVB
  SHORTNAMES_ROOF_ORGANIZATION = %w[DBU].freeze
  SHORTNAMES_CARAMBUS_USERS = %w[BVBW NBV].freeze
  # SHORTNAMES_ROOF_ORGANIZATION = %w[].freeze
  # SHORTNAMES_CARAMBUS_USERS = %w[].freeze
  # SHORTNAMES_OTHERS = %w[BVB].freeze
  # SHORTNAMES_OTHERS = %w[BVW SBV TBV].freeze
  # Phase 12 (v0.4 TBV-Cutover): TBV auf LigaManager migriert — aus CC-Scrape entfernt
  # (Clubs/Turniere/Ligen iterieren alle über diese Liste). Import läuft via liga_manager:daily_import.
  SHORTNAMES_OTHERS = %w[BVB BBBV BLMR BLVN BVNR BVRP BVS BVW SBV].freeze
  SHORTNAMES_FEDERATIONS = %w[BVNRW].freeze
  SHORTNAMES_NO_CC = %w[BBV HBU BLVSA].freeze

  SHORTNAMES = SHORTNAMES_ROOF_ORGANIZATION +
    SHORTNAMES_FEDERATIONS +
    SHORTNAMES_CARAMBUS_USERS +
    SHORTNAMES_OTHERS + SHORTNAMES_NO_CC

  COLUMN_NAMES = {
    # IDs (versteckt, nur für Backend-Filterung)
    "id" => "regions.id",
    
    # Eigene Felder
    "Shortname" => "regions.shortname",
    "Name" => "regions.name",
    "Email" => "regions.email",
    "Address" => "regions.address",
  }.freeze
  
  # Searchable concern provides search_hash
  def self.text_search_sql
    "(regions.shortname ilike :search)
     or (regions.name ilike :search)
     or (regions.email ilike :search)
     or (regions.address ilike :search)"
  end
  
  def self.search_joins
    []
  end
  
  def self.search_distinct?
    false
  end

  # Die Regionen-Galerie ist der Einstieg zum Auswaehlen einer Region und wird NIE gescoped.
  # Region fuehrt selbst region_id (= eigene id) + global_context -> liefe sonst durch den globalen
  # Scope-Band-Filter und wuerde sich selbst wegfiltern (zeigte 17/20 statt aller Regionen).
  def self.scope_exempt?
    true
  end

  def self.cascading_filters
    {}
  end
  
  def self.field_examples(field_name)
    case field_name
    when 'Shortname'
      { description: "Region-Kürzel", examples: ["NBV", "BBV", "BVNR"] }
    when 'Name'
      { description: "Voller Name der Region", examples: ["Norddeutscher Billard Verband"] }
    when 'Email'
      { description: "Kontakt-E-Mail", examples: ["info@region.de"] }
    when 'Address'
      { description: "Adresse der Region", examples: ["Berlin", "Hamburg"] }
    else
      super
    end
  end

  # Effektive Anzeige-Saison für Region-Drill-Downs: aktuelle Saison, sofern die Region darin
  # Turniere ODER Ligen hat; sonst die Vorsaison (Übergangsphase am Saisonanfang).
  # H34: In der Saison-Übergangszeit (heute ≤ 15.08. des Startjahres, gleiche Schwelle wie
  # ScopeResolver#transition_previous_season) enthält die aktuelle Saison oft nur Vorab-Stubs — die
  # bloße Existenz eines Datensatzes soll dann NICHT auf current kippen, sondern die (vollständige)
  # Vorsaison anbieten. Außerhalb der Übergangszeit wie bisher.
  def effective_season
    cur = Season.current_season
    return cur if cur.nil?

    unless season_transition_window?(cur)
      return cur if tournaments.where(season_id: cur.id).exists? || leagues.where(season_id: cur.id).exists?
    end
    cur.previous || cur
  end

  # Saison-Übergangszeit: heute ≤ 15.08. des Startjahres der übergebenen Saison. Bewusst dieselbe
  # Schwelle wie ScopeResolver#transition_previous_season (H34) — bei Änderung dort mitziehen.
  private def season_transition_window?(season)
    start_year = season.name.to_s[/\A(\d{4})/, 1]&.to_i
    start_year.present? && Date.current <= Date.new(start_year, 8, 15)
  end

  def self.region_map
    regions = all.to_a
    map = regions.each_with_object({}) do |region, hash|
      hash[region.shortname] = region if region.shortname.present?
    end
    return {
      "Norddeutscher Billard-Verband" => map["NBV"],
      "Norddeutscher Billard-Verband e.V." => map["NBV"],
      "Brandenburgischer Billard-Verband" => map["BBBV"],
      "Brandenburgischer Billard-Verband e.V." => map["BBBV"],
      "Bayerischer Billardverband" => map["BBV"],
      "Bayerischer Billardverband e.V." => map["BBV"],
      "BL Mittleres Rheinland" => map["BLMR"],
      "Billard Landesverband Mittleres Rheinland" => map["BLMR"],
      "Billard Landesverband Mittleres Rheinland e.V." => map["BLMR"],
      "BLMR" => map["BLMR"],
      "Billard-Landesverband Sachsen-Anhalt e.V." => map["BLVSA"],
      "Billard Landesverband Sachsen-Anhalt" => map["BLVSA"],
      "Billard Landesverband Sachsen-Anhalt e.V." => map["BLVSA"],
      "Billard-Verband Niedersachsen e.V." => map["BLVN"],
      "Billard Landesverband Niedersachsen" => map["BLVN"],
      "Billard Landesverband Niedersachsen e.V." => map["BLVN"],
      "Billard-Verband Berlin 49/76 e.V." => map["BVB"],
      "Billard-Verband Berlin" => map["BVB"],
      "Billard-Verband Berlin e.V." => map["BVB"],
      "Billard-Verband Baden-Württemberg" => map["BVBW"],
      "Billard-Verband Baden-Württemberg e.V." => map["BVBW"],
      "BV Niederrhein" => map["BVNR"],
      "Billard-Verband Niederrhein" => map["BVNR"],
      "Billard-Verband Niederrhein e.V." => map["BVNR"],
      "Billard-Verband Rheinland-Pfalz 1989 e.V." => map["BVRP"],
      "Billard-Verband Rheinland-Pfalz" => map["BVRP"],
      "Billard-Verband Rheinland-Pfalz e.V." => map["BVRP"],
      "Billard-Verband Nordrhein-Westfalen" => map["BVNRW"],
      "Billard-Verband Nordrhein-Westfalen e.V." => map["BVNRW"],
      "BV Westfalen" => map["BVW"],
      "Billard-Verband Westfalen" => map["BVW"],
      "Billard-Verband Westfalen e.V." => map["BVW"],
      "Hessische Billard-Union" => map["HBU"],
      "Hessische Billard-Union e.V." => map["HBU"],
      "Billard-Verband Saar" => map["BVS"],
      "Billard-Verband Saar e.V." => map["BVS"],
      "Sächsischer Billard Verband" => map["SBV"],
      "Sächsischer Billard-Verband" => map["SBV"],
      "Sächsischer Billard-Verband e.V." => map["SBV"],
      "Sächsischer Billard Verband e.V." => map["SBV"],
      "Thüringer Billard-Verband" => map["TBV"],
      "Thüringer Billard-Verband e.V." => map["TBV"],
      "Deutsche Billard-Union" => map["DBU"],
      "Deutsche Billard-Union e.V." => map["DBU"]
    }
  end

  def self.search_hash(params)
    {
      model: Region,
      sort: params[:sort],
      direction: sort_direction(params[:direction]),
      search: [params[:sSearch], params[:search]].compact.join("&").to_s,
      column_names: Region::COLUMN_NAMES,
      raw_sql: "(regions.name ilike :search)
or (regions.shortname ilike :search)
or (regions.email ilike :search)
or (regions.address ilike :search)",
      joins: :country
    }
  end

  URL_MAP = {
    "nbv" => "https://e12112e2454d41f1824088919da39bc0.club-cloud.de"
  }.freeze

  # scrape_locations
  # Change-Gate-Content (Phase 23, Ebene B): normalisierte Zeilen der Location-LISTE (alle Seiten,
  # OHNE die teuren pro-Location-Detailfetches). Name/Adresse/Link je Location — eine neue/entfernte/
  # umbenannte Location oder geänderte Listen-Adresse ändert eine Zeile → digest kippt → Deep. Spiegelt
  # das Listen-Parsing von #scrape_locations (fetch-frei bzgl. Detailseiten). Fehler/leer → "" (stale →
  # deep, kein Fehl-Skip). NB: reine Detailseiten-Änderungen (z.B. Vereins-Verknüpfung) sind hier nicht
  # sichtbar — bewusste Rest-Lücke, analog zum Roster-Gate.
  def location_list_content
    base_url = public_cc_url_base
    return "" if base_url.blank? || region_cc.blank?

    first_doc = Nokogiri::HTML(Net::HTTP.get(URI(base_url + "location.php?p=#{region_cc.cc_id}|||||||1")))
    table = first_doc.css("article > section > table")[1]
    return "" if table.nil?

    no_pages = table.css("tr table tr td")[1].text.gsub(/[  ]*/, "").match(/Seite(\d+)von(\d+)/).andand[2].to_i
    rows = []
    (1..[no_pages, 1].max).each do |p_no|
      page_doc = p_no == 1 ? first_doc : Nokogiri::HTML(Net::HTTP.get(URI(base_url + "location.php?p=#{region_cc.cc_id}|||||||#{p_no}")))
      page_table = page_doc.css("article > section > table")[1]
      next if page_table.nil?

      page_table.css("tr").each do |tr|
        next if tr.css("th").count.positive?
        break if tr.css("td > table").count.positive?

        row = self.class.location_row_content(tr)
        rows << row if row
      end
    end
    rows.sort.join("\n")
  rescue StandardError => e
    Rails.logger.info "===== scrape ===== Location-Gate content error #{shortname}: #{e}"
    ""
  end

  # Change-Signal einer einzelnen Location-Listen-Zeile: normalisierte Zellen + Detail-Link (trägt
  # cc_id). Ohne Link (Kopf-/Footer-Zeile) → nil. Name/Adresse-Änderung oder neue Location → anderer
  # String → digest kippt. Rein (doc-Zeile → String), unit-testbar.
  def self.location_row_content(tr)
    a = tr.css("td a")[0]
    return nil if a.nil?

    tds = tr.css("td").map { |td| td.text.strip.gsub(/\s+/, " ") }
    "#{tds.join("|")}|#{a["href"]}"
  end

  def scrape_locations
    base_url = public_cc_url_base
    url = "location.php?p=#{region_cc.cc_id}|||||||1"
    location_url = base_url + url
    uri = URI(location_url)
    location_html = Net::HTTP.get(uri)
    location_doc = Nokogiri::HTML(location_html)
    location_table = location_doc.css("article > section > table")[1]
    # no_locs = location_table.css("th")[0].text.match(/(\d+) Locations gefunden/)[1].to_i
    no_pages = location_table.css("tr table tr td")[1].text.gsub(/[\u00A0 ]*/, "").match(/Seite(\d+)von(\d+)/)[2].to_i
    (1..no_pages).each do |p_no|
      range = (((p_no - 1) * 10 + 1)..((p_no - 1) * 10 + 10))
      page_url = base_url + "location.php?p=#{region_cc.cc_id}|||||||#{p_no}"
      uri = URI(page_url)
      location_html = Net::HTTP.get(uri)
      location_doc = Nokogiri::HTML(location_html)
      location_table = location_doc.css("article > section > table")[1]
      location_table.css("tr").each do |tr|
        next if tr.css("th").count.positive?
        break if tr.css("td > table").count.positive?

        # seqno = tr.css("td")[0].text.strip.to_i
        # logo = tr.css("td")[1].text.strip
        raise StandardError, "NO Link ?" unless tr.css("td a")[0].present?
        lnr = tr.css("td")[0].text.to_i
        next unless range.include?(lnr)
        name = tr.css("td a").text.strip
        link = tr.css("td a")[0]["href"]

        cc_id = link.split("p=")[1].split("|")[1].to_i

        addr = tr.css("td")[2].inner_html.split("<br>")[1..2]
        location = if shortname == "DBU"
                     Location.where(organizer: self).where(dbu_nr: cc_id).first
                   else
                     loc = Location.where(organizer: self).where(cc_id: cc_id).first
                     if loc.present?
                       loc
                     else
                       given_region = self
                       clubs_in_region = Club.where(region: given_region)
                       Location.where(organizer: clubs_in_region, cc_id: cc_id).first
                     end
                   end
        if location.present?
          Location.where.not(id: location.id).where("address ilike '#{addr[0]}%'")
                  .where(name: location.name).all.each do |club_location|
            location.merge_locations(club_location)
          end
        end
        location_detail_url = base_url + link
        location = find_or_create_location(addr, name, cc_id, location, location_detail_url)
        Rails.logger.info "reading #{location_detail_url}"
        uri = URI(location_detail_url)
        location_detail_html = Net::HTTP.get(uri)
        location_detail_doc = Nokogiri::HTML(location_detail_html)
        location_detail_table = location_detail_doc.css("aside > section > table")
        location_detail_table.css("tr").each do |tr_dl|
          next unless tr_dl.css("td")[0].text.strip == "Vereine"

          vereine = tr_dl.css("td")[1].css("a").to_a
          vereine.each do |v|
            vereinslink = v["href"]
            # vereins_name = v.text.strip
            club_dbu_nr = vereinslink.split("p=")[1].split("-")[3].to_i
            club = Club.find_by_dbu_nr(club_dbu_nr)
            next unless club.present?

            club_location = ClubLocation.find_by_location_id_and_club_id(location&.id, club.id)
            next if club_location.present?

            if location.present?
              cl = ClubLocation.new(
                location_id: location.id,
                club_id: club.id
              )
              cl.region_id = self.id
              cl.save
            end
          end
        end
      end
    end
  rescue StandardError => e
    Rails.logger.info "===== scrape ===== FATAL Error  #{e}, #{e.backtrace&.join("\n")}"
    raise StandardError, "FATAL Error  #{e}, #{e.backtrace&.join("\n")}" unless Rails.env == "production"
  end

  # scrape regions from Club Cloud Instances
  def self.scrape_regions
    Region.all.each do |region|
      region.assign_attributes(public_cc_url_base: SHORTNAMES_CC[region.shortname])
      region.save if region.changed?
    end
    Region.where.not(public_cc_url_base: nil).all.each do |region|
      region.scrape_region_public
    rescue StandardError => e
      Rails.logger.info "!!!!!!!!! Error: Problem #{e} #{e.backtrace&.join("\n")}"
    end
    region = Region.find_by_shortname("BBV")
    region&.scrape_region_public
  end

  def post_cc_public(action, post_options = {}, _opts = {})
    base_url = public_cc_url_base
    referer = post_options.delete(:referer)
    referer = referer.present? ? base_url + referer : nil
    if RegionCc::PATH_MAP[action].present?
      url = public_cc_url_base + RegionCc::PATH_MAP[action][0]
      read_only_action = RegionCc::PATH_MAP[action][1]
      if read_only_action
        Rails.logger.debug "[#{action}] POST #{RegionCc::PATH_MAP[action][0]} with payload #{post_options}"
      else
        # read_only
        Region.logger.debug "[#{action}] #{
          if Rails.env != "procduction"
            "WILL"
          end} POST #{action} #{RegionCc::PATH_MAP[action][0]} with payload #{post_options}"
      end
      uri = URI(url)
      http = Net::HTTP.new(uri.host.to_s, uri.port.to_i)
      http.use_ssl = true
      req = Net::HTTP::Post.new(uri.request_uri)
      req["Content-Type"] = "application/x-www-form-urlencoded"
      req["referer"] = referer if referer.present?
      req["cache-control"] = "max-age=0"
      req["upgrade-insecure-requests"] = "1"
      req["accept-language"] = "de-DE,de;q=0.9,en-US;q=0.8,en;q=0.7,fr;q=0.6"
      req["accept"] =
        "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,\
image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.9"
      req.set_form_data(post_options.reject { |_k, v| v.blank? })
      # sleep(0.5)
      res = http.request(req)
      doc = if res.message == "OK"
              Nokogiri::HTML(res.body)
            else
              Nokogiri::HTML(res.message)
            end
    end
    [res&.message, doc]
  rescue e < EOFError
    ["EOFError", nil]
  end

  # scrape_single_league_public
  def scrape_single_league_public(season, opts = {})
    league_details = opts[:league_details]
    League.scrape_leagues_from_cc(self, season, league_details:)
  end

  # These are URLs which are Errors in ClubCloud and must be ignored
  VOID_URLS = [
    "https://ndbv.de/sb_einzelergebnisse.php?p=20--2022/2023-570------100000-"
  ]
  # crape_single_tournament_public
  def scrape_tournaments_check(season_from, opts = {})
    Tournament.joins(:tournament_cc).where(organizer_id: id, organizer_type: "Region").where("season_id >= ?", season_from.id).where(source_url: nil).each do |tournament|
      Rails.logger.error "TournamentCheck ERROR: no source_url on Tournament[#{tournament.id}]}"
    end
    source_urls_todo = {}
    Tournament.joins(:tournament_cc).where(organizer_id: id, organizer_type: "Region").where("season_id >= ?", season_from.id).each do |t|
      source_urls_todo[t.id] = normalize_tournament_url(t.source_url)
    end
    source_urls_done = []
    problem_source_urls = []
    url = public_cc_url_base
    Rails.logger.info "TournamentCheck ===== scrape ===== SCRAPING TOURNAMENTS '#{url}'"
    Season.where("id >= #{season_from.id}").each do |season|
      einzel_url = url + "sb_einzelergebnisse.php?p=#{cc_id}--#{season.name}-#{opts[:tournament_cc_id]}----1-1-100000-"
      Rails.logger.info "TournamentCheck reading #{einzel_url}"
      uri = URI(einzel_url)
      einzel_html = Net::HTTP.get(uri)
      einzel_doc = Nokogiri::HTML(einzel_html)
      list_region_cc_id = self.class.cc_list_state(einzel_doc)["f"].to_i.nonzero? || cc_id
      einzel_doc.css("article table.silver").andand[1].andand.css("tr").to_a[2..].to_a.each do |tr|
        _, tournament_link = self.class.cc_tournament_row_link(
          tr.css("a")[0], region_cc_id: list_region_cc_id, season_name: season.name, page: "sb_einzelergebnisse.php"
        )
        next if tournament_link.nil?

        tournament_url = normalize_tournament_url(url + tournament_link)
        if VOID_URLS.include?(tournament_url)
          Rails.logger.error "TournamentCheck ERROR: skip erroneous URL from CC: - #{tournament_url}"
          next
        end
        tournament_cc_id_from_link = tournament_link.split("p=")[1].split("-")[3].to_i
        next if opts[:tournament_cc_id].present? && opts[:tournament_cc_id].to_i != tournament_cc_id_from_link

        region_cc_id_from_link = tournament_link.split("p=")[1].split("-")[0].to_i
        if cc_id != region_cc_id_from_link
          Rails.logger.error "TournamentCheck ERROR: mismatch region_cc_id_from_link:#{region_cc_id_from_link} and region.cc_id:#{cc_id} - #{tournament_url}"
          next
        end

        tournament_ccs = TournamentCc.where(cc_id: tournament_cc_id_from_link, context: region_cc.context).to_a
        if tournament_ccs.count > 1
          Rails.logger.error "TournamentCheck ERROR: multiple tournament_cc with cc_id:#{tournament_cc_id_from_link} - #{tournament_url}"
          next
        elsif tournament_ccs.count == 0
          Rails.logger.info "TournamentCheck TODO: tournament_cc with cc_id:#{tournament_cc_id_from_link} not yet present!! - #{tournament_url}"
          next
        end
        tournament_cc = tournament_ccs[0]

        tournament = tournament_cc.tournament
        if tournament.blank?
          Rails.logger.error "TournamentCheck ERROR: tournament_cc with cc_id:#{tournament_cc_id_from_link} without tournament - #{tournament_url}"
          next
        end
        source_url = normalize_tournament_url(tournament_url.gsub("sb_einzelergebnisse.php", "sb_meisterschaft.php"))
        tournament_source_url = normalize_tournament_url(tournament.source_url)
        if source_url != tournament_source_url
          Rails.logger.error "TournamentCheck ERROR: mismatch tournament.source_url:#{tournament.source_url} in Tournament[#{tournament.id}] without source_url from link - #{source_url}"
          problem_source_urls << [tournament.id, tournament.source_url]
          next
        end
        unless source_urls_todo.values.include?(source_url)
          Rails.logger.error "TournamentCheck TODO: source_url not in any Tournament - #{source_url}"
        end
        source_urls_done << source_url
      end
    end
    source_urls_not_done = source_urls_todo.values - source_urls_done
    t_ids_todo = source_urls_todo.to_a.select { |_k, v| source_urls_not_done.include?(v) }
    Rails.logger.info "TournamentCheck source_urls not done: Tournament[#{t_ids_todo}]"
    source_urls_new = source_urls_done - source_urls_todo.values
    Rails.logger.info "TournamentCheck source_urls new or error: #{source_urls_new.inspect}"
    Rails.logger.info "TournamentCheck problem_source_urls: #{problem_source_urls.inspect}"
  end

  # Rollover-Guard (CC-Incident 2026-07-16): ClubCloud liefert bei einer Saison, die der Tenant
  # noch nicht im Saison-Selektor anbietet, Daten einer ANDEREN Saison zurück — die Links tragen
  # dabei trotzdem die angefragte Saison, sodass der season_name-Filter im Scrape NICHT schützt.
  # Deshalb: Region/Saison nur scrapen, wenn der Selektor (select name="s") der jeweiligen Seite
  # die Saison tatsächlich enthält. Fail-closed: Selektor nicht lesbar/nicht vorhanden → false.
  # Ligen prüfen sb_spielplan.php (Default), Turniere ihre eigene Seite sb_meisterschaft.php — seit
  # 28./29.11.2026 liefert sb_spielplan.php regionsweise 403, sb_meisterschaft.php weiter 200.
  def cc_season_available?(season, page: "sb_spielplan.php")
    cc_selector_seasons(page).to_a.include?(season.name)
  end

  # Saison-Optionen aus dem CC-Saison-Selektor einer Seite. Bewusst OHNE Query-Params:
  # sb_spielplan.php?f=999 liefert auf den meisten Tenants (NBV, DBU, BVNR, …) eine leere Fehlerseite
  # ohne Selektor — die parameterlose Default-Seite trägt den Selektor (sb_meisterschaft.php am
  # 29.11.2026 bei DBU/BVBW/NBV im Browser geprüft). Memoisiert je Instanz und Seite (ein Fetch pro
  # Seite und Scrape-Lauf); nil bei Fehler/fehlendem Selektor.
  def cc_selector_seasons(page = "sb_spielplan.php")
    @cc_selector_seasons ||= {}
    @cc_selector_http_codes ||= {}
    return @cc_selector_seasons[page] if @cc_selector_seasons.key?(page)

    @cc_selector_seasons[page] =
      if public_cc_url_base.blank?
        nil
      else
        @cc_selector_http_codes[page], html = League.cc_http_get_with_status("#{public_cc_url_base}#{page}")
        doc = Nokogiri::HTML(html)
        doc.css('select[name="s"] option').map { |o| o["value"].to_s.strip }.reject(&:empty?).presence
      end
  rescue => e
    Rails.logger.warn "===== scrape ===== Region #{shortname}: CC-Saison-Selektor (#{page}) nicht lesbar " \
                      "(#{e.class}: #{e.message}) — fail-closed, Scrape wird übersprungen"
    @cc_selector_seasons[page] = nil
  end

  # Warum der Rollover-Guard greift — für die Log-Zeile der Aufrufer. Seit 28./29.11.2026 liefert
  # sb_spielplan.php regionsweise HTTP 403 (Liga-Seiten → tm*.php per POST); ohne diese Unterscheidung
  # stünde im Log „Saison fehlt im Selektor" und der Seitenumbau sähe aus wie ein Saison-Rollover.
  def cc_season_guard_reason(season, page: "sb_spielplan.php")
    code = @cc_selector_http_codes&.[](page)
    if code && !code.between?(200, 299)
      hint = (page == "sb_spielplan.php") ? "CC-Seite umgebaut (Liga-Seiten → tm*.php per POST)" : "CC-Seite umgebaut?"
      "#{page} liefert HTTP #{code} — #{hint}, kein Saison-Rollover"
    else
      "Saison #{season.name} nicht im CC-Saison-Selektor (#{page})"
    end
  end

  # Liga-Seiten dieser Region nur noch per POST (tm*.php)? Seit 28./29.11.2026 liefert sb_spielplan.php
  # regionsweise HTTP 403. Nutzt den ohnehin geholten (memoisierten) Selektor-Abruf — kein Zusatz-Request.
  # Nur 403 (beobachtet) und 410 (CC-Code für abgeschaltete Seiten) gelten als Umbau; 404/5xx/Timeout ⇒ false:
  # der alte Weg bleibt, und sein Guard sperrt fail-closed.
  TM_PAGE_GONE_CODES = [403, 410].freeze

  def cc_tm_league_pages?
    cc_selector_seasons("sb_spielplan.php")
    TM_PAGE_GONE_CODES.include?(@cc_selector_http_codes&.[]("sb_spielplan.php"))
  end

  # Die Sparte einer Turnier-Detailseite als BranchCc.
  #
  # Warum ueber die Detailseite und nicht ueber den Link: Die Turnierliste wird als
  # "Alle Sparten" geholt (`einzel_url` unten traegt keine branchId), und die Zeilen-Links
  # tragen die branchId deshalb nicht — an der echten NBV-Liste 2025/2026
  # (`test/fixtures/html/tournament_list_nbv_2025_2026.html`) ist Position 1 des
  # `p=`-Parameters ueber ALLE 61 Zeilen leer. Gefuellt ist sie nur in den Tab-Links
  # (`p=20-6-...` Pool, `-7-` Snooker, `-10-` Karambol, `-8-` Kegel).
  #
  # Die Detailseite dagegen nennt die Sparte im Klartext ("Sparte" | "Karambol"), und das
  # ist der BranchCc-NAME: `scrape_single_tournament_public` legt BranchCc-Records mit genau
  # dem Tab-Text als Namen an (siehe unten), und `league_team.rb:40` mappt "Sparte" ebenfalls
  # auf `branch_cc.name`.
  #
  # `context` MUSS in den Lookup: cc_id und Name sind nur je Kontext eindeutig.
  #
  # Ohne die Zuordnung bleibt die create-Version des TournamentCc dauerhaft ungetaggt —
  # `find_associated_region_id` leitet ueber `branch_cc -> region_cc -> region` ab
  # (Prod-Messung 2026-09-09: 1 420 ungetaggte TournamentCc-Versionen).
  def branch_cc_from_tournament_doc(tournament_doc)
    return nil if tournament_doc.blank?

    row = tournament_doc.css("aside table.silver tr").find do |tr|
      tr.css("td")[0]&.text&.strip == "Sparte"
    end
    branch_name = row&.css("td")&.[](1)&.text&.strip
    return nil if branch_name.blank?

    # Ohne Kontext KEIN Lookup: `where(context: nil, ...)` wuerde auf kontextlose Records
    # anderer Herkunft treffen und einen falschen Branch liefern — und ein falsches region_id
    # laesst die Version lautlos aus dem Strom der richtigen Region fallen.
    ctx = region_cc&.context
    return nil if ctx.blank?

    BranchCc.where(context: ctx, name: branch_name).first
  end

  # crape_single_tournament_public
  def scrape_single_tournament_public(season, opts = {})
    # Turnier-Selektor von der Turnierseite selbst: sb_spielplan.php liefert seit 11/2026 regionsweise 403.
    unless cc_season_available?(season, page: "sb_meisterschaft.php")
      Rails.logger.warn "===== scrape ===== Region #{shortname}: " \
                        "#{cc_season_guard_reason(season, page: "sb_meisterschaft.php")} " \
                        "— Turnier-Scrape übersprungen (Rollover-Guard)"
      return
    end
    tournament = nil
    url = public_cc_url_base
    Rails.logger.info "===== scrape ===== SCRAPING REGION '#{url}'"
    einzel_url = url + "sb_meisterschaft.php?eps=100000&s=#{season.name}"
    Rails.logger.info "reading #{einzel_url}"
    uri = URI(einzel_url)
    einzel_html = Net::HTTP.get(uri)
    einzel_doc = Nokogiri::HTML(einzel_html)

    # scrape branches
    einzel_doc.css("article ul.tabstrip li a").each do |a|
      branch_cc_id = self.class.cc_branch_tab_id(a)
      next if branch_cc_id.zero?

      branch_cc_name = a.text.strip
      branch_cc = BranchCc.where(context: region_cc.context, cc_id: branch_cc_id).first
      if branch_cc.present?
        if branch_cc.name != branch_cc_name
          Rails.logger.info "===== scrape ===== Error: Problem with BranchCc #{{ "branch_cc_name" => branch_cc_name,
                                                                                 "branch:cc" => branch_cc.attributes }
                                                                                 .inspect}"
        end
      else
        branch_cc = BranchCc.where(context: region_cc.context, name: branch_cc_name).first
        branch_cc ||= BranchCc.new(context: region_cc.context, name: branch_cc_name, region_cc:,
                                   discipline: Discipline.find_by_name(branch_cc_name))
        branch_cc.update!(cc_id: branch_cc_id)
      end
    end
    # Offene (ergebnislose) Turniere DIESER Region: ihre Ergebnisse stehen nicht in der Liste,
    # nur auf der Detailseite — sie muessen also auch dann gelesen werden, wenn sie bekannt sind.
    #
    # `organizer_id: id` statt des frueheren Hardcodes `organizer_id: 1` (= NBV): die Liste wurde
    # fuer JEDE Region aus NBV-Turnieren gebildet. Solange die Schwellen-Logik davor griff, fiel es
    # nicht auf; ohne den Fix hier wuerde der Umbau unten fremde cc_ids gegen die eigene Liste
    # pruefen und Turniere anderer Regionen ueberspringen.
    open_tournaments_cc_ids = TournamentCc.joins(tournament: :season)
                                          .where(seasons: { id: season.id })
                                          .joins("left outer join games on games.tournament_id = tournaments.id")
                                          .where(tournaments: { organizer_id: id, organizer_type: "Region" })
                                          .where(games: { id: nil }).uniq.map(&:cc_id)

    # Change-Gate (Phase 23, Ebene B — Merkle-„fast node"): die Turnier-LISTE ist der billige Knoten,
    # der verrät, ob sich der Turnier-Teilbaum der Region geändert hat. Deep nur wenn (a) die Liste
    # kippt (neues/geändertes Turnier) ODER (b) die Region offene (ergebnislose) Turniere hat — deren
    # Ergebnisse liegen NICHT in der Liste, nur auf der Detailseite (Befund A). Sonst wird die ganze
    # Region übersprungen. commit erst NACH erfolgreichem Deep. optimize_api_access überspringt
    # zusätzlich abgeschlossene Turniere pro Zeile (siehe unten).
    list_content = self.class.tournament_list_content(einzel_doc)
    list_scope = "tournaments_#{season.name}"
    has_open = Tournament.where(season: season, organizer: self).left_joins(:games)
                         .where(games: { id: nil }).exists?
    unless ScrapeFingerprint.deep?(self, list_scope, list_content) || has_open || opts[:force]
      ScrapeListGuard.warn_if_empty("Tournaments #{shortname} #{season.name}", list_content.lines.size,
                                    Tournament.where(season:, organizer: self).count)
      Rails.logger.info "===== scrape ===== CC-Change-Gate Tournaments #{shortname} #{season.name}: " \
                        "deep=0 skipped_unchanged=1 (Liste unverändert, keine offenen Turniere)"
      return
    end
    tournament_rows = einzel_doc.css("article table.silver").andand[1].andand.css("tr").to_a[2..].to_a
    list_region_cc_id = self.class.cc_list_state(einzel_doc)["f"].to_i.nonzero? || region_cc.cc_id
    tournament_rows.each do |tr|
      lfnr = tr.css("td")[0].text.to_i

      #TODO remove following after successfull test!!!
      # next unless  (shortname == "SBV")

      date = DateTime.parse(tr.css("td")[1])
      return unless season.includes_date(date)
      cc_id, tournament_link = self.class.cc_tournament_row_link(
        tr.css("a")[0], region_cc_id: list_region_cc_id, season_name: season.name
      )
      if cc_id.nil?
        Rails.logger.warn "===== scrape ===== Region #{shortname}: keine Turnier-cc_id in Listenzeile " \
                          "'#{tr.css("a")[0]&.text&.strip}' — übersprungen"
        next
      end
      params = tournament_link.split("p=")[1].split("-")

      # Skip if this cc_id is already marked as abandoned
      if AbandonedTournamentCcSimple.is_abandoned?(cc_id, region_cc.context)
        Rails.logger.info "===== scrape ===== Skipping abandoned cc_id #{cc_id} for tournament '#{tr.css("a")[0].text}'"
        next
      end

      if opts[:optimize_api_access] &&
         skip_known_tournament_row?(cc_id: cc_id, date: DateTime.parse(tr.css("td")[1]),
                                    open_cc_ids: open_tournaments_cc_ids)
        next
      end
      Rails.logger.info "reading #{url + tournament_link}"
      uri = URI(url + tournament_link)
      tournament_html = Net::HTTP.get(uri)
      Rails.logger.info "===== scrape =========================== SCRAPING TOURNAMENT '#{url + tournament_link}'"
      tournament_doc = Nokogiri::HTML(tournament_html)
      region_cc_id = params[0].to_i
      region_cc.assign_attributes(cc_id: region_cc_id) if region_cc.cc_id.zero? || region_cc.cc_id.blank?
      region_cc.save
      name = tr.css("a")[0].text.strip
      tc = TournamentCc.where(cc_id:, context: region_cc.context).first

      # Check if there's already a TournamentCc for this tournament name but with different cc_id
      existing_tc_for_tournament = TournamentCc.joins(:tournament)
                                               .where(tournaments: { title: name, season: season, organizer: self })
                                               .where.not(cc_id: cc_id)
                                               .first

      if existing_tc_for_tournament.present?
        # We have a duplicate - mark the old cc_id as abandoned
        old_cc_id = existing_tc_for_tournament.cc_id
        AbandonedTournamentCcSimple.mark_abandoned!(old_cc_id, region_cc.context)
        Rails.logger.info "===== scrape ===== Found duplicate tournament '#{name}', marked old cc_id #{old_cc_id} as abandoned, keeping cc_id #{cc_id}"

        # Create new TournamentCc for the current cc_id
        tc = TournamentCc.where(cc_id:, name:, context: region_cc.context).first || TournamentCc.new(cc_id:, name:, context: region_cc.context)
      else
        tc ||= TournamentCc.new(cc_id:, name:, context: region_cc.context)
      end

      if tc.present?
        # some checks
        if name != tc.name
          Rails.logger.info "===== scrape ===== Error: Problem with tournament_cc in #{tournament_link}: '#{name}' != '#{tc.name}' - fixed"
          tc.assign_attributes(name:)
        end
      else
        tc = TournamentCc.new(cc_id: cc_id, context: region_cc.context)
      end
      tc.assign_attributes(name:)
      # Die Saison gehört auch auf den Mirror-Record: der Tournament-Record unten bekommt sie
      # (Tournament.create(season:)), der TournamentCc blieb leer — mit der Folge, dass
      # season-gefilterte Abfragen diese Turniere nicht finden. Stand 2026-09-06 waren so 104
      # NBV-Records ohne season, davon 55 aus der laufenden Saison 2026/2027. Nur setzen, wenn
      # eine Saison vorliegt, damit ein bereits korrekter Wert nicht durch nil ersetzt wird.
      tc.assign_attributes(season: season.name) if season&.name.present?
      # VOR dem Save: PaperTrail wertet das Meta beim Schreiben aus, die Kette muss also
      # schon in der create-Version stehen. `tournament_doc` liegt hier bereits vor (oben
      # geholt), es entsteht kein zusaetzlicher Request und kein zusaetzlicher Schreibvorgang.
      # `if present?` wie bei der Saison darueber: ein bereits korrekter Wert (z. B. vom
      # Haupt-Syncer, region_cc/tournament_syncer.rb:284) darf nicht durch nil ersetzt werden.
      tc_branch_cc = branch_cc_from_tournament_doc(tournament_doc)
      tc.assign_attributes(branch_cc: tc_branch_cc) if tc_branch_cc.present?
      tc.save
      # tournament known but no cc entry yet?
      # Mapping primär über die cc_id-Verknüpfung (tc) statt über den Titel — Titel-Mapping
      # allein ist fehleranfällig (Titel-Kollision, cc_id-Drift). Titel nur als Fallback.
      tournament = (tc.tournament if tc.tournament_id.present?)
      tournament ||= Tournament.where(season:, organizer: self, title: name).first
      unless tournament.present?
        # Erkenne Vorgabeturniere am Titel
        is_handicap = name =~ /Vorgabe/i
        parsed_player_class = Tournament.parse_player_class_from_title(name)
        tournament = Tournament.create(
          season:,
          organizer: self,
          title: name,
          region_id: self.id,
          handicap_tournier: is_handicap,
          player_class: parsed_player_class
        )
      end
      TournamentCc.where(tournament_id: tournament.id).where.not(id: tc.id).destroy_all
      tc.update(tournament:)
      tournament.reload.scrape_single_tournament_public(opts.merge(tournament_doc:))
    rescue StandardError => e
      Rails.logger.info "!!!!!!!!! Error #{e} tournament[#{tournament.andand.id}]#{e.backtrace&.join("\n")}"
    end
    # Deep erfolgreich → Turnier-Listen-digest festschreiben (nächster Lauf überspringt bei gleicher
    # Liste, sofern keine offenen Turniere).
    ScrapeFingerprint.for(self, list_scope).commit!(list_content)
    ScrapeListGuard.warn_if_empty("Tournaments #{shortname} #{season.name}", tournament_rows.size,
                                  Tournament.where(season:, organizer: self).count)
    Rails.logger.info "===== scrape ===== CC-Change-Gate Tournaments #{shortname} #{season.name}: " \
                      "deep=1 skipped_unchanged=0"
  rescue StandardError => e
    Rails.logger.info "!!!!!!!!! Error #{e} tournament[#{tournament.andand.id}]#{e.backtrace&.join("\n")}"
  end

  # Change-Gate-Content (Phase 23, Ebene B): normalisierte Zeilen der Turnier-Liste (article
  # table.silver[1]) inkl. Detail-Link (trägt cc_id). Ein neues/geändertes Turnier ändert eine Zeile
  # → digest kippt → Deep. Deterministisch sortiert = stabiler, fetch-freier Hash-Input. Fehlende
  # Tabelle/nil → "" (stale → deep, kein Fehl-Skip).
  # Darf diese Zeile der Turnierliste ohne Detail-Abruf uebersprungen werden?
  #
  # Nur ein BEKANNTES Turnier darf uebersprungen werden — alles andere muss gelesen werden,
  # sonst entsteht es nie.
  #
  # ⚠️ Die fruehere Fassung fragte `cc_id <= cc_id_max` (groesste bekannte cc_id der Saison) und
  # meinte damit "kennen wir schon". Das ist ein Fehlschluss: die ClubCloud vergibt ihre IDs nicht
  # in der Reihenfolge, in der Carambus sie einsammelt. Gemessen am 2026-08-26 auf der Authority:
  # NBV 2026/2027 hatte `cc_id_max = 1048` (Kegel- und Snooker-Turniere), waehrend die komplette
  # Karambol-Serie unter `cc_id` 943–981 lief — 36 Turniere lagen unter der Schwelle, waren aber
  # voellig unbekannt. Zusammen mit `date > Time.now` fielen sie JEDE Nacht durch und waeren erst
  # nach ihrem Spieltag eingesammelt worden. Der Fehler war selbstverstaerkend: ein einziges
  # Turnier mit hoher cc_id sperrt alle noch nicht geholten mit niedrigerer ID aus.
  #
  # Die drei Faelle:
  #   unbekannt            -> lesen (der Fall, den die alte Fassung verlor)
  #   bekannt, kuenftig    -> ueberspringen (Ergebnisse gibt es noch nicht)
  #   bekannt, gespielt    -> lesen, WENN das Turnier noch ergebnislos ist
  def skip_known_tournament_row?(cc_id:, date:, open_cc_ids:)
    return false unless TournamentCc.exists?(cc_id: cc_id, context: region_cc.context)
    return true if date > Time.now

    !open_cc_ids.include?(cc_id)
  end

  # Turnierlisten der ClubCloud kommen seit ~28.11.2026 in zwei Markups (Plan 56-05):
  #   Altformat (NBV u. a.): href="sb_meisterschaft.php?p=20--2026/2027-987---2-1-100000--"
  #   neu (BVBW, DBU):       href="#" + onclick="...({"e":892,...})", Region/Saison in
  #                          var sbTournamentState = {"f":"999","s":"2026\/2027",...}
  # Die Detail- und Unterseiten antworten weiter auf den alten GET mit p= — die Helfer bauen
  # daher aus dem neuen Markup denselben Link, den das Altformat direkt liefert.
  CC_LIST_E_RE = /"e"\s*:\s*"?(\d+)/
  CC_LIST_B_RE = /"b"\s*:\s*"?(\d+)/

  # Formular-Zustand der Listenseite als Hash ({} im Altformat oder wenn nicht lesbar).
  def self.cc_list_state(doc)
    script = doc&.css("script")&.map(&:text)&.find { |s| s.include?("sbTournamentState") }
    json = script.to_s[/sbTournamentState\s*=\s*(\{[^}]*\})/, 1]
    json.present? ? JSON.parse(json) : {}
  rescue JSON::ParserError
    {}
  end

  # [cc_id, link] einer Listenzeile oder nil (keine cc_id erkennbar → Zeile überspringen).
  # Altformat: link ist der href unverändert.
  def self.cc_tournament_row_link(a, region_cc_id:, season_name:, page: "sb_meisterschaft.php")
    return nil if a.nil?

    href = a["href"].to_s
    if href.include?("p=")
      cc_id = href.split("p=")[1].split("-")[3].to_i
      return cc_id.positive? ? [cc_id, href] : nil
    end

    cc_id = a["onclick"].to_s[CC_LIST_E_RE, 1].to_i
    return nil unless cc_id.positive? && region_cc_id.to_i.positive? && season_name.present?

    [cc_id, "#{page}?p=#{region_cc_id.to_i}--#{season_name}-#{cc_id}-0--2-1-100000-"]
  end

  # Sparten-ID eines Reiters (0 = "Alle Sparten" oder nicht erkennbar).
  def self.cc_branch_tab_id(a)
    href = a["href"].to_s
    return href.split("p=")[1].to_s.split("-")[1].to_i if href.include?("p=")

    a["onclick"].to_s[CC_LIST_B_RE, 1].to_i
  end

  def self.tournament_list_content(einzel_doc)
    return "" if einzel_doc.nil?

    table = einzel_doc.css("article table.silver").andand[1]
    return "" if table.nil?

    state = cc_list_state(einzel_doc)
    table.css("tr").to_a[2..].to_a.filter_map do |tr|
      tds = tr.css("td").map { |td| td.text.strip.gsub(/\s+/, " ") }
      next if tds.empty?

      a = tr.css("a")[0]
      link = a.andand["href"].to_s
      # Neues Markup: normalisierter GET-Link statt "#", damit die cc_id im Digest steht.
      # Altformat bleibt bit-gleich (sonst Fingerprint-Welle + Deep-Scrape in allen LV).
      unless link.include?("p=")
        link = cc_tournament_row_link(a, region_cc_id: state["f"], season_name: state["s"])&.last || link
      end
      "#{tds.join("|")}|#{link}"
    end.sort.join("\n")
  end

  def self.scrape_regions_cc(season)
    Region.find_by_shortname("DBU")&.scrape_clubs(season)
  end

  # scrape_clubs
  def scrape_clubs(season, opts = {})
    return if self.shortname == "DBU"
    region_map_ = Region.region_map
    clubs_url = nil
    if Rails.env != "production" || opts[:from_background]
      if shortname == "BBV"
        url = "https://bbv-billard.liga.nu"
        clubs_url = "https://bbv-billard.liga.nu/cgi-bin/WebObjects/nuLigaBILLARDDE.woa/wa/clubSearch?searchFor=e.V.&federation=BBV&federations=BBV"
        uri = URI(clubs_url)
        html_clubs = Net::HTTP.get(uri).gsub("//--", "--").
          gsub('id="banner-groupPage-content"', "").
          gsub(/<meta name="uLigaStatsRefUrl"\s*\/>/, "").
          gsub('</meta>', '')
        doc_clubs = Nokogiri::HTML.fragment(html_clubs)
        clubs_table = doc_clubs.css("table")[0]
        clubs_table.css("tr").each do |tr|
          if tr.css("td").present?
            club_url = url + tr.css("a")[0].attributes["href"]
            club_cc_id = club_url.match(/club=(\d+)/).andand[1].to_i
            club_match = tr.css("td")[0].text.match(/\n\s*(.*)\n\s*\((\d+)\)/)
            club_name = club_match.andand[1]
            club_dbu_nr = club_match.andand[2].to_i
            location = nil
            tr.css("td li").each do |ls|
              location_params = ls.text.split("\n").map(&:strip)
              location_name = location_params[1]
              location_street = location_params[2].split(", ")[0]
              location_city = location_params[2].split(", ")[1]
              location = find_or_create_location([location_street, location_city], location_name, nil, location, clubs_url)
            end
            club = Club.find_by_dbu_nr(club_dbu_nr)
            if club&.name != club_name
              Rails.logger.info "===== scrape ===== scrape clubs - mismatch in names: id: #{club&.id}, club_name: #{club&.name}, new_name: #{club_name}"
            end
            unless club.present?
              club = Club.new(name: club_name, dbu_nr: club_dbu_nr)
            end
            club.cc_id = club_cc_id
            club.name = club_name
            club.region = self
            club.source_url = club_url
            if club.changed?
              club.region_id ||= self.id
              club.save!
            end
            if club.present? && location.present?
              club_location = ClubLocation.find_or_create_by({ club: club, location: location })
              club_location
            end
          end
        end
      else
        url = public_cc_url_base
        if url.present?
          # Seit spätestens 2026-11-10 liefert verein-details.php HTTP 410; Vereine kommen per POST über
          # cbdet.php (ClubCloudPublicClient). Abgleich, Merge und Speichern darunter unverändert.
          client = ClubCloudPublicClient.new(base_url: url, fed_id: self.cc_id)
          client.budget = opts[:post_budget]
          clubs_url = client.url_for("cbdet.php")
          Rails.logger.info "reading #{clubs_url} (POST)"
          clubs = client.clubs
          ClubCcEntry.mark_seen!(self, clubs.map(&:first))
          gate_stats = { deep: 0, skipped: 0, known: 0, foreign: 0 }
          clubs.each do |club_cc_id, club_shortname|
            next if opts[:start_with_club_shortname].present? && (club_shortname < opts[:start_with_club_shortname])
            next if opts[:restrict_to_club_shortname].present? && club_shortname != opts[:restrict_to_club_shortname]

            cc_id = club_cc_id.to_s
            club_url = client.url_for("cbdet.php", a: club_cc_id)
            if opts[:skip_known_clubs] && !opts[:player_details] && known_cc_club?(club_cc_id, club_shortname, club_url)
              gate_stats[:known] += 1
              next
            end
            # POST-Budget: Details (+ Mitgliederliste mit Spielern) müssen noch drin sein, sonst ohne Abruf verschieben.
            if (budget = opts[:post_budget]) && budget[:left] < (opts[:player_details] ? 2 : 1)
              budget[:deferred] += 1
              next
            end
            Rails.logger.info "reading #{club_url} (POST)"
            doc_club = client.club_doc(club_cc_id)
            club_table = doc_club.css("aside table.silver")[0]
            next if club_table.blank?

            region = dbu_nr = club_name = nil
            club_table.css("tr").each do |tr|
              if %w[Mitgliedsverband Verband Landesverband].include? tr.css("td")[0].text.strip
                # cbdet.php: "Norddeutscher Billard-Verband e.V. (NBV)" — Kürzel in Klammern zuerst.
                region_label = tr.css("td")[1].text.strip
                region_short = region_label[/\(([[:alnum:]]+)\)\s*\z/, 1]
                region_name = region_label.sub(/\s*\([[:alnum:]]+\)\s*\z/, "")
                region_name = "BLMR" if %w[PBVRW KBVM PBVM].include?(region_name)
                region = (region_short && Region.find_by_shortname(region_short)) || region_map_[region_name] ||
                  Region.find_by_name(region_name)
                # Keine Region aus Seitentext anlegen (2026-11-24: "(NBV)"-Suffix erzeugte eine Phantom-Region
                # und verschob 24 Vereine dorthin).
                Rails.logger.info "===== scrape ===== Error - Name Problem with Region '#{region_label}'" if region.blank?
              elsif tr.css("td")[0].text.strip == "Verein"
                club_name = tr.css("td")[1].text.strip.gsub("1.", "1. ").gsub("1.  ", "1. ")
              elsif tr.css("td")[0].text.strip == "DBU-Nr."
                dbu_nr = tr.css("td")[1].text.strip.to_i
              end
            end
            next unless club_name.present? && region.present?

            club_matches = Club.where("synonyms ilike ?", "%#{club_name.strip}%").to_a.select do |c|
              c.synonyms.split("\n").include?(club_name.strip)
            end
            # Plan 56-14: zuerst über Kennungen — der Name allein legte bei jeder Umbenennung und jedem URL-Wechsel
            # der CC einen zweiten Verein an (Prod 2026-12: 7 DBU-Nummern doppelt).
            club = club_by_identity(club_cc_id, region, dbu_nr)
            club ||= club_matches.find { |c| c.region_id == region&.id } if club_matches.count > 1
            club ||= club_matches.first || Club.new(name: club_name, region:)
            next unless club.present?

            # Doppelmitgliedschaft (Verein auch in der CC seiner Heimat-Region gelistet): nur die Listung merken,
            # Stammdaten/region_id/cc_id bleiben — sonst schreiben die beiden Regionen sie jede Nacht hin und her.
            if ClubCcEntry.home_elsewhere?(club, region)
              ClubCcEntry.record!(club, self, club_cc_id)
              gate_stats[:foreign] += 1
              Rails.logger.info "===== scrape ===== Verein #{club.shortname}[#{club.id}] auch in #{shortname} gelistet " \
                                "(cc_id #{club_cc_id}) — Heimat #{club.region&.shortname}, Stammdaten unverändert"
              next
            end

            club.assign_attributes(name: club_name, shortname: club_shortname, region:, cc_id:)
            club.source_url = club_url
            if club.changed?
              club.region_id ||= self.id
              club.save!
            end
            # Kein automatisches merge_clubs mehr (2026-11-25): Ein gemeinsames Synonym belegt keine Identität —
            # so wurden verschiedene Vereine verschmolzen (PBC Würselen 81 + BC Phoenix Übach-Palenberg), und
            # update_synonyms hielt die Verwechslung danach jede Nacht fest. Zusammenführen ist Betreiber-Sache.
            club_matches.reject { |c| c.id == club.id }.each do |c|
              Rails.logger.info "===== scrape ===== MERGE-Kandidat #{club.name} [#{club.id}] / #{c.name} [#{c.id}] — " \
                                "nicht automatisch zusammengeführt"
            end
            if dbu_nr.to_i.positive? && Club.where(dbu_nr:).where.not(id: club.id).exists?
              Rails.logger.info "===== scrape ===== dbu_nr-Kollision #{dbu_nr}: #{club.name} [#{club.id}] / " \
                                "#{Club.where(dbu_nr:).where.not(id: club.id).pluck(:id)} — nicht übernommen"
            elsif dbu_nr.to_i.positive?
              club.assign_attributes(dbu_nr:)
            end
            club.source_url = club_url
            if club.changed?
              club.region_id ||= self.id
              club.save!
            end
            ClubCcEntry.record!(club, self, club_cc_id)

            club.scrape_club(season, club_cc_id, url, opts.merge(called_from_portal: shortname == "DBU", gate_stats: gate_stats,
              client: client, club_doc: doc_club))
          end
          ScrapeListGuard.warn_if_empty("Clubs #{shortname}", clubs.size, Club.where(region_id: id).count)
          Rails.logger.info "===== scrape ===== CC-Change-Gate Clubs #{shortname}: " \
                            "deep=#{gate_stats[:deep]} skipped_unchanged=#{gate_stats[:skipped]} " \
                            "known_skipped=#{gate_stats[:known]} foreign=#{gate_stats[:foreign]} of #{clubs.size}"
        else
          Rails.logger.info "===== scrape ===== clubs_url: #{clubs_url} No ClubCloud Url for Region #{name}(#{shortname})"
        end
      end
    else
      RegionScrapeClubsJob.perform_later(self, opts)
    end
    return
  rescue StandardError => e
    Rails.logger.info "===== scrape ===== FATAL Error clubs_url: #{clubs_url}  #{e}, #{e.backtrace&.join("\n")}"
    # Rückgabe statt raise: Club.scrape_clubs soll die übrigen Regionen weiter scrapen, den Fehler aber an den
    # ScrapingMonitor melden (02.–24.11.2026 brach der Vereins-Scrape jede Nacht ab, error_count blieb 0).
    e
  end

  # Nächtlicher Vereins-Scrape ohne Spieler (opts[:skip_known_clubs]): Die CC sperrt die IP nach ~400 POSTs
  # (gemessen 2026-11-25, über alle CC-Domains), und 1 cbdet je Verein (~460) verbraucht das allein.
  # Bekannt = in dieser Region bereits über cbdet gelesen (source_url) mit unverändertem Kurznamen aus der
  # Vereinsliste. Detailänderungen (Adresse, E-Mail, …) stehen nicht in der Liste — darum liest jede Nacht
  # ein rotierendes 1/KNOWN_CLUB_ROTATION der bekannten Vereine trotzdem (jeder Verein ~1× im Monat).
  # Die source_url allein belegt nicht, dass die Detailseite je gelesen wurde (clubs:split setzt sie beim
  # Anlegen) — darum zählt erst ein Verein mit Adresse als bekannt (Prod 2026-11-26: 449 von 451 gelesenen
  # cbdet-Vereinen haben eine; die zwei ohne waren nie gelesen).
  KNOWN_CLUB_ROTATION = 30

  def known_cc_club?(cc_id, shortname, club_url, today: Date.current)
    # Fremdlistung eines anderswo beheimateten Vereins: Details würden ohnehin nicht übernommen.
    entry = ClubCcEntry.find_by(region_id: id, cc_id: cc_id)
    return true if entry&.club && ClubCcEntry.home_elsewhere?(entry.club, self)

    club = Club.find_by(region_id: id, cc_id: cc_id, source_url: club_url)
    club.present? && club.shortname == shortname && club.address.present? &&
      club.id % KNOWN_CLUB_ROTATION != today.yday % KNOWN_CLUB_ROTATION
  end

  # Plan 56-14: bekannten Verein über Kennungen finden — Listung in DIESER CC, dann (Region, cc_id), dann eine
  # eindeutige DBU-Vereinsnummer (bundesweit; ba_id ist ein BillardArea-Relikt und der CC unbekannt).
  # Mehrdeutige Treffer zählen nicht: lieber Synonym-Suche wie bisher als den falschen Verein überschreiben.
  def club_by_identity(cc_id, region, dbu_nr)
    ClubCcEntry.club_for(id, cc_id) ||
      Club.where(region_id: region.id, cc_id: cc_id).to_a.then { |cs| cs.first if cs.one? } ||
      (dbu_nr.to_i.positive? && Club.where(dbu_nr: dbu_nr).to_a.then { |cs| cs.first if cs.one? }) || nil
  end

  def source
    "ClubCloud"
  end

  # CC-Admin-base_url aus dem "Anmeldung"-Link der öffentlichen Region-Seite ableiten.
  # Auf jeder öffentlichen Seite verweist <a ...>Anmeldung</a> auf den CC-Admin-Tenant-Host
  # (z.B. https://<hash>.club-cloud.de). Das ist die zuverlässige Quelle für base_url —
  # NICHT public_cc_url_base (= öffentliche Verbandsdomain). Auf scheme://host normalisiert
  # OHNE Trailing-Slash — setting.rb baut Login-URLs als base_url + "/login/checkUser.php"
  # (führender Slash am Pfad); ein Trailing-Slash würde Doppel-Slash erzeugen. Vgl.
  # Konstante RegionCc::BASE_URL (ebenfalls ohne Slash).
  # Gibt nil zurück, wenn kein Anmeldung-Link gefunden / href unbrauchbar.
  def cc_admin_base_url_from(doc, page_url)
    a = doc.css("a").find { |x| x.text.to_s.strip.casecmp?("Anmeldung") }
    return nil unless a && a["href"].present?
    u = URI.join(page_url.to_s, a["href"])
    "#{u.scheme}://#{u.host}" if u.scheme.present? && u.host.present?
  rescue URI::InvalidURIError
    nil
  end

  def scrape_region_public

    key_to_db_name = {
      "Adresse" => "address",
      "E-Mail" => "email",
      "Telefon" => "telefon",
      "Telefax" => "fax",
      "Website" => "website",
      "Öffnungszeiten" => "opening"
    }
    if public_cc_url_base.present?
      base_url = public_cc_url_base
      url = public_cc_url_base
      Rails.logger.info "===== scrape ===== reading #{url} -\
 Region #{shortname} ClubCloud index page - to scrape clubs"
      verband_url = url + "verband.php"
      Rails.logger.info "reading #{verband_url}"
      uri = URI(verband_url)
      html_verband = Net::HTTP.get(uri)
      doc_verband = Nokogiri::HTML(html_verband)
      table = doc_verband.css("article table.silver")
      rows = table.css("tr")
      rows.each do |tr|
        key_val = tr.css("td:nth-child(1)").text.split(":").compact
        if key_val.count == 2
          key = key_val[0].strip
          val = tr.css("td:nth-child(1)").inner_html.split(":")[1].gsub(/^<br>/, "")
        else
          key = tr.css("td:nth-child(1)").text
          val = tr.css("td:nth-child(2)").inner_html
        end
        assign_attributes("#{key_to_db_name[key]}": val) if key_to_db_name[key].present?
      end
      self.region_id ||= self.id
      save! if changed?
      self.source_url = verband_url
      self.region_id ||= self.id
      save! if changed?
      # base_url = CC-Admin-Tenant-Host aus dem "Anmeldung"-Link (NICHT public_cc_url_base).
      # Vorher schrieb der Scrape public_cc_url_base in base_url → täglich 06:00 CC-Admin-Login
      # 404 (PaperTrail-belegt). Fallback: bestehender Wert, dann public_cc_url_base.
      # [[project_cc_admin_base_url_pitfall]]
      scraped_admin_base = cc_admin_base_url_from(doc_verband, url)
      region_cc = RegionCc.find_by_shortname(shortname) || RegionCc.new(shortname:)
      region_cc.assign_attributes(name:, cc_id:, region_id: id, context: shortname.downcase, public_url: url,
                                  base_url: scraped_admin_base.presence || region_cc.base_url.presence || base_url)
      region_cc.save! if region_cc.changed?
    else
      if shortname == "BBV" && false # TODO debug this, before releasing
        url = Region::NON_CC["BBV"]
        Rails.logger.info "reading #{url}"
        Rails.logger.info "===== scrape ===== SCRAPING REGION '#{url}'"
        # TODO continue coding here
        self.logo = "https://api.carambus.de/club-logos/BBV_Transparent-2webp.webp"
        self.address = "Postfach 1104<br>84048 Mainburg"
        self.email = "gs@billard.bayern"
        self.telefon = "+49 89 1570 2242"
        self.website = "https://billardbayern.de/"
        self.source_url = "https://billardbayern.de/geschaeftsstelle/"
      end
    end
  end

  require "net/http"

  def fetch_uri(uri, limit = 10)
    raise ArgumentError, "too many HTTP redirects" if limit.zero?

    response = Net::HTTP.start(uri.host, uri.port, :use_ssl => uri.scheme == "https") do |http|
      request = Net::HTTP::Get.new uri
      http.request request
    end

    case response
    when Net::HTTPSuccess
      response.body
    when Net::HTTPRedirection
      location = response["location"].to_s
      warn "redirected to #{location}"
      fetch_uri(URI(location), limit - 1)
    else
      response&.value
    end
  end

  def fix_player_without_ba_id(firstname, lastname, should_be_ba_id = nil, should_be_club_id = nil)
    ret = nil
    args = { firstname:, lastname:, ba_id: should_be_ba_id, club_id: should_be_club_id }
    args.reject { |_k, v| v.nil? }
    players = Player.where(type: nil).where(args)
    return players[0] if players.count == 1

    players = Player.where(type: nil).where(firstname:, lastname:)
    if players.present?
      players.each do |player|
        players_same_name_arr = Player.where(type: nil).where(firstname: player.firstname,
                                                              lastname: player.lastname).to_a
        if players_same_name_arr.count == 1
          begin
            # try to update ba_id
            ret = players_same_name_arr[0]
            players_same_name_arr[0].update(ba_id: should_be_ba_id)
          rescue ActiveRecord::RecordNotUnique
            Rails.logger.info "REPORT! [fix_players_without_ba_id] Spieler mit
anderem Namen und gleicher ba_id (#{should_be_ba_id}) gefunden:
#{Player.find_by_ba_id(should_be_ba_id).andand.fullname}
hier: #{lastname}, #{firstname}"
          end
        else
          begin
            player_ok_arr = Player.where(type: nil).where(firstname:, lastname:,
                                                          ba_id: should_be_ba_id).to_a
            player_tmp_arr = Player.where(type: nil).where(firstname:,
                                                           lastname:).where("ba_id > 999000000").to_a
            if player_ok_arr.count == 1 && player_tmp_arr.count >= 1
              ret = Player.merge_players(player_ok_arr.first, player_tmp_arr.first)
            else
              Rails.logger.info "REPORT! [fix_players_without_ba_id] Kein Ersatz Record für Spieler gefunden:
should_be_ba_id: #{should_be_ba_id} hier: #{lastname}, #{firstname}"
              if should_be_ba_id.present?
                begin
                  ret = Player.create!(firstname:, lastname:, ba_id: should_be_ba_id,
                                       club_id: should_be_club_id)
                rescue StandardError
                  Rails.logger.info "REPORT! [fix_player_without_ba_id] (1) kann Spieler Record nicht anlegen:
firstname: #{firstname}, lastname: #{lastname}, ba_id: #{should_be_ba_id},
club_id: #{should_be_club_id}"
                end
              end
            end
          rescue ActiveRecord::RecordNotUnique
            Rails.logger.info "REPORT! [fix_players_without_ba_id] Spieler mit anderem Namen
 und gleicher ba_id (#{should_be_ba_id}) gefunden:
#{Player.find_by_ba_id(should_be_ba_id).andand.fullname}
hier: #{lastname}, #{firstname}"
          end
        end
      end
    else
      begin
        ret = Player.create(firstname:, lastname:, ba_id: should_be_ba_id,
                            club_id: should_be_club_id)
      rescue StandardError
        Rails.logger.info "REPORT! [fix_player_without_ba_id] (2) kann Spieler Record nicht anlegen:
firstname: #{firstname}, lastname: #{lastname}, ba_id: #{should_be_ba_id}, club_id: #{should_be_club_id}"
      end
    end
    ret
  end

  def display_shortname
    shortname
  end

  scope :having_rankings, -> {
    joins(:player_rankings)
      .joins('INNER JOIN disciplines ON disciplines.id = player_rankings.discipline_id')
      .distinct
  }

  def has_rankings?
    player_rankings.joins(:discipline).exists?
  end

  # Scraped nur anstehende Turniere (nächste N Tage)
  # NUR auf API Server (nicht auf local_server)
  def scrape_upcoming_tournaments(days_ahead: 30)
    return { success: false, error: "Nur auf API Server verfügbar" } if ApplicationRecord.local_server?
    return { success: false, error: "Keine ClubCloud URL" } unless public_cc_url_base.present?
    
    Rails.logger.info "===== scrape_upcoming ===== #{shortname}: next #{days_ahead} days"
    
    url = public_cc_url_base
    current_season = Season.current_season
    count = 0
    
    einzel_url = url + "sb_einzelergebnisse.php?p=#{cc_id}--#{current_season.name}-----1-1-100000-"
    Rails.logger.info "===== scrape_upcoming ===== Reading #{einzel_url}"
    
    begin
      uri = URI(einzel_url)
      einzel_html = Net::HTTP.get(uri)
      einzel_doc = Nokogiri::HTML(einzel_html)
      
      list_region_cc_id = self.class.cc_list_state(einzel_doc)["f"].to_i.nonzero? || cc_id
      einzel_doc.css("article table.silver").andand[1].andand.css("tr").to_a[2..].to_a.each do |tr|
        begin
          date_str = tr.css("td")[1]&.text
          next unless date_str.present?
          
          date = DateTime.parse(date_str) rescue next
          next unless date.between?(Date.today, Date.today + days_ahead.days)
          
          tournament_cc_id, tournament_link = self.class.cc_tournament_row_link(
            tr.css("a")[0], region_cc_id: list_region_cc_id, season_name: current_season.name,
            page: "sb_einzelergebnisse.php"
          )
          next unless tournament_link.present?
          name = tr.css("a")[0].text.strip
          
          Rails.logger.info "===== scrape_upcoming ===== #{name} (#{date.to_date})"
          
          # Scrape dieses spezifische Turnier (inkl. Erstellung wenn neu)
          # Convert list link to detail page link
          detail_link = tournament_link.gsub("sb_einzelergebnisse.php", "sb_meisterschaft.php")
          tournament_url = url + detail_link
          Rails.logger.info "===== scrape_upcoming ===== Fetching details from #{tournament_url}"
          uri = URI(tournament_url)
          tournament_html = Net::HTTP.get(uri)
          tournament_doc = Nokogiri::HTML(tournament_html)
          
          # Erstelle/Update TournamentCc
          # first_or_INITIALIZE, nicht first_or_create: der Branch muss vor dem INSERT gesetzt
          # sein, sonst bleibt die create-Version ungetaggt (siehe
          # branch_cc_from_tournament_doc). Ein nachgeschaltetes update waere eine ZWEITE
          # Version fuer denselben Record — also zusaetzlicher Sync-Verkehr an jede Instanz.
          tc = TournamentCc.where(cc_id: tournament_cc_id, context: region_cc.context).first_or_initialize
          if tc.new_record?
            # Nur der Neuanlage-Zweig — verhaltensgleich zum vorherigen `first_or_create(name:)`,
            # das bestehende Records ebenfalls nicht angefasst hat. Ein Schreibvorgang auf einen
            # BESTEHENDEN Record waere eine zusaetzliche Version und damit zusaetzlicher
            # Sync-Verkehr an jede Instanz.
            tc.assign_attributes(name: name)
            tc_branch_cc = branch_cc_from_tournament_doc(tournament_doc)
            tc.assign_attributes(branch_cc: tc_branch_cc) if tc_branch_cc.present?
            tc.save
          end
          
          # Erstelle/Update Tournament
          tournament = Tournament.where(season: current_season, organizer: self, title: name).first
          unless tournament.present?
            # Erkenne Vorgabeturniere am Titel
            is_handicap = name =~ /Vorgabe/i
            parsed_player_class = Tournament.parse_player_class_from_title(name)
            tournament = Tournament.create!(
              season: current_season,
              organizer: self,
              title: name,
              date: date,
              handicap_tournier: is_handicap,
              player_class: parsed_player_class
            )
            Rails.logger.info "===== scrape_upcoming ===== Created new tournament: #{name}#{is_handicap ? ' (Vorgabeturnier)' : ''}"
          end
          
          # Verknüpfe TournamentCc mit Tournament
          tc.update(tournament: tournament) if tc.tournament_id != tournament.id
          
          # Scrape Details des Turniers
          tournament.scrape_single_tournament_public(tournament_doc: tournament_doc)
          
          count += 1
        rescue StandardError => e
          Rails.logger.error "===== scrape_upcoming ===== Error: #{e.message}"
          Rails.logger.debug e.backtrace.join("\n")
        end
      end
      
      { success: true, count: count }
    rescue StandardError => e
      Rails.logger.error "===== scrape_upcoming ===== Fatal: #{e.message}"
      { success: false, error: e.message }
    end
  end

  private

  def normalize_tournament_url(url)
    url_str = url.to_s.gsub(public_cc_url_base, "")
    params = url_str.split("p=")[1]&.split("-").to_a
    "#{public_cc_url_base}sb_einzelergebnisse.php?p=#{params[0]}--#{params[2]}-#{params[3]}------100000-"
  end

  def find_or_create_location(addr, name, cc_id, location, location_url)
    unless location.present?
      query = Location.where(organizer_type: "Region", organizer_id: self.id)
      # query = query.where(cc_id: cc_id) if cc_id.present?
      locations = (query.where("address ilike '%#{addr[0]}%'") if addr[0].present?)
      Array(locations).each do |l|
        addr_loc = if l.address =~ /,/
                     l.address.split(", ")
                   else
                     l.address.split("\n")
                   end
        # && addr_loc[1] == addr[1] && l.source_url !~ /billard-union.net/
        location = l if addr_loc[0] == addr[0]
      end
    end
    attr = {
      name: name,
      address: addr.join("\n"),
      organizer: self,
      dbu_nr: (cc_id if shortname == "DBU"),
      cc_id: (cc_id if shortname != "DBU")
    }.compact
    location = Location.new(attr) unless location.present?
    location.assign_attributes(attr)
    begin
      if location.changed?
        location.region_id = self.id
        location.save!
      end
    rescue Exception => e
      e
    end
    location
  end

end
