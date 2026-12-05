# frozen_string_literal: true

# Plan 56-13: Phantom-Spieler loeschen — Kunstnamen aus dem fehlerhaften Paar-Parse (Prod 90722–90738,
# „Wansner Barkhofen", „Stadler Stadler"). Geloescht wird nur, was sicher ein Phantom ist: kein Typ, Platzhalter-
# ba_id (≥ 999 000 000), keine dbu_nr und KEIN Verweis ausser SeasonParticipations (die fallen mit).
#
# Laeuft auf der Authority (destroy → PaperTrail → Sync) und gleich auf einem Regional-Server: dort sind die
# Records global, daher `unprotected` — auch fuer die SeasonParticipations, die `dependent: :destroy` sonst
# am LocalProtector scheitern liesse. Wiederholbar: fehlende ids werden als „nicht vorhanden" gemeldet.
class Player::PhantomPurger
  PLACEHOLDER_BA_ID = 999_000_000

  attr_reader :deleted, :blocked, :missing

  def initialize(ids, armed: false)
    @ids = ids
    @armed = armed
    @deleted = []
    @blocked = {} # id => [Gruende]
    @missing = []
  end

  def call
    players = Player.where(id: @ids).index_by(&:id)
    @missing = @ids - players.keys
    players.each_value do |player|
      reasons = blockers(player)
      next @blocked[player.id] = reasons if reasons.any?

      @deleted << player.id
      purge(player) if @armed
    end
    self
  end

  private

  def blockers(p)
    id = p.id
    {
      "type #{p.type}" => p.type.present?,
      "echte ba_id" => p.ba_id.to_i < PLACEHOLDER_BA_ID,
      "dbu_nr" => p.dbu_nr.present?,
      "seedings" => Seeding.where(player_id: id).exists?,
      "game_participations" => GameParticipation.where(player_id: id).exists?,
      "party_games" => PartyGame.where("player_a_id = :id OR player_b_id = :id", id: id).exists?,
      "player_rankings" => PlayerRanking.where(player_id: id).exists?,
      "users" => User.where(player_id: id).exists?,
      "player_local" => PlayerLocal.where(player_id: id).exists?,
      "christmas_challenge_results" => ChristmasChallengeResult.where(player_id: id).exists?,
      "parties.reported_by" => Party.where(reported_by_player_id: id).exists?,
      "team" => Team.where("players.data ~ ?", "\"player_id\":#{id}[,}]").exists?
    }.select { |_, hit| hit }.keys
  end

  def purge(player)
    ApplicationRecord.skip_cable_ready_updates do
      Player.transaction do
        SeasonParticipation.where(player_id: player.id).find_each do |sp|
          sp.unprotected = true
          sp.destroy!
        end
        player.unprotected = true
        player.destroy!
      end
    end
  end
end
