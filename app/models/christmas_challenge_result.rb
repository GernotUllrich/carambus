# frozen_string_literal: true

# Weihnachts-Challenge: ein Ergebnis je Spieler, Saison, Disziplin und Tischgröße.
# Lokaler Record (id >= MIN_ID), entsteht beim Anstoß und wird nach jedem Punkt fortgeschrieben —
# wer abbricht, behält den bis dahin erspielten Stand; ein zweiter Versuch ist nicht vorgesehen.
class ChristmasChallengeResult < ApplicationRecord
  include ApiProtector

  DISCIPLINES = %w[dreiband einband frei].freeze
  TABLE_SIZES = %w[match klein].freeze
  # Gesamtwertung: Ergebnisse auf dem Match-Billard zählen doppelt
  WEIGHT = {"match" => 2, "klein" => 1}.freeze
  # Sammel-Gäste des Scoreboards (Player.default_guest) — keine echten Teilnehmer
  DEFAULT_GUESTS = ["Gast A", "Gast B"].freeze

  belongs_to :player, optional: true

  validates :discipline, inclusion: {in: DISCIPLINES}
  validates :table_size, inclusion: {in: TABLE_SIZES}
  validates :player_id, presence: true
  validates :player_id, uniqueness: {scope: [:season, :discipline, :table_size]}
  validate(on: :create) { errors.add(:player_id, :invalid) if player_id.present? && !Player.exists?(player_id) }

  def self.current_season
    Date.current.year
  end

  # Auswahlliste wie auf der Scoreboard-Detailseite (LocationsController#scoreboard,
  # Freie Partie): Spieler des Vereins im Spiellokal, aktuelle Saison, Gäste zuerst.
  # Die Standard-Gäste „Gast A/B" fehlen — sie stehen für niemanden Bestimmtes.
  def self.players_for(location)
    club = location&.club
    return [] if club.blank?

    participations = club.season_participations.where(season_id: Season.current_season&.id)
    guest_ids = participations.where(status: "guest").pluck(:player_id).compact.uniq
    club_ids = participations.pluck(:player_id).compact.uniq - guest_ids
    [["Gäste", guest_ids], ["Club", club_ids]].flat_map do |group, ids|
      Player.where(id: ids).where.not(fl_name: DEFAULT_GUESTS).order(Player.sort_key_sql)
        .map { |p| {id: p.id, name: p.fl_name, group: group} }
    end
  end

  # Bestenlisten je Challenge, Schlüssel "dreiband_match" usw.
  def self.lists(season)
    where(season: season).includes(:player).order(score: :desc, hs: :desc, created_at: :asc)
      .group_by { |r| "#{r.discipline}_#{r.table_size}" }
      .transform_values { |rs| rs.map(&:as_entry) }
  end

  # Gesamtwertung: Summe über alle Challenges eines Spielers, Match-Billard × 2
  def self.total(season)
    where(season: season).includes(:player).group_by(&:player_id).map do |_id, rs|
      {name: rs.first.player_name,
       points: rs.sum { |r| r.score * WEIGHT.fetch(r.table_size) },
       played: rs.size}
    end.sort_by { |e| [-e[:points], e[:name].to_s.downcase] }
  end

  # Spieler kann per Sync verschwunden sein (zusammengeführt/gelöscht)
  def player_name
    player&.fl_name || "?"
  end

  def as_entry
    {id: id, name: player_name, score: score, hs: hs, innings: innings, finished: finished}
  end
end
