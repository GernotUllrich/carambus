# frozen_string_literal: true

# Plan 56-11: Fuehrt Spieler-Dubletten mit gleichem normalisiertem fl_name zusammen — nur dort, wo es
# sicher derselbe Mensch ist.
#
# Unvertraeglich (nie zusammen): verschiedene echte dbu_nr oder in derselben Region verschiedene cc_id.
# Gleicher Name allein genuegt NICHT (Betreiber 2026-12-04, nach Probelauf: 547 Faelle „nur Name, andere
# Region", z. B. zwei Christian Mueller in BBV/Region 12). Cluster je Gruppe:
#   1. Mitglieder mit echter dbu_nr → ein Cluster je dbu_nr (dbu_nr ist bundesweit eindeutig)
#   2. uebrige Mitglieder in Rangfolge → in den einzigen vertraeglichen Cluster MIT BELEG:
#      gleiche cc_id in derselben Region, gemeinsamer Verein oder gleiche Region. Mehrere Kandidaten →
#      uebersprungen („mehrdeutig"); keiner → eigener Cluster. Ausnahme: ein Spieler ohne jede Verknuepfung
#      geht in den ersten (bestbelegten) vertraeglichen Cluster — es wandert nichts, die Kopie verschwindet
#      (bleibt er allein, steht er als „eigener Spieler" im Report).
# Master je Cluster (Betreiber 2026-12-04): irgendeine Vereinszugehoerigkeit → echte dbu_nr → meiste
# Verknuepfungen → kleinste id. Deterministisch, damit der Folgelauf 0 findet.
#
# Default ist ein Trockenlauf; `armed: true` ruft Player.merge_players (Versionen → Sync an die Regional-Server).
class Player::SplitDuplicateMerger
  REAL_DBU = (1...999_000_000)

  Member = Struct.new(:player, :links, :club_ids, keyword_init: true) do
    def id = player.id
    def dbu = REAL_DBU.cover?(player.dbu_nr.to_i) ? player.dbu_nr : nil
    def region_cc = player.cc_id.present? ? [player.region_id, player.cc_id] : nil
    def region_id = player.region_id
  end

  Cluster = Struct.new(:members, :dbu, :ccs, :club_ids, :region_ids, keyword_init: true) do
    def compatible?(member)
      return false if member.dbu && dbu && member.dbu != dbu
      rc = member.region_cc
      rc.nil? || ccs[rc[0]].nil? || ccs[rc[0]] == rc[1]
    end

    def evidence?(member)
      rc = member.region_cc
      (rc && ccs[rc[0]] == rc[1]) ||
        club_ids.intersect?(member.club_ids) ||
        (member.region_id && region_ids.include?(member.region_id))
    end

    def add(member)
      members << member
      self.dbu ||= member.dbu
      rc = member.region_cc
      ccs[rc[0]] ||= rc[1] if rc
      club_ids.merge(member.club_ids)
      region_ids << member.region_id if member.region_id
    end
  end

  attr_reader :merges, :skipped

  def initialize(armed: false, scope: Player.where(type: nil, reviewed_duplicate: false), log: nil)
    @armed = armed
    @scope = scope
    @log = log
    @merges = []   # {key:, master_id:, copy_ids:, expected_versions:}
    @skipped = []  # {key:, player_id:, reason:}
  end

  def call
    groups = load_groups
    members_by_id = load_members(groups.values.flatten)
    groups.each do |key, players|
      clusters, skipped = cluster(players.map { |p| members_by_id[p.id] })
      skipped.each { |m| @skipped << {key: key, player_id: m.id, reason: "mehrdeutig"} }
      clusters.drop(1).select { |c| c.members.one? }.each do |c|
        @skipped << {key: key, player_id: c.members.first.id, reason: "eigener Spieler"}
      end
      clusters.each { |c| merge_cluster(key, c) if c.members.size > 1 }
    end
    self
  end

  def mapping
    @merges.each_with_object({}) { |m, h| m[:copy_ids].each { |id| h[id] = m[:master_id] } }
  end

  def expected_versions
    @merges.sum { |m| m[:expected_versions] }
  end

  # Oeffentlich fuer Tests: [Cluster, uebersprungene Member] einer Gruppe
  def cluster(members)
    members = members.sort_by { |m| rank_key(m) }
    clusters = []
    members.select(&:dbu).each do |m|
      c = clusters.find { |cl| cl.dbu == m.dbu }
      c ? c.add(m) : clusters << new_cluster(m)
    end

    skipped = []
    members.reject(&:dbu).each do |m|
      compatible = clusters.select { |cl| cl.compatible?(m) }
      candidates = compatible.select { |cl| cl.evidence?(m) }
      if candidates.one?
        candidates.first.add(m)
      elsif candidates.many?
        m.links.zero? ? candidates.first.add(m) : skipped << m
      elsif m.links.zero? && compatible.any?
        compatible.first.add(m) # leere Kopie: es wandert nichts
      else
        clusters << new_cluster(m)
      end
    end
    clusters.each { |c| c.members.sort_by! { |m| rank_key(m) } }
    [clusters, skipped]
  end

  private

  def new_cluster(member)
    Cluster.new(members: [], dbu: nil, ccs: {}, club_ids: Set.new, region_ids: Set.new).tap { |c| c.add(member) }
  end

  def rank_key(m)
    [m.club_ids.any? ? 0 : 1, m.dbu ? 0 : 1, -m.links, m.id]
  end

  def normalized_sql
    "lower(regexp_replace(players.fl_name, '\\s+', ' ', 'g'))"
  end

  def load_groups
    keys = @scope.where.not(fl_name: [nil, ""]).group(Arel.sql(normalized_sql))
      .having("count(*) > 1").pluck(Arel.sql(normalized_sql))
    @scope.where(Arel.sql("#{normalized_sql} IN (?)"), keys).to_a
      .group_by { |p| Player.normalize_fl_name(p.fl_name) }
  end

  def load_members(players)
    ids = players.map(&:id)
    links = Hash.new(0)
    [[SeasonParticipation, :player_id], [Seeding, :player_id], [GameParticipation, :player_id],
      [PlayerRanking, :player_id], [PartyGame, :player_a_id], [PartyGame, :player_b_id], [User, :player_id]]
      .each do |klass, col|
        klass.where(col => ids).group(col).count.each { |id, n| links[id] += n }
      end
    clubs = SeasonParticipation.where(player_id: ids).where.not(club_id: nil).distinct
      .pluck(:player_id, :club_id).group_by(&:first)
    players.to_h do |p|
      [p.id, Member.new(player: p, links: links[p.id], club_ids: (clubs[p.id] || []).map(&:last).to_set)]
    end
  end

  def merge_cluster(key, cluster)
    master, *copies = cluster.members
    entry = {key: key, master_id: master.id, copy_ids: copies.map(&:id),
             expected_versions: copies.sum { |c| c.links + 1 }}
    @merges << entry
    @log&.info("[56-11] #{key}: #{copies.map(&:id).join(",")} → #{master.id}")
    return unless @armed

    ApplicationRecord.skip_cable_ready_updates do
      Player.merge_players(master.player.reload, copies.map { |c| c.player.reload })
    end
  end
end
