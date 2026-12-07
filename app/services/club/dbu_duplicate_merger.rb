# frozen_string_literal: true

# Plan 56-14: Vereins-Dubletten mit gleicher DBU-Vereinsnummer zusammenführen (Authority → Versionen → Sync).
#
# Entstanden, weil der Vereinsscrape einen bekannten Verein nur über den Namen wiederfand — jede Umbenennung und jeder
# URL-Wechsel der CC (verein-details → cbdet 2023/24, BLMR-Domain 2025) legte einen zweiten an. Befund Prod 2026-12-07.
# Master = der Datensatz, auf den die heutige CC-Listung (ClubCcEntry) zeigt: er trägt aktuellen Namen, cc_id und
# source_url, der nächste Scrape ändert an ihm nichts. Die Kollision DBU-Nr. 3101 (DBU-Pseudoverein 3052 vs
# 1. SC Mayen-Koblenz 3512) ist KEINE Dublette: DBU-CC und BVRP-CC weisen 3101 dem SC Mayen-Koblenz zu, der
# Pseudoverein trägt sie zu Unrecht → nur dort dbu_nr leeren (CLEARS, Entscheidung 56-14 Option a).
#
# Wiederholbar: Gruppen ohne verbliebene Kopie gelten als erledigt; ein Master ohne die erwartete DBU-Nr. wird
# übersprungen (Datenlage hat sich geändert → erst wieder ansehen).
class Club::DbuDuplicateMerger
  GROUPS = [
    {dbu_nr: 1539, master: 3195, copies: [401]},          # Ascota Billard → Chemnitzer FWSV (Umbenennung)
    {dbu_nr: 1599, master: 3553, copies: [3385, 3552]},   # Cinema-Billard-Club Wuppertal (URL-/Domainwechsel)
    {dbu_nr: 1998, master: 3545, copies: [512, 3014]},    # SV Hohennauen (BBBV; 3014 = BVB-Listung)
    {dbu_nr: 2478, master: 3181, copies: [296]},          # Bühler SBC → BC Acher-Renchtal 93 (Umbenennung)
    {dbu_nr: 3052, master: 3389, copies: [126]},          # BSG Osnabrück (URL-Wechsel)
    {dbu_nr: 4005, master: 3577, copies: [3191]}          # BV Bollendorf (Namensvariante)
  ].freeze

  # Falsch getragene DBU-Nr.: an :club leeren, wenn :owner sie (laut CC) zu Recht trägt
  CLEARS = [
    {dbu_nr: 3101, club: 3052, owner: 3512}               # DBU-Pseudoverein trägt die Nr. des 1. SC Mayen-Koblenz
  ].freeze

  attr_reader :lines, :merged, :cleared, :skipped

  def initialize(groups: GROUPS, clears: CLEARS, armed: false)
    @groups = groups
    @clears = clears
    @armed = armed
    @lines = []
    @merged = 0
    @cleared = 0
    @skipped = 0
  end

  # Verweise auf Vereine, wie Club#merge_clubs / #repoint_remaining_references sie umhängen
  def self.references(ids)
    {
      "season_participations" => SeasonParticipation.where(club_id: ids).count,
      "league_teams" => LeagueTeam.where(club_id: ids).count,
      "club_locations" => ClubLocation.where(club_id: ids).count,
      "players" => Player.where(club_id: ids).count,
      "tournaments (organizer)" => Tournament.where(organizer_type: "Club", organizer_id: ids).count,
      "leagues (organizer)" => League.where(organizer_type: "Club", organizer_id: ids).count,
      "locations (organizer)" => Location.where(organizer_type: "Club", organizer_id: ids).count,
      "settings" => Setting.where(club_id: ids).count,
      "club_cc_entries" => ClubCcEntry.where(club_id: ids).count
    }
  end

  def self.orphans
    {
      "season_participations" => SeasonParticipation.where.not(club_id: nil).where.missing(:club).count,
      "league_teams" => LeagueTeam.where.not(club_id: nil).where.missing(:club).count,
      "club_locations" => ClubLocation.where.not(club_id: nil).where.missing(:club).count,
      "club_cc_entries" => ClubCcEntry.where.missing(:club).count
    }
  end

  def call
    @groups.each { |group| merge_group(group) }
    @clears.each { |clear| clear_dbu_nr(clear) }
    self
  end

  private

  def clear_dbu_nr(clear)
    label = "DBU #{clear[:dbu_nr]}"
    club = Club.find_by(id: clear[:club])
    owner = Club.find_by(id: clear[:owner])
    if club.nil? || club.dbu_nr.nil?
      @lines << "#{label}: erledigt — #{clear[:club]} trägt keine DBU-Nr. mehr"
      return
    end
    if club.dbu_nr != clear[:dbu_nr] || owner&.dbu_nr != clear[:dbu_nr]
      @lines << "#{label}: übersprungen — Datenlage geändert (#{clear[:club]}: #{club.dbu_nr}, " \
        "#{clear[:owner]}: #{owner&.dbu_nr.inspect})"
      @skipped += 1
      return
    end

    @lines << "#{label}: #{club.name} [#{club.id}] verliert die Nr., bleibt bei #{owner.name} [#{owner.id}]"
    return unless @armed

    ApplicationRecord.skip_cable_ready_updates { club.update!(dbu_nr: nil) }
    @cleared += 1
  end

  def merge_group(group)
    label = "DBU #{group[:dbu_nr]}"
    master = Club.find_by(id: group[:master])
    if master.nil? || master.dbu_nr != group[:dbu_nr]
      @lines << "#{label}: übersprungen — Master #{group[:master]} fehlt oder trägt nicht diese DBU-Nr."
      @skipped += 1
      return
    end
    copies = Club.where(id: group[:copies], dbu_nr: group[:dbu_nr]).to_a
    if copies.empty?
      @lines << "#{label}: erledigt — keine Kopie mehr (#{master.name} [#{master.id}])"
      return
    end

    refs = self.class.references(copies.map(&:id)).reject { |_, n| n.zero? }
    @lines << "#{label}: #{master.name} [#{master.id}] ⇐ #{copies.map { |c| "#{c.name} [#{c.id}]" }.join(", ")}"
    @lines << "  Verweise: #{refs.map { |k, n| "#{k} #{n}" }.join(", ").presence || "keine"}"
    return unless @armed

    ApplicationRecord.skip_cable_ready_updates { master.merge_clubs(copies.map(&:id), force_merge: true) }
    rest = Club.where(id: copies.map(&:id)).pluck(:id)
    raise "#{label}: Kopien #{rest} nach merge_clubs noch vorhanden" if rest.any?

    @merged += 1
  end
end
