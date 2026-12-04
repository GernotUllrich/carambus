# frozen_string_literal: true

# Plan 56-11 (Regional-Server, NACH dem Sync): haengt Records, die noch auf zusammengefuehrte Kopien zeigen,
# auf den Master um und loescht verbliebene Kopien.
#   - lokale Records (id >= MIN_ID): der Sync kennt sie nicht; die Kopie loescht er per `delete` ohne Callbacks
#   - globale Records: der Sync liefert nur Versionen der eigenen Region, ohne Region oder mit global_context.
#     Kam eine Kopie ueber ein fremdes Turnier auf diesen Server, erreicht ihn die Umhaengung nicht.
#     Bei einer Seeding-Kollision bleibt ein globales Seeding unangetastet (die Authority hat dort entschieden).
#
# map: {kopie_id => master_id}. Ohne armed nur zaehlen. Wiederholbar: der zweite Lauf findet nichts mehr.
class Player::MergeMapApplier
  MIN_ID = ApplicationRecord::MIN_ID

  def initialize(map, armed: false)
    @map = map
    @armed = armed
    @counts = Hash.new(0)
  end

  def call
    return {} if @map.empty?

    copy_ids = @map.keys
    ApplicationRecord.skip_cable_ready_updates do
      repoint(SeasonParticipation.where(player_id: copy_ids), :player_id, "season_participations")
      repoint(GameParticipation.where(player_id: copy_ids), :player_id, "game_participations")
      repoint(PlayerRanking.where(player_id: copy_ids), :player_id, "player_rankings")
      repoint(PartyGame.where(player_a_id: copy_ids), :player_a_id, "party_games.a")
      repoint(PartyGame.where(player_b_id: copy_ids), :player_b_id, "party_games.b")
      repoint(Seeding.where(player_id: copy_ids), :player_id, "seedings")
      repoint(PlayerLocal.where(player_id: copy_ids), :player_id, "player_locals")
      repoint_users(copy_ids)
      repoint_teams(copy_ids)
      delete_copies(copy_ids)
    end
    @counts
  end

  private

  def repoint(relation, column, label)
    relation.find_each do |record|
      @counts["#{label}#{" (global)" if record.id < MIN_ID}"] += 1
      next unless @armed

      record.is_a?(Seeding) ? repoint_seeding(record) : repoint_column(record, column)
    end
  end

  # Unique-Indizes (season_participations, game_participations): steht der Master schon da, faellt die Kopie weg
  def repoint_column(record, column)
    record.class.transaction(requires_new: true) { record.update_columns(column => @map[record[column]]) }
  rescue ActiveRecord::RecordNotUnique
    record.delete
  end

  # Wie Player.merge_seeding_into, aber ohne Validierung (der Master muss lokal nicht geladen sein)
  def repoint_seeding(seeding)
    master_id = @map[seeding.player_id]
    other = if seeding.tournament_id.present?
      Seeding.where(player_id: master_id, tournament_id: seeding.tournament_id,
        tournament_type: seeding.tournament_type).first
    end
    rank = Player::SEEDING_STATE_RANK
    if other.nil?
      seeding.update_columns(player_id: master_id)
    elsif seeding.id < MIN_ID || other.id < MIN_ID
      @counts["seedings (globale Kollision, unveraendert)"] += 1
    elsif rank[seeding.state].to_i > rank[other.state].to_i
      other.delete
      seeding.update_columns(player_id: master_id)
    else
      seeding.delete
    end
  end

  # users sind auf dem Regional-Server lokal — unabhaengig von der id-Schwelle umhaengen
  def repoint_users(copy_ids)
    User.where(player_id: copy_ids).find_each do |user|
      @counts["users"] += 1
      user.update_columns(player_id: @map[user.player_id]) if @armed
    end
  end

  def repoint_teams(copy_ids)
    pattern = copy_ids.map { |id| "%\"player_id\":#{id}%" }
    Team.where("data LIKE ANY (ARRAY[?])", pattern).find_each do |team|
      entries = Array(team.data["players"]).select { |h| @map.key?(h["player_id"]) }
      next if entries.empty?

      @counts["teams"] += 1
      next unless @armed

      entries.each { |h| h["player_id"] = @map[h["player_id"]] }
      team.update_columns(data: team.data)
    end
  end

  def delete_copies(copy_ids)
    Player.where(id: copy_ids).find_each do |player|
      @counts["kopien_geloescht"] += 1
      player.delete if @armed
    end
  end
end
