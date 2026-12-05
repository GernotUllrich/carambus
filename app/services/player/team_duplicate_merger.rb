# frozen_string_literal: true

# Plan 56-13: Teams mit derselben Spielermenge auf das aelteste zusammenfuehren.
#
# Entstehung: `Player.team_from_players` suchte bis 56-13 ueber den ganzen data-Text — jede neue cc_id eines
# Spielers (Vereinswechsel) oder andere Reihenfolge legte ein weiteres Team an; ausserdem macht der
# Spieler-Merge (repoint_team_members) aus zwei verschiedenen Teams gleiche. Prod 2026-12-05: 554 Gruppen,
# 615 Kopien, fast ohne Verweise.
#
# NICHT angefasst werden Platzhalter-Teams, deren Menge nur EINEN Spieler enthaelt („leer + leer" 20991,
# Freilos + Freilos): ~22 000 Teams mit ~55 000 Partie-Verweisen — eigenes Thema (Rebuild statt Versions-Sync).
#
# Default Trockenlauf; `armed: true` ruft Player.merge_players (Versionen → Sync). Wiederholbar.
class Player::TeamDuplicateMerger
  GROUPS_SQL = <<~SQL.squish
    SELECT array_agg(t.id ORDER BY t.id) AS ids
    FROM (
      SELECT p.id, ARRAY(SELECT (x->>'player_id')::bigint
                         FROM jsonb_array_elements((p.data::jsonb)->'players') x ORDER BY 1) AS k
      FROM players p WHERE p.type = 'Team' AND p.data LIKE '{%'
    ) t
    WHERE array_position(t.k, NULL) IS NULL
      AND (SELECT count(DISTINCT e) FROM unnest(t.k) e) >= 2
    GROUP BY t.k HAVING count(*) > 1
    ORDER BY min(t.id)
  SQL

  attr_reader :merges

  def initialize(armed: false, log: nil)
    @armed = armed
    @log = log
    @merges = [] # {master_id:, copy_ids:, expected_versions:}
  end

  def call
    ApplicationRecord.connection.select_values(GROUPS_SQL).each do |ids_literal|
      master_id, *copy_ids = PG::TextDecoder::Array.new.decode(ids_literal).map(&:to_i)
      @merges << {master_id: master_id, copy_ids: copy_ids, expected_versions: copy_ids.sum { |id| links(id) + 1 }}
    end
    merge_all if @armed
    self
  end

  def mapping
    @merges.each_with_object({}) { |m, h| m[:copy_ids].each { |c| h[c] = m[:master_id] } }
  end

  def expected_versions
    @merges.sum { |m| m[:expected_versions] }
  end

  private

  def links(id)
    Seeding.where(player_id: id).count + GameParticipation.where(player_id: id).count +
      SeasonParticipation.where(player_id: id).count + PartyGame.where(player_a_id: id).count +
      PartyGame.where(player_b_id: id).count
  end

  def merge_all
    ApplicationRecord.skip_cable_ready_updates do
      @merges.each do |m|
        Player.merge_players(Team.find(m[:master_id]), Team.where(id: m[:copy_ids]).order(:id).to_a)
        @log&.info("Team #{m[:copy_ids].join(",")} → #{m[:master_id]}")
      end
    end
  end
end
