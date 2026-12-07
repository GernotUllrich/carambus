# frozen_string_literal: true

# == Schema Information
#
# Table name: clubs
#
#  id         :bigint           not null, primary key
#  address    :text
#  dbu_entry  :string
#  dbu_nr     :integer
#  email      :string
#  founded    :string
#  homepage   :string
#  logo       :string
#  name       :string
#  priceinfo  :text
#  shortname  :string
#  source_url :string
#  status     :string
#  sync_date  :datetime
#  synonyms   :text
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  ba_id      :integer
#  cc_id      :integer
#  region_id  :integer
#
# Indexes
#
#  index_clubs_on_ba_id         (ba_id) UNIQUE
#  index_clubs_on_foreign_keys  (ba_id) UNIQUE
#
class Club < ApplicationRecord
  include LocalProtector
  include SourceHandler
  include RegionTaggable
  include Searchable
  self.ignored_columns = ["region_ids"]

  belongs_to :region, optional: true
  # has_many :players, -> { where(type: nil) }
  has_many :season_participations, dependent: :destroy
  has_many :players, through: :season_participations
  has_many :club_locations, dependent: :destroy
  has_many :locations, through: :club_locations
  has_many :organized_tournaments, as: :organizer, class_name: "Tournament", dependent: :destroy
  has_many :league_teams

  attr_accessor :season_id

  # Scope-Band-Zusatzfacette: Clubs haben keine sinnvolle 3. Facette (kein branch_id, kein
  # saison-gebundener Sub-Club) -> keine. Band + Indikator lassen sie weg. Siehe ApplicationRecord.
  def self.scope_extra_facet
    :none
  end

  # Region-Scope strikt: ein Verein gehoert zu genau EINER Region. global_context-Clubs
  # (~1006, 90%+ aus anderen Regionen) sollen den Region-Ausschnitt nicht aufblaehen (NBV: 69 vs 1036).
  # Nutzt den generischen 05-04-Seam. Club hat region_id + global_context. Siehe ApplicationRecord.
  def self.scope_region_strict?
    true
  end

  before_save :update_synonyms

  REFLECTION_KEYS = %w[region season_participations].freeze

  COLUMN_NAMES = {
    # IDs (versteckt, nur für Backend-Filterung)
    "id" => "clubs.id",
    "region_id" => "clubs.region_id",
    
    # Externe IDs (sichtbar, filterbar)
    "BA_ID" => "clubs.ba_id",
    "CC_ID" => "clubs.cc_id",
    
    # Referenzen (Dropdown/Select)
    "Region" => "regions.shortname",
    
    # Eigene Felder
    "Name" => "clubs.shortname",
    "Address" => "clubs.address",
    "Email" => "clubs.email",
    "Homepage" => "clubs.homepage",
    "Status" => "clubs.status",
    "Founded" => "clubs.founded",
  }.freeze
  # Der DBU-Platzhalterverein „vereinslos“ (global, DBU-Region, kein cc_id). Er ist kein
  # echter Verein: Player#club zieht ihm jeden echten Verein derselben Saison vor.
  def vereinslos?
    shortname.to_s.strip.casecmp?("vereinslos")
  end

  # Searchable concern provides search_hash, we only need to define the specifics
  
  def self.text_search_sql
    "(regions.shortname ilike :search)
     or (clubs.address ilike :search)
     or (clubs.shortname ilike :search)
     or (clubs.email ilike :search)
     or (clubs.cc_id = :isearch)"
  end

  def self.search_joins
    [:region]
  end

  def self.search_distinct?
    false
  end

  def self.cascading_filters
    {}  # Club hat keine abhängigen Filter
  end
  
  def self.field_examples(field_name)
    case field_name
    when 'Name'
      { description: "Vereinsname oder Kurzname", examples: ["BC Berlin", "1. BC"] }
    when 'Address'
      { description: "Vereinsadresse", examples: ["Berlin", "Hauptstraße 1"] }
    when 'Email'
      { description: "E-Mail-Adresse des Vereins", examples: ["info@verein.de"] }
    when 'Homepage'
      { description: "Webseite des Vereins", examples: ["www.verein.de"] }
    when 'BA_ID', 'CC_ID'
      { description: "Externe Vereins-ID", examples: ["12345", "67890"] }
    when 'Region'
      { description: "Region auswählen", examples: [] }
    when 'Status'
      { description: "Vereinsstatus", examples: [] }
    when 'Founded'
      { description: "Gründungsjahr", examples: ["1950", "2000"] }
    else
      super
    end
  end

  def update_synonyms
    self.shortname ||= name
    return unless shortname.present? && name.present?

    self.synonyms = (synonyms.to_s.split("\n").map(&:strip) +
      [name.strip.gsub("1.", "1. ").gsub("1.  ", "1. "),
       shortname.strip.gsub("1.", "1. ").gsub("1.  ", "1. ")]).uniq.join("\n")
  end

  def location
    locations.first
  end

  BA_COLUMNS = %i[
    address
    dbu_entry
    email
    founded
    homepage
    logo
    name
    priceinfo
    shortname
    status
    ba_id
  ].freeze
  CA_COLUMNS = %i[
    region_id
    id
    created_at
    updated_at
  ].freeze

  # Gibt die abgebrochenen Regionen zurück: {"BVW" => #<ClubCloudPublicClient::Error …>, …} (leer = alles ok).
  def self.scrape_clubs(season, opts = {})
    failures = {}
    (Region::SHORTNAMES_CARAMBUS_USERS + Region::SHORTNAMES_OTHERS #+ ["BBV"]
    ).each do |shortname|
      result = Region.find_by_shortname(shortname).scrape_clubs(season, opts)
      failures[shortname] = result if result.is_a?(Exception)
    end

    # fix title
    Player.where(type: nil).where("title ~ 'Herr.'").all.each { |p| p.update(title: "Herr") }
    Player.where(type: nil).where("title ~ 'Frau.'").all.each { |p| p.update(title: "Frau") }
    failures
  end

  # Aus welcher ClubCloud werden die Vereinsdaten (inkl. Roster → SeasonParticipations) gezogen?
  #
  # Regionen OHNE eigene ClubCloud ziehen aus der DBU-CC (billard-union.net) — Kern von
  # „CC-less != CC-frei": Vereine/Spieler bleiben DBU-CC-gepflegt, auch wenn der Turnier-Lebenszyklus
  # CC-los läuft. Früher nur hartkodiert `%w[BBV HBU]`; das ließ migrierte Regionen wie TBV (seit v0.4
  # LigaManager, `public_cc_url_base` leer) außen vor → ihre Vereine wurden nie gescrapt → keine
  # SeasonParticipations → leere Meldelisten. Jetzt fällt JEDE Region ohne eigene CC-URL auf die DBU-CC
  # zurück. (Sauberes, saison-abhängiges Signal folgt mit Phase 34/source_kind.)
  def cc_source_region
    if %w[BBV HBU].include?(region.shortname) || region.public_cc_url_base.blank?
      Region.find_by_shortname("DBU")
    else
      region
    end
  end

  # `ref` ist die Vereins-ID der CC (cbdet.php a=…). Seit spätestens 2026-11-10 liefern die alten
  # GET-Seiten verein-details/-mitglieder HTTP 410; Abruf per POST über ClubCloudPublicClient.
  def scrape_club(season, ref = nil, url = nil, opts = {})
    region_ = cc_source_region
    url ||= region_.public_cc_url_base
    client = opts[:client] || ClubCloudPublicClient.new(base_url: url, fed_id: region_.cc_id).tap { |c| c.budget = opts[:post_budget] }
    if ref.blank?
      hit = client.clubs.find { |_cc_id, club_shortname| synonyms.split("\n").include?(club_shortname) }
      unless hit
        msg = "===== scrape ===== ERROR Scraping Club #{name}[#{id}] failed - Naming problem?"
        Rails.logger.info msg
        return msg
      end
      self.cc_id = hit[0]
      ref = hit[0]
    end
    Rails.logger.info "===== scrape ===== Scraping #{client.url_for("cbdet.php", a: ref)} (POST)"
    doc_club = opts[:club_doc] || client.club_doc(ref)
    doc_club.css("aside table.silver tr").each do |line|
      key = line.css("td:nth-child(1)").text.strip
      case key
      when "Postanschrift"
        self.address = line.css("td:nth-child(2)").inner_html
      when /verband/i
        if line.css("td:nth-child(3) img")[0].andand.attributes.andand["src"].present?
          self.logo = url + line.css("td:nth-child(3) img")[0].andand.attributes.andand["src"].to_s.split("?")[0]
        end
      when "Verein"
        self.name = line.css("td:nth-child(2)").text.strip
      when "DBU-Nr."
        # Plan 56-14: eine leere oder schon von einem anderen Verein getragene Nummer nicht übernehmen.
        nr = line.css("td:nth-child(2)").text.strip.to_i
        self.dbu_nr = nr if nr.positive? && !Club.where(dbu_nr: nr).where.not(id: id).exists?
      when "E-Mail"
        self.email = line.css("td:nth-child(2)").text.strip if line.css("td:nth-child(2)").text.strip.present?
      when "Webseite"
        self.homepage = line.css("td:nth-child(2)").text.strip if line.css("td:nth-child(2)").inner_html.present?
      when "Gründungsjahr"
        self.founded = line.css("td:nth-child(2)").text.strip if line.css("td:nth-child(2)").text.present?
      when "DBU Eintritt", "DBU-Eintritt"
        self.dbu_entry = line.css("td:nth-child(2)").text.strip if line.css("td:nth-child(2)").text.strip.present?
      when "Mitgliedsbeitrag"
        self.priceinfo = line.css("td:nth-child(2)").inner_html if line.css("td:nth-child(2)").inner_html.present?
      else
        next
      end
    end
    self.region_id = region.id
    save!
    Rails.logger.info "===== scrape ===== Scraping Club #{name}[#{id}]"
    # scrape players
    return unless opts[:player_details].present?

    # cbmemdet.php zeigt nur die AKTUELLEN Mitglieder (die alte Seite war nach Saison abfragbar). Für eine
    # andere Saison würden sonst heutige Mitglieder als deren Teilnehmer eingetragen.
    if season != Season.current_season
      Rails.logger.info "===== scrape ===== Spieler #{name}[#{id}]: nur für die laufende Saison abrufbar — #{season&.name} übersprungen"
      return
    end

    player_ids_ok = []
    player_ids = season_participations.where(season: season).map(&:player_id)
    players_url = client.url_for("cbmemdet.php", a: ref)
    doc_players = client.members_doc(ref)
    members = ClubCloudPublicClient.members(doc_players)
    if members.any?
      # Change-Gate (Phase 23, Roster): unveränderte Mitgliederliste → teure pro-Spieler-Deep-Fetches
      # überspringen. Content aus der BEREITS gefetchten mitglieder-Seite (fetch-frei). Club-Stammdaten
      # (oben, save!) werden immer aktualisiert; nur die Spieler-Lawine ist gegatet. commit erst NACH
      # erfolgreichem Deep (all-or-nothing). Leere/fehlende Liste → stale → deep (kein Fehl-Skip).
      roster_content = self.class.roster_content(doc_players)
      roster_scope = "roster_#{season&.name}"
      unless ScrapeFingerprint.deep?(self, roster_scope, roster_content) || opts[:force]
        opts[:gate_stats][:skipped] += 1 if opts[:gate_stats]
        Rails.logger.info "===== scrape ===== Roster-Gate #{name}[#{id}] #{season&.name}: " \
                          "unverändert — Spieler-Deep übersprungen"
        return
      end
      # POST-Budget je Lauf (die CC sperrt die IP nach ~400 Anfragen); abgezogen wird im Client je POST.
      # Ein Verein wird ganz oder gar nicht gelesen: reicht der Rest nicht für alle Spieler, bleibt sein
      # Fingerprint stale → nächster Lauf.
      if (budget = opts[:post_budget])
        if members.size > budget[:left]
          budget[:deferred] += 1
          Rails.logger.info "===== scrape ===== Spieler-Budget #{name}[#{id}]: #{members.size} Mitglieder > Rest " \
                            "#{budget[:left]} — auf den nächsten Lauf verschoben"
          return
        end
      end
      opts[:gate_stats][:deep] += 1 if opts[:gate_stats]
      members.each do |member|
        # Liste: "Nachname, Vorname" + Pass-Nr. (= Spieler-cc_id); Detail: Name in fl_name-Form + DBU-Nr.
        cc_id = member.pass_nr
        player_url = client.url_for("cbmemdet.php", a: ref, m: cc_id)
        info = ClubCloudPublicClient.details(client.member_doc(ref, cc_id).css("aside table.silver")[1])
        # Leeres Feld = Mitglied ohne DBU-Nr. ⇒ nil (nicht "".to_i = 0, das 850 Spieler auf Prod teilten)
        dbu_nr = info["DBU-Nr."]&.text.to_s.strip.presence&.to_i
        lastname, firstname = member.name.split(",").map(&:strip)
        name_ = info["Name"]&.text&.squish.presence || [firstname, lastname].compact.join(" ")
        player = if opts[:called_from_portal]
                   players = Player.where(fl_name: name_, type: nil)
                   p = if players.count > 1
                         Rails.logger.info "===== scrape ===== ERROR cannot associate player - ambiguous: '#{name_}'"
                         nil
                       elsif players.count == 1
                         players.first
                       end
                   if p.blank?
                     p = Player.new(firstname: firstname, lastname: lastname, fl_name: name_, dbu_nr: dbu_nr,
                                    cc_id: cc_id)
                   end
                   p
                 else
                   p1 = existing_member_player(cc_id, dbu_nr, name_, season)
                   if dbu_nr
                     p1 ||= Player.where(firstname: firstname, lastname: lastname, fl_name: name_, type: nil,
                                         ba_id: dbu_nr).first
                     p1 ||= Player.where(firstname: firstname, lastname: lastname, fl_name: name_, type: nil,
                                         dbu_nr: dbu_nr).first
                   end
                   p1 ||= Player.joins(season_participations: %i[club season])
                                .where(fl_name: name_, type: nil)
                                .where(seasons: { id: season.id })
                                .where(players: { cc_id: cc_id }, clubs: { id: id }).first
                   if p1.blank?
                     p1 = Player.where(type: nil).where(firstname: firstname, lastname: lastname, fl_name: name_,
                                                        cc_id: cc_id).first
                     if p1.blank?
                       p1 = Player.new(firstname: firstname, lastname: lastname, fl_name: name_, dbu_nr: dbu_nr,
                                       cc_id: cc_id)
                     else
                       p1
                     end
                   end
                   p1
                 end
        if player.present?

          if player.new_record?
            name_parts = name_.split(" ")
            player.firstname = name_parts[0]
            player.lastname = name_parts[1..].join(" ")
            Rails.logger.info "===== scrape ===== New Player #{player.firstname} #{player.lastname}"
          end
          player.cc_id = cc_id unless opts[:called_from_portal]
          player.dbu_nr = dbu_nr if dbu_nr # eine bekannte Nummer nie durch ein leeres Feld löschen
          player.source_url = player_url
          player.region_id = self.region_id
          player.save if player.changed?
          player_ids.delete(player.id)
          player_ids_ok << player.id
          sp = SeasonParticipation.where(season: season, player: player, club: self).first
          sp = SeasonParticipation.new(season: season, player: player, club: self) if sp.blank?
          sp.status = "active"
          sp.source_url = player_url
          sp.region_id = self.region_id
          sp.save if sp.changed?
        else
          Rails.logger.info "===== scrape ===== ERROR with Player #{name_}"
        end
      end
      season_participations.where("status is null or status = 'active'").where(season: season,
                                                                               player_id: player_ids).destroy_all
      if opts[:fix_club_id].present?
        SeasonParticipation.where("status is null or status = 'active'").where(club: opts[:fix_club_id],
                                                                               player_id: player_ids_ok).each do |sp|
          if SeasonParticipation.where(player_id: sp.player_id, season_id: sp.season_id, club_id: id).blank?
            sp.update(club_id: self.id, region_id: self.region_id)
          end
        end
      end
      # Deep erfolgreich → Roster-digest festschreiben (nächster Lauf überspringt bei gleichem Roster).
      ScrapeFingerprint.for(self, roster_scope).commit!(roster_content)
    else
      Rails.logger.info "== scrape == No Players for club #{name} #{players_url}"
    end
  end

  # Plan 56-10: Mitglied über Kennungen statt über die Namensaufteilung finden. Die Liste liefert
  # „Tazwar, Toki Md" (firstname „Toki Md"), angelegt wurde aber am ersten Leerzeichen („Toki" /
  # „Md Tazwar") — die Suche mit der Listen-Aufteilung fand ihn danach nie wieder (Prod: bis zu 684 Kopien
  # je Name). cc_id ist regionsspezifisch, daher nur in der eigenen Region. Bei mehreren Treffern (Altkopien,
  # Bereinigung in 56-11) gewinnt der mit Zugehörigkeit zu diesem Verein, sonst der älteste.
  def existing_member_player(cc_id, dbu_nr, name, season)
    candidates = Player.where(type: nil, cc_id: cc_id, region_id: region_id).to_a if cc_id.present?
    if candidates.blank? && dbu_nr.to_i.positive?
      candidates = Player.where(type: nil, dbu_nr: dbu_nr).with_fl_name(name).to_a
    end
    return nil if candidates.blank?
    return candidates.first if candidates.one?

    member_ids = SeasonParticipation.where(club_id: id, season_id: season&.id, player_id: candidates.map(&:id))
      .pluck(:player_id)
    candidates.find { |pl| member_ids.include?(pl.id) } || candidates.min_by(&:id)
  end

  # Change-Gate-Content (Phase 23, Roster): normalisierte Spielerzeilen der Mitgliederliste
  # (cbmemdet.php, article table.silver, Links `memberPage(<Pass-Nr.>)`) — ein neuer/entfernter Spieler
  # ändert eine Zeile → digest kippt → Deep läuft. Deterministisch sortiert = stabiler, fetch-freier
  # Hash-Input. Fehlende Liste/nil → "" (stale→deep).
  def self.roster_content(doc_players)
    ClubCloudPublicClient.members(doc_players).map { |m| "#{m.name}|#{m.pass_nr}" }.sort.join("\n")
  end

  def self.merge(club_a, club_b)
    master = club_a.address.present? ? club_a : club_b
    slave = master == club_a ? club_b : club_a
    slave.season_participations.each do |sp|
      sp.club = master
      if SeasonParticipation.where(club_id: master.id, player_id: sp.player_id, season_id: sp.season_id).blank?
        sp.source_url = club_a.source_url
        sp.save
      end
    end
    slave.locations.each do |location|
      location.update(club: master)
    end
    slave.organized_tournaments.each do |tournament|
      tournament.update(organizer: master)
    end
    slave.league_teams.each do |league_team|
      league_team.update(club: master)
    end
    slave.destroy
  end

  def self.find_duplicates
    Club.where("name = shortname").each do |slave|
      master = Club.where("name ilike '#{slave.name.tr("'", " ")} e.V.'").where.not(id: slave.id).first
      Club.merge(master, slave) if master.present?
    end
  end

  def self.merge_duplicates_method_two
    Club.where.not(ba_id: nil).where(cc_id: nil, dbu_nr: nil).each do |club|
      next if club.name.blank? || (club.name.split(" ").count < 2) || club.name == "BV Pool" || club.name == "XXXX -"

      Rails.logger.info "===== scrape ===== merging club '#{club.name}'"
      clubs = []
      if club.name.present?
        clubs |= Club.where("synonyms ilike ?", "%#{club.name.strip}%").to_a.select do |club_|
          club_.synonyms.split("\n").include?(club.name.strip)
        end
      end
      if club.shortname.present?
        clubs |= Club.where("synonyms ilike ?", "%#{club.shortname.strip}%").to_a.select do |club_|
          club_.synonyms.split("\n").include?(club.shortname.strip)
        end
      end
      next if clubs.count < 2

      clubs_with_ba_ids = clubs.select { |club_| club_.ba_id.present? && club_.ba_id < 900_000_000 }
      if clubs_with_ba_ids.present?
        club_master = clubs_with_ba_ids.inject(clubs_with_ba_ids[0]) do |memo, club_|
          memo = club_ if club_.ba_id > memo.ba_id
          memo
        end
      else
        clubs_without_ba_ids = clubs.select { |club_| club_.ba_id.present? && club_.ba_id > 900_000_000 }
        club_master = clubs_without_ba_ids[0]
        club_master.update(ba_id: (998_000_000 + club_master.id)) if club_master.present?
      end
      clubs_to_merge = clubs - [club_master]
      if club_master.present?
        if clubs_to_merge.present?
          club_master.merge_clubs(clubs_to_merge.map(&:id), force_merge: true)
        elsif club_master.present?
          club_master.update(ba_id: 998_000_000 + club_master.id)
        end
      end
    end
  end

  def self.merge_duplicates
    Club.where("ba_id > 999000000").each do |club|
      next if club.name.blank? || (club.name.split(" ").count < 2) || club.name == "BV Pool" || club.name == "XXXX -"

      Rails.logger.info "===== scrape ===== merging club '#{club.name}'"
      clubs = []
      if club.name.present?
        clubs |= Club.where("synonyms ilike ?", "%#{club.name.strip}%").to_a.select do |club_|
          club_.synonyms.split("\n").include?(club.name.strip)
        end
      end
      if club.shortname.present?
        clubs |= Club.where("synonyms ilike ?", "%#{club.shortname.strip}%").to_a.select do |club_|
          club_.synonyms.split("\n").include?(club.shortname.strip)
        end
      end
      clubs_with_ba_ids = clubs.select { |club_| club_.ba_id.present? && club_.ba_id < 900_000_000 }
      if clubs_with_ba_ids.present?
        club_master = clubs_with_ba_ids.inject(clubs_with_ba_ids[0]) do |memo, club_|
          memo = club_ if club_.ba_id > memo.ba_id
          memo
        end
      else
        clubs_without_ba_ids = clubs.select { |club_| club_.ba_id.present? && club_.ba_id > 900_000_000 }
        club_master = clubs_without_ba_ids[0]
        club_master.update(ba_id: (998_000_000 + club_master.id)) if club_master.present?
      end
      clubs_to_merge = clubs - [club_master]
      if club_master.present?
        if clubs_to_merge.present?
          club_master.merge_clubs(clubs_to_merge.map(&:id), force_merge: true)
        elsif club_master.present?
          club_master.update(ba_id: 998_000_000 + club_master.id)
        end
      end
    end
  end

  def self.find_potential_duplicates
    potential_duplicates = []

    # Get all clubs that have synonyms
    clubs = Club.where.not(synonyms: [nil, ""])

    # Create a hash to group clubs by their synonyms
    synonym_groups = {}

    clubs.find_each do |club|
      # Get all synonyms for this club, including name and shortname
      all_synonyms = (club.synonyms.to_s.split("\n") + [club.name, club.shortname])
        .map(&:strip)
        .reject(&:blank?)
        .map(&:downcase)
        .uniq

      # For each synonym, add the club to the corresponding group
      all_synonyms.each do |synonym|
        synonym_groups[synonym] ||= []
        synonym_groups[synonym] << club
      end
    end

    # Find groups that have multiple clubs
    synonym_groups.each do |synonym, clubs_in_group|
      next if clubs_in_group.size <= 1

      # For each pair of clubs in the group, check if they might be duplicates
      clubs_in_group.combination(2).each do |club1, club2|
        # Skip if these clubs have already been compared
        next if potential_duplicates.any? { |dup|
          (dup[:club1][:id] == club1.id && dup[:club2][:id] == club2.id) ||
          (dup[:club1][:id] == club2.id && dup[:club2][:id] == club1.id)
        }

        # Calculate how many synonyms they share
        club1_synonyms = club1.synonyms.to_s.split("\n").map(&:strip).map(&:downcase)
        club2_synonyms = club2.synonyms.to_s.split("\n").map(&:strip).map(&:downcase)
        shared_synonyms = (club1_synonyms & club2_synonyms)

        # If they share synonyms or have similar names/shortnames, they might be duplicates
        if shared_synonyms.any? ||
           calculate_similarity(club1.name, club2.name) > 0.8 ||
           calculate_similarity(club1.shortname, club2.shortname) > 0.8

          potential_duplicates << {
            club1: {
              id: club1.id,
              name: club1.name,
              shortname: club1.shortname,
              address: club1.address,
              ba_id: club1.ba_id,
              cc_id: club1.cc_id,
              synonyms: club1.synonyms
            },
            club2: {
              id: club2.id,
              name: club2.name,
              shortname: club2.shortname,
              address: club2.address,
              ba_id: club2.ba_id,
              cc_id: club2.cc_id,
              synonyms: club2.synonyms
            },
            shared_synonyms: shared_synonyms,
            name_similarity: calculate_similarity(club1.name, club2.name),
            shortname_similarity: calculate_similarity(club1.shortname, club2.shortname)
          }
        end
      end
    end

    # Sort by number of shared synonyms and name similarity
    potential_duplicates.sort_by { |dup|
      [
        -dup[:shared_synonyms].size,  # More shared synonyms first
        -dup[:name_similarity]        # Higher name similarity first
      ]
    }
  end

  def merge_clubs(with_club_ids = [], opts = {})
    Club.transaction do
      if opts[:force_merge] || (Club.where(id: with_club_ids).map(&:name).sort + synonyms.split("\n"))
                                 .uniq.compact.sort == synonyms.split("\n").uniq.compact.sort
        Rails.logger.info("REPORT merging clubs (#{name}[#{id}] with #{Array(with_club_ids).map do |idx|
          "#{Club[idx].name} [#{idx}]"
        end})")
        slaves = Club.where(id: with_club_ids).where.not(id: id).to_a
        update(synonyms: (slaves.map(&:name) +
          Array(synonyms.andand.split("\n"))).uniq.join("\n"))
        SeasonParticipation.where(club_id: with_club_ids).each do |sp|
          unless SeasonParticipation.where(player_id: sp.player_id, season_id: sp.season_id, club_id: id).first.present?
            sp.update(club_id: id)
          end
        end
        SeasonParticipation.where(club_id: with_club_ids).destroy_all
        ClubLocation.where(club_id: with_club_ids).all.each do |l|
          # Spielort, den der Master schon hat: doppelte Zuordnung loeschen statt umhaengen
          if ClubLocation.where(club_id: id, location_id: l.location_id).exists?
            l.destroy
          else
            l.update(club_id: id)
          end
        end
        LeagueTeam.where(club_id: with_club_ids).all.each { |lt| lt.update(club_id: id) }
        Tournament.where(organizer_type: "Club", organizer_id: with_club_ids).all.each do |t|
          t.update(organizer_id: id)
        end
        repoint_remaining_references(with_club_ids)
        Club.where(id: with_club_ids).destroy_all
        adopt_official_data(slaves)
      else
        merge_with = Array(with_club_ids).map do |idx|
          "#{Club[idx].name} [#{idx}]"
        end
        Rails.logger.info "===== scrape ===== ERROR cannot merge automatically - too different -\
 check manually merge clubs #{name}[#{id}] with #{merge_with}"
      end
    end
    reload
  end

  private

  # Betreiber 2026-10-20 (Dublette BC GT Buer): nach dem Zusammenfuehren darf kein Verweis ins
  # Leere zeigen. merge_clubs zog bisher nur SeasonParticipations, ClubLocations, LeagueTeams und
  # Club-Turniere um; die folgenden blieben am geloeschten Duplikat haengen. Alles per update,
  # damit auf der Authority Versionen entstehen (Sync an die Regionalserver).
  def repoint_remaining_references(with_club_ids)
    ids = Array(with_club_ids).map(&:to_i)
    Player.where(club_id: ids).find_each { |pl| pl.update(club_id: id) }
    # locations.club_id ist im Modell ignoriert (ignored_columns) — tote Spalte, nur per SQL
    # erreichbar; eine Version wuerde sie ohnehin nicht transportieren.
    Location.where(club_id: ids).update_all(club_id: id)
    Location.where(organizer_type: "Club", organizer_id: ids).find_each { |loc| loc.update(organizer_id: id) }
    League.where(organizer_type: "Club", organizer_id: ids).find_each { |lg| lg.update(organizer_id: id) }
    Setting.where(club_id: ids).find_each { |st| st.update(club_id: id) }
    TournamentSeriesCc.where(club_id: ids.map(&:to_s)).find_each { |ts| ts.update(club_id: id.to_s) }
    # Plan 56-14: CC-Listungen (lokale Scrape-Metadaten, kein Fremdschlüssel, keine Replikation) — sonst zeigt
    # die Listung danach ins Leere und der nächste Scrape legt den Verein neu an. (region_id, cc_id) ist eindeutig,
    # Slave- und Master-Einträge kollidieren also nie.
    ClubCcEntry.where(club_id: ids).update_all(club_id: id)
    # Verein der Meldeliste (Plan 29-01): JSON in data, kein Fremdschluessel
    [Seeding, GameParticipation].each do |klass|
      klass.where("data LIKE ?", "%club_id%").find_each do |rec|
        data = rec.data
        next unless data.is_a?(Hash) && ids.include?(data["club_id"].to_i)

        rec.update(data: data.merge("club_id" => id))
      end
    end
  end

  # Offizielle Daten haben Vorrang (Betreiber 2026-10-20): offiziell ist der Datensatz mit
  # DBU-Vereinsnummer — ihn findet der ClubCloud-Vereinsscrape (Club.find_by_dbu_nr). Fehlt sie
  # dem Master, uebernimmt er sie samt Vereinsname; der bisherige Name bleibt Synonym. Leere
  # cc_id/Logo werden aufgefuellt. Die ba_id bleibt unberuehrt: sie stammt aus der Zeit vor der
  # DBU-Nummer (Platzhalter 998_000_000 + id fuer unbekannte Vereine) und ist seither irrelevant.
  # Nach dem Loeschen der Duplikate, damit die dbu_nr nicht doppelt vergeben ist.
  def adopt_official_data(slaves)
    attrs = {}
    official = slaves.find { |c| c.dbu_nr.present? }
    if dbu_nr.blank? && official
      attrs[:dbu_nr] = official.dbu_nr
      attrs[:name] = official.name if official.name.present?
    end
    attrs[:cc_id] = slaves.map(&:cc_id).compact.first if cc_id.blank?
    attrs[:logo] = slaves.map(&:logo).find(&:present?) if logo.blank?
    attrs.compact!
    return if attrs.empty?

    names = ([name, attrs[:name]] + Array(synonyms.to_s.split("\n"))).compact.uniq
    update!(attrs.merge(synonyms: names.join("\n")))
  end

  private

  def self.calculate_similarity(str1, str2)
    return 0.0 if str1.blank? || str2.blank?

    # Normalize strings
    str1 = str1.to_s.downcase.strip
    str2 = str2.to_s.downcase.strip

    # If strings are identical, return 1.0
    return 1.0 if str1 == str2

    # Calculate Levenshtein distance
    require 'text'
    max_length = [str1.length, str2.length].max
    distance = Text::Levenshtein.distance(str1, str2)

    # Convert distance to similarity score (0.0 to 1.0)
    1.0 - (distance.to_f / max_length)
  end
end
