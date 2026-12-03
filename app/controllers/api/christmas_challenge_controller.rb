# frozen_string_literal: true

module Api
  # Weihnachts-Challenge (public/christmas_carom.html) — Spielerliste, Bestenlisten und
  # Gesamtwertung des Vereins.
  #
  # Ohne Anmeldung und ohne CSRF-Token: die Spielseite ist statisch, und jeder Besucher eines
  # Scoreboards wird ohnehin als Scoreboard-Konto angemeldet. Geschrieben wird nur in die eigene
  # Tabelle, abgeschlossene Ergebnisse sind nicht mehr änderbar.
  class ChristmasChallengeController < ApplicationController
    skip_forgery_protection

    # GET /api/christmas_challenge?location=<md5>
    # → { season, players: [{id, name, group}…], lists: { "dreiband_match": [entry…], … },
    #     total: [{name, points, played}…] }
    def index
      season = ChristmasChallengeResult.current_season
      render json: {season: season,
                    players: ChristmasChallengeResult.players_for(location),
                    lists: ChristmasChallengeResult.lists(season),
                    total: ChristmasChallengeResult.total(season)}
    end

    # POST /api/christmas_challenge  { player_id, discipline, table_size }
    # 201 { id } — Anstoß angemeldet; 409 — diese Challenge hat der Spieler schon gespielt
    def create
      result = ChristmasChallengeResult.new(season: ChristmasChallengeResult.current_season,
        player_id: params[:player_id], discipline: params[:discipline], table_size: params[:table_size])
      if result.save
        render json: {id: result.id}, status: :created
      elsif result.errors.of_kind?(:player_id, :taken)
        render json: {error: "already_played"}, status: :conflict
      else
        render json: {error: result.errors.full_messages.to_sentence}, status: :unprocessable_entity
      end
    rescue ActiveRecord::RecordNotUnique
      render json: {error: "already_played"}, status: :conflict
    end

    # PATCH /api/christmas_challenge/:id  { score, hs, innings, finished }
    def update
      result = ChristmasChallengeResult.find_by(id: params[:id])
      return render(json: {error: "not_found"}, status: :not_found) if result.nil?
      return render(json: {error: "finished"}, status: :conflict) if result.finished?

      result.update!(score: params[:score].to_i, hs: params[:hs].to_i, innings: params[:innings].to_i,
        finished: ActiveModel::Type::Boolean.new.cast(params[:finished]) || false)
      head :no_content
    end

    private

    # Spiellokal aus dem Link der Welcome-Seite; ohne Parameter das zuletzt am Scoreboard
    # gewählte (LocationsController#set_location merkt es sich in der Session)
    def location
      if params[:location].present?
        Location.find_by(md5: params[:location])
      elsif session[:location_id].present?
        Location.find_by(id: session[:location_id])
      end
    end
  end
end
