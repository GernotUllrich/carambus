# frozen_string_literal: true

class TournamentsController < ApplicationController
  include PublicRateLimit # 57-01: anonyme Massenabrufe bremsen
  include FiltersHelper

  before_action :set_tournament,
                only: %i[show edit update destroy order_by_ranking_or_handicap finish_seeding edit_games reload_from_cc new_team
                         finalize_modus select_modus tournament_monitor reset start define_participants add_team placement
                         upload_invitation parse_invitation apply_seeding_order compare_seedings add_player_by_dbu
                         use_clubcloud_as_participants update_seeding_position players_by_club
                         recalculate_groups test_tournament_status_update release_draft reload_entry_list]
  before_action :ensure_rankings_cached, only: %i[show]
  before_action :load_clubcloud_seedings, only: %i[show]
  before_action :ensure_local_server, only: %i[new create edit update destroy order_by_ranking_or_handicap
                                               finish_seeding edit_games new_team
                                               finalize_modus select_modus reset start define_participants add_team
                                               upload_invitation parse_invitation apply_seeding_order compare_seedings
                                               add_player_by_dbu use_clubcloud_as_participants update_seeding_position
                                               players_by_club recalculate_groups
                                               copy_season copy_season_execute release_draft
                                               reload_entry_list]
  # Plan 32-07: Schreib-Gate für die Teilnehmerliste. NACH ensure_local_server, damit nicht-lokale
  # Anfragen weiterhin zuerst dort umgeleitet werden. Bindet die vorhandene Policy
  # manage_teilnehmerliste? (TL / Sportwart im Wirkbereich / Admin) an alle mutierenden Meldelisten-Actions.
  before_action :authorize_manage_teilnehmerliste,
                only: %i[finish_seeding use_clubcloud_as_participants define_participants
                         add_player_by_dbu update_seeding_position apply_seeding_order]
  # Plan 17-05: bis hierher band der Controller ausser `reset` und der Teilnehmerliste keine schreibende
  # Aktion an einen Benutzer. Ebenfalls NACH ensure_local_server (Muster 32-07).
  # Stammdaten und Debug: nur angemeldete Vereins- oder System-Admins.
  before_action :require_tournament_admin,
    only: %i[new create edit update destroy copy_season copy_season_execute test_tournament_status_update]
  # Setup: prepare_tournament? (TL / Sportwart im Wirkbereich / Admin, Regel wie die Teilnehmerliste) —
  # der Carambus-Assistent schickt Turnierleiter und Sportwarte per Link auf finalize_modus.
  before_action :authorize_prepare_tournament,
    only: %i[order_by_ranking_or_handicap reload_from_cc reload_entry_list finalize_modus select_modus
      tournament_monitor start edit_games new_team add_team compare_seedings upload_invitation
      parse_invitation recalculate_groups release_draft]
  # Das Scoreboard ist als scoreboard@carambus.de (Rolle player) angemeldet — eine Rolle braucht es nicht.
  before_action :authenticate_user!, only: %i[placement]

  # UI-07 D-18 / Phase 39 D-12: Felder, die vor dem Turnierstart gegen
  # Discipline#parameter_ranges geprüft werden. Reihenfolge matcht die
  # Anzeige im Start-Formular. Phase 39 hat 5 operator-eingegebene Felder
  # (timeout, sets_to_*, time_out_warm_up_*) entfernt — diese kommen aus
  # der Turnier-Einladung, nicht aus Master-Daten, und werden nicht mehr
  # System-verifiziert.
  UI_07_FIELDS = %i[
    balls_goal
    innings_goal
  ].freeze

  # GET /tournaments
  def index
    # Default sort by date descending if no sort specified
    search_params = params.dup
    search_params[:sort] ||= "date"
    search_params[:direction] ||= "desc"

    results = SearchService.call(Tournament.search_hash(search_params))

    # Plan 27-01: Entwuerfe aus der Saison-Kopie sind standardmaessig ausgeblendet — sie tragen ein
    # geschaetztes Datum und sind noch nicht vom Sportwart geprueft. `?drafts=1` macht sie sichtbar,
    # damit sie nach einem Kopier-Lauf auffindbar bleiben. Der Filter greift VOR dem H19-Block,
    # damit „Demnächst" dieselbe Menge sieht.
    @show_drafts = params[:drafts].present?
    results = @show_drafts ? results.drafts : results.without_drafts

    # Plan 32-01: den globalen Round-Trip-Zwilling eines CC-los angelegten Turniers auf der
    # Ursprungs-Instanz ausblenden — nur das lokale Original bleibt sichtbar. Reiner Display-Filter,
    # selbst-scopend (greift nur, wo das lokale Original existiert). Vor dem H19-Block, damit
    # „Demnächst" dieselbe Menge sieht.
    results = results.without_roundtrip_twins

    # H19: „Demnächst"-Block — anstehende Turniere (nächste 14 Tage) im Standard-Blick
    # oben abgesetzt. Darunter wählt der Umschalter Kommend/Vergangen die Hauptliste: alles
    # danach aufsteigend oder alles davor absteigend. Die drei Datumsbereiche überschneiden
    # sich nicht, deshalb erscheint kein Turnier doppelt, auch nicht über Pagy-Seiten hinweg.
    @show_upcoming = false
    default_view = params[:sSearch].blank? && params[:sort].blank? && params[:direction].blank?
    if default_view
      @period = (params[:period] == "past") ? "past" : "upcoming"
      today = Date.current.beginning_of_day
      window = today..(Date.current + 14.days).end_of_day

      # Anzeige des Blocks nur auf Seite 1:
      if params[:page].to_i <= 1
        @upcoming_tournaments = results.where(date: window).reorder(date: :asc)
          .includes(:discipline, :season, :location, :tournament_cc).preload(:organizer)
        @upcoming_tournaments.load
        @show_upcoming = @upcoming_tournaments.any?
      end

      # Turniere ohne Datum lassen sich keiner Seite zuordnen — sie stehen unter „Vergangen" am Ende.
      results = if @period == "past"
        results.where("tournaments.date < :today OR tournaments.date IS NULL", today: today)
          .reorder(Arel.sql("tournaments.date DESC NULLS LAST"))
      else
        results.where("tournaments.date > ?", window.end).reorder(date: :asc)
      end
    end

    @pagy, @tournaments = pagy(results.includes(:discipline, :season, :location, :tournament_cc).preload(:organizer))
    # We explicitly load the records to avoid triggering multiple DB calls in the views when checking if records exist and iterating over them.
    # Calling @tournaments.any? in the view will use the loaded records to check existence instead of making an extra DB call.
    @tournaments.load
    respond_to do |format|
      format.html do
        render("index")
      end
    end
  end

  # GET /tournaments/copy_season
  #
  # Sportwart-Weg zum bestehenden Rake-Task `tournaments:copy_season`: zeigt die Turniere der
  # Vorsaison zur Auswahl, gefiltert nach Branch. Schreibt nichts — die Vorschau ist der dry-run.
  def copy_season
    return unless prepare_season_copy

    all_candidates = season_copier.candidates
    # Branch-Liste aus dem VOLLEN Satz, nicht aus der gefilterten Menge: sonst verschwaende der
    # aktive Filter die uebrigen Branches aus der Auswahl und man kaeme nicht mehr zurueck.
    @branches = all_candidates.filter_map { |c| branch_name(c.tournament) }.uniq.sort
    @branch_filter = params[:branch].presence
    @candidates = if @branch_filter
      all_candidates.select { |c| branch_name(c.tournament) == @branch_filter }
    else
      all_candidates
    end
  end

  # POST /tournaments/copy_season_execute
  def copy_season_execute
    return unless prepare_season_copy

    source_ids = Array(params[:source_ids]).reject(&:blank?)
    if source_ids.empty?
      redirect_to copy_season_tournaments_path(to_season_id: @to_season.id, branch: params[:branch]),
        alert: t("tournaments.copy_season.nothing_selected", default: "Es war kein Turnier ausgewählt.")
      return
    end

    result = Tournament::SeasonCopier.new(
      region: @region, from_season: @from_season, to_season: @to_season,
      armed: true, only_source_ids: source_ids
    ).call

    # Ziel ist die Entwurfs-Ansicht: die Kopien sind Entwuerfe und waeren in der regulaeren Liste
    # unsichtbar — ein „12 Turniere kopiert" ohne sichtbares Ergebnis wuerde wie ein Fehler wirken.
    redirect_to tournaments_path(drafts: 1),
      notice: t("tournaments.copy_season.created", count: result.created, season: @to_season.name,
        default: "%{count} Turnier(e) als Entwurf in %{season} angelegt.")
  rescue ArgumentError => e
    redirect_to tournaments_path, alert: e.message
  end

  # POST /tournaments/1/reload_entry_list
  #
  # AC-5 (Baustein ③): der managende Local Server holt die frische Meldeliste ON-DEMAND von der
  # Authority — analog reload_from_cc, nur ohne ClubCloud. SYNCHRON (nicht wie die Freigabe im
  # Hintergrund): der LSW klickt „neu laden" und soll SEHEN, dass die frische Liste da ist.
  #
  # Der Weg nutzt den Kern (get_updates?import_entry_list=…): die Authority liest die Meldeliste des
  # Region Servers frisch ein und liefert die entstandenen Versionen in derselben Antwort zurück,
  # die dieser Server sofort anwendet.
  def reload_entry_list
    unless local_server?
      redirect_to @tournament, alert: t("tournaments.reload_entry_list.api_server",
        default: "Nur auf einem lokalen Server möglich.")
      return
    end
    if @tournament.region_id.blank? || @tournament.season_id.blank?
      redirect_to @tournament, alert: t("tournaments.reload_entry_list.no_scope",
        default: "Turnier ohne Region/Saison — Meldeliste nicht abrufbar.")
      return
    end

    Version.update_from_carambus_api(
      import_entry_list: @tournament.region_id, season_id: @tournament.season_id,
      region_id: @tournament.region_id
    )
    redirect_to @tournament, notice: t("tournaments.reload_entry_list.done",
      default: "Meldeliste von der Authority neu geladen.")
  rescue => e
    Rails.logger.error "[reload_entry_list] Turnier[#{@tournament&.id}] fehlgeschlagen: #{e.message}"
    redirect_to @tournament, alert: t("tournaments.reload_entry_list.failed",
      default: "Meldeliste konnte nicht geladen werden (Authority nicht erreichbar?).")
  end

  # GET /tournaments/1
  def show; end

  def edit_games
    @edit_games_modus = true
  end

  def reset
    # Plan 17-01: `admin_can_reset_tournament?` gibt ohne Benutzer `true` (fuer interne Aufrufe) —
    # ohne diese Pruefung konnte ein nicht angemeldeter Besucher zuruecksetzen. Dieselbe Regel
    # steuert die Sichtbarkeit der Knoepfe in tournaments/show und finalize_modus.
    unless current_user&.admin?
      redirect_to tournament_path(@tournament), alert: t("tournaments.show.soft_reset_tournament_modal.denied",
        default: "Keine Berechtigung, dieses Turnier zurückzusetzen.")
      return
    end

    if params[:soft_reset].present?
      # Sanft: Spielverlauf abraeumen, Meldeliste und Turniermodus behalten.
      # Bewusst auch bei laufendem Turnier erlaubt — genau dafuer ist er da.
      if @tournament.admin_can_reset_tournament?
        @tournament.soft_reset_tournament_monitor
        flash[:notice] = t("tournaments.show.soft_reset_tournament_modal.success",
          default: "Turnier zurückgesetzt — Meldeliste und Turniermodus sind erhalten geblieben.")
      else
        flash[:alert] = t("tournaments.show.soft_reset_tournament_modal.denied",
          default: "Keine Berechtigung, dieses Turnier zurückzusetzen.")
      end
    elsif params[:force_reset].present?
      @tournament.forced_reset_tournament_monitor!
    elsif !@tournament.tournament_started
      @tournament.reset_tmt_monitor!
    else
      flash[:alert] = "Cannot reset running or finished tournament"
    end
    redirect_to tournament_path(@tournament)
  end

  def test_tournament_status_update
    TournamentStatusUpdateJob.perform_now(@tournament)
    flash[:notice] = "Test-Update wurde gesendet - prüfen Sie die Browser-Console und Rails-Logs"
    redirect_to tournament_path(@tournament)
  end

  def order_by_ranking_or_handicap
    if local_server?
      hash = {}
      unless @tournament.organizer.is_a?(Club) || (@tournament.id >= Seeding::MIN_ID)
        # restore seedings from ba
        @tournament.seedings.where("seedings.id >= #{Seeding::MIN_ID}").destroy_all
        @tournament.seedings.create(
          @tournament.seedings.where("seedings.id < #{Seeding::MIN_ID}").map do |s|
            { player_id: s.player_id, balls_goal: s.balls_goal }
          end
        )
      end
      @tournament.seedings.where("seedings.id >= #{@tournament.organizer.is_a?(Club) ? Seeding::MIN_ID : Seeding::MIN_ID}").each do |seeding|
        if @tournament.handicap_tournier
          hash[seeding] = -seeding.balls_goal.to_i
        else
          # Vorsaison name-basiert (Season#previous). Der frühere ba_id-Versatz inkl.
          # "2021/2022 ? 2 : 1"-Hack kompensierte eine ba_id-Lücke und ist damit hinfällig.
          hash[seeding] = if @tournament.team_size > 1
                            999
                          else
                            seeding.player.player_rankings.where(discipline_id: Discipline.find_by_name("Freie Partie klein"),
                                                                 season_id: Season.current_season&.previous&.id)
                                   .first&.rank.presence || 999
                          end
        end
      end
      sorted = hash.to_a.sort_by do |a|
        a[1]
      end
      sorted.each_with_index do |a, ix|
        seeding, = a
        seeding.update(position: ix + 1)
      end

      # @tournament.finish_seeding!
      # @tournament.reload
    else
      flash[:alert] = t("not_allowed_on_api_server")
    end
    redirect_to tournament_path(@tournament)
    nil
  end

  def finish_seeding
    if local_server?
      @tournament.finish_seeding!
      @tournament.reload
      # Berechne Rankings explizit (falls after_enter callback nicht funktioniert hat)
      @tournament.calculate_and_cache_rankings if @tournament.data["player_rankings"].blank?
      # Plan 32-04 (Konzern B, Modell X): Teilnehmer-Seedings auf participated transitionieren.
      # Verhaltensneutral (effective_seedings liest bis 32-05 noch MIN_ID-basiert).
      @tournament.mark_effective_seedings!(:participate)
      # Plan 44-03: Teilnehmerliste-Abschluss atomar in die CC zurückpushen (releaseMeldeliste, async).
      FinalizeTeilnehmerlisteJob.enqueue_for(tournament: @tournament, acting_user: current_user)
    else
      flash[:alert] = t("not_allowed_on_api_server")
    end
    redirect_to tournament_path(@tournament)
    nil
  end

  def reload_from_cc
    # Unterscheide zwischen Setup-Phase und Ergebnis-Phase
    reload_games = params[:reload_games] == "true"

    if local_server?
      if reload_games
        # Nach dem Turnier: Komplett-Reset und Spiele von ClubCloud laden
        @tournament.reset_tournament
        Version.update_from_carambus_api(update_tournament_from_cc: @tournament.id)
      else
        # Vor/während Turnier: Nur lokale Seedings zurücksetzen
        @tournament.seedings.where("seedings.id >= #{Seeding::MIN_ID}").destroy_all
        @tournament.reset_tmt_monitor! if @tournament.tournament_monitor.present?

        # Hole Updates vom API Server (inkl. ClubCloud-Seedings)
        # WICHTIG: reload_games: false damit API Server die Seedings nicht löscht!
        Version.update_from_carambus_api(update_tournament_from_cc: @tournament.id, reload_games: false)
      end
    else
      # API Server: Scrape von ClubCloud
      @tournament.scrape_single_tournament_public(reload_game_results: reload_games)
    end

    redirect_back_or_to(tournament_path(@tournament))
  end

  def finalize_modus
    if @tournament.league.present?
      @tournament.unprotected = true
      @tournament.assign_attributes(tournament_plan_id: @tournament.league.league_plan.id)
      @tournament.save
      # Keep unprotected=true for the AASM state transition (auto-saves)
      @tournament.finish_mode_selection!  # AASM auto-saves
      @tournament.unprotected = false     # Reset after state transition
      @tournament.reload
    else
      @tournament.seedings.where(player_id: nil).destroy_all

      # Plan 32-03: effective_seedings (lokale bevorzugen, sonst ClubCloud) statt dupliziertem has_local-Idiom
      @participant_count = @tournament.effective_participants
                                      .count

      # Versuche TournamentPlan anhand extrahierter Info zu finden (z.B. "T21", aber NICHT T0/T00)
      # Plan-Name aus der Einladung (z.B. "T21" aus "T21 - 3 Gruppen à 3, 4 und 4 Spieler").
      # Die Normalisierung auf T01..T29 steckt in TournamentPlan.from_modus_label — die
      # ClubCloud schreibt einstellige Modi ohne fuehrende Null.
      @proposed_discipline_tournament_plan =
        ::TournamentPlan.from_modus_label(@tournament.data["extracted_plan_info"])
      if @tournament.data["extracted_plan_info"].present?
        Rails.logger.info "===== finalize_modus ===== Modus-Label #{@tournament.data["extracted_plan_info"].inspect}, " \
          "Plan gefunden: #{@proposed_discipline_tournament_plan&.name.inspect}"
      end

      # Fallback: Suche nach Spielerzahl + Disziplin (aber NICHT T0/T00/T000)
      unless @proposed_discipline_tournament_plan.present?
        @proposed_discipline_tournament_plan = ::TournamentPlan.joins(discipline_tournament_plans: :discipline)
                                                               .where(discipline_tournament_plans: {
                                                                        players: @participant_count,
                                                                        player_class: @tournament.player_class,
                                                                        discipline_id: @tournament.discipline_id
                                                                      })
                                                               .where.not(name: ['T0', 'T00', 'T000'])
                                                               .first
      end
      if @proposed_discipline_tournament_plan.present?
        # Berechne IMMER die NBV-Standard-Gruppenbildung (MIT Gruppengrößen aus executor_params!)
        @nbv_groups = TournamentMonitor.distribute_to_group(
          @tournament.effective_participants.order(:position).map(&:player),
          @proposed_discipline_tournament_plan.ngroups,
          @proposed_discipline_tournament_plan.group_sizes # NEU: Gruppengrößen aus executor_params
        )

        # Wenn extrahierte Gruppenbildung vorhanden: vergleiche
        if @tournament.data["extracted_group_assignment"].present?
          @extracted_groups = convert_position_groups_to_player_groups(
            @tournament.data["extracted_group_assignment"],
            @tournament
          )

          # Vergleiche die beiden Gruppenbildungen
          @groups_match = groups_identical?(@extracted_groups, @nbv_groups)

          @groups = @extracted_groups
          if @groups_match
            # Identisch: Verwende extrahierte (aber eigentlich egal)
            @groups_source = :extracted_matches_nbv
            Rails.logger.info "===== finalize_modus ===== Extrahierte Gruppenbildung ist identisch mit NBV-Algorithmus ✓"
          else
            # Abweichung: Verwende extrahierte, aber zeige Warnung
            @groups_source = :extracted_differs_from_nbv
            Rails.logger.warn "===== finalize_modus ===== ⚠️  Extrahierte Gruppenbildung weicht von NBV-Algorithmus ab!"
          end
        else
          # Keine Extraktion: Verwende NBV
          @groups = @nbv_groups
          @groups_source = :algorithm
        end
      end
      @alternatives_same_discipline = ::TournamentPlan.joins(discipline_tournament_plans: :discipline)
                                                      .where.not(tournament_plans: { id: @proposed_discipline_tournament_plan&.id })
                                                      .where(discipline_tournament_plans: {
                                                               players: @participant_count,
                                                               discipline_id: @tournament.discipline_id
                                                             }).uniq
      @alternatives_other_disciplines = ::TournamentPlan
                                        .where.not(tournament_plans: { id: [@proposed_discipline_tournament_plan&.id] + @alternatives_same_discipline.map(&:id) })
                                        .where(players: @participant_count).uniq.to_a
      @default_plan = TournamentPlan.default_plan(@participant_count)
      @ko_plan = TournamentPlan.ko_plan(@participant_count)
      # `ko_plan` liefert nil fuer weniger als 2 oder mehr als 64 Teilnehmer
      # (tournament_plan.rb:101). `Array#|=` mit `[nil]` filtert das NICHT, sondern nimmt nil
      # als ELEMENT auf — die View ruft dann `alternative.name` darauf und faellt mit 500 um
      # (finalize_modus.html.erb:212, vom Betreiber gemeldet 2026-09-23). Ein Turnier ohne
      # Meldungen traf das sofort.
      @alternatives_other_disciplines |= [@default_plan, @ko_plan].compact
      # REMOVED: @groups wird bereits oben korrekt gesetzt (Zeile 189, 194 oder 200)
    end
  end

  def select_modus
    begin
      @tournament.unprotected = true
      @tournament.assign_attributes(tournament_plan_id: TournamentPlan.find_by_id(params[:tournament_plan_id]).id)
      @tournament.save
      # Keep unprotected=true for the AASM state transition (auto-saves)
      @tournament.finish_mode_selection!  # AASM auto-saves
      @tournament.unprotected = false     # Reset after state transition
      @tournament.reload
    rescue StandardError => e
      flash[:alert] = e.message
      redirect_back_or_to(tournament_path(@tournament))
      return
    end
    redirect_to tournament_monitor_tournament_path(@tournament)
  end

  def tournament_monitor
    # PRG-Empfänger: TournamentsController#start (Verifikations-Branch)
    # legt flash[:verification_failure] an und redirected hierher. Die
    # View prüft @verification_failure und rendert Banner + Modal.
    @verification_failure = flash[:verification_failure]
    return unless @tournament.tournament_monitor.present?

    redirect_to tournament_monitor_path(@tournament.tournament_monitor)
  end

  def placement
    info = "+++ 4 - tournaments_controller#placement"
    Rails.logger.info info
    @navbar = @footer = false
    @game = Game.find(params[:game_id])
    @table = Table.find(params[:table_id])
    TournamentMonitor.transaction do
      @tournament_monitor = @tournament.tournament_monitor
      @table_monitor = @table.table_monitor || @table.table_monitor!
      @table_monitor.update(tournament_monitor_id: @tournament_monitor.id,
                            tournament_monitor_type: @tournament_monitor.type)
    end
    Rails.logger.info "+++ 6 - tournaments_controller#placement"
    @tournament_monitor.do_placement(@game, @tournament_monitor.current_round, @tournament.t_no_from(@table), nil, nil)
    redirect_to table_monitor_path(@table_monitor)
  end

  def start
    # UI-07 D-17/D-18: Parameter-Verifikation vor start_tournament!
    # Wenn der Nutzer noch nicht explizit die Ausreißer bestätigt hat
    # (parameter_verification_confirmed != "1"), sammeln wir alle
    # Out-of-Range-Werte und rendern das Formular mit aktivem
    # Bestätigungs-Modal neu. Diese Prüfung läuft server-seitig — eine
    # DOM-Manipulation am Hidden-Input schiebt die Abfrage nicht weg,
    # weil der Server bei jedem Submit neu gegen parameter_ranges prüft.
    unless params[:parameter_verification_confirmed].to_s == "1"
      failures = verify_tournament_start_parameters(@tournament, params)
      if failures.any?
        # PRG (Post/Redirect/Get): Verifikations-Payload in den Flash legen
        # und auf die GET-Route weiterleiten. Form-Werte müssen NICHT
        # erneut durchgereicht werden — jedes Input-Feld in
        # tournament_monitor.html.erb liest seinen Default aus
        # @tournament.<attr>; StimulusReflex change-Handler haben jede
        # Nutzer-Bearbeitung bereits in die DB persistiert. Der Flash ist
        # in diesem Projekt Redis-backed (CLAUDE.md → redis-session-store),
        # daher gilt das 4KB-Cookie-Limit nicht und der Payload räumt sich
        # nach genau einem Request automatisch auf.
        flash[:verification_failure] = build_verification_failure_payload(failures)
        redirect_to tournament_monitor_tournament_path(@tournament) and return
      end
    end

    # Validiere ClubCloud-Zugriff nur wenn auto_upload aktiviert ist
    auto_upload_enabled = params[:auto_upload_to_cc].to_i == 1
    if @tournament.tournament_cc.present? && auto_upload_enabled
      begin
        Rails.logger.info "[TournamentsController#start] Validating ClubCloud access (auto_upload enabled)..."
        Setting.ensure_logged_in
        flash[:notice] = "ClubCloud-Zugriff validiert ✓"
      rescue StandardError => e
        # In development: Allow tournament start without ClubCloud (credentials may not be configured)
        if Rails.env.development?
          Rails.logger.warn "[TournamentsController#start] ClubCloud not available in development, continuing anyway..."
          flash[:warning] = "⚠️ ClubCloud nicht verfügbar (Development Mode) - Turnier wird trotzdem gestartet"
        else
          # In production: Block tournament start if ClubCloud validation fails
          flash[:alert] = "ClubCloud-Login fehlgeschlagen: #{e.message}. Bitte prüfen Sie die ClubCloud-Zugangsdaten."
          redirect_to tournament_path(@tournament)
          return
        end
      end
    end

    data_ = @tournament.data
    data_["table_ids"] = params[:table_id]
    data_["balls_goal"] = params[:balls_goal].to_i
    data_["innings_goal"] = params[:innings_goal].to_i
    data_["timeout"] = params[:timeout].to_i
    data_["timeouts"] = params[:timeouts].to_i
    data_["sets_to_play"] = params[:sets_to_play].to_i
    data_["sets_to_win"] = params[:sets_to_win].to_i
    data_["time_out_warm_up_first_min"] = params[:time_out_warm_up_first_min].to_i
    data_["time_out_warm_up_follow_up_min"] = params[:time_out_warm_up_follow_up_min].to_i
    data_["kickoff_switches_with"] = params[:kickoff_switches_with]
    data_["fixed_display_left"] = params[:fixed_display_left].to_s
    data_["color_remains_with_set"] = params[:color_remains_with_set]
    data_["allow_overflow"] = params[:allow_overflow]
    data_["allow_follow_up"] = params[:allow_follow_up]
    data_["auto_upload_to_cc"] = params[:auto_upload_to_cc]
    
    Rails.logger.info "🔍 [START] BEFORE unprotected: #{@tournament.unprotected.inspect}"
    @tournament.unprotected = true
    Rails.logger.info "🔍 [START] AFTER unprotected: #{@tournament.unprotected.inspect}"
    
    @tournament.data_will_change!
    @tournament.assign_attributes(data: data_)
    
    Rails.logger.info "🔍 [START] AFTER assign_attributes: unprotected=#{@tournament.unprotected.inspect}"
    
    # Allow saving global tournament for admin-initiated tournament start
    # This is a conscious admin action (starting tournament) that should be allowed
    # even for global (API) tournaments, as it only changes local state
    @tournament.unprotected = true
    Rails.logger.info "🔍 [START] BEFORE save: unprotected=#{@tournament.unprotected.inspect}, id=#{@tournament.id}"
    @tournament.save
    Rails.logger.info "🔍 [START] AFTER save succeeded"
    
    if @tournament.valid?
      Tournament.transaction do
        @tournament.initialize_tournament_monitor
        @tournament.reload
        @tournament.unprotected = true  # Still needed for state transition
        # AASM event name literally contains "!" (event :start_tournament! at
        # app/models/tournament.rb:290). Because the bang is part of the event
        # NAME (not the AASM `name!` save-variant convention), the auto-generated
        # method does an in-memory transition only and does NOT persist. We have
        # to call save explicitly so the state column reaches the DB.
        # Discovered in quick-260506-k3t when un-skipping 36B-06 tests 3+4
        # surfaced this latent bug (Tournament.changes showed the new state in
        # memory but the DB row stayed at tournament_mode_defined).
        @tournament.start_tournament!
        @tournament.unprotected = true
        @tournament.save
        @tournament.reload
        innings_goal_value = (params[:innings_goal].presence || @tournament.innings_goal).to_i
        balls_goal_value = (params[:balls_goal].presence || @tournament.balls_goal).to_i
        
        Rails.logger.info "===== CONTROLLER START DEBUG ====="
        Rails.logger.info "params[:innings_goal]: #{params[:innings_goal].inspect}"
        Rails.logger.info "innings_goal_value: #{innings_goal_value.inspect}"
        Rails.logger.info "balls_goal_value: #{balls_goal_value.inspect}"
        Rails.logger.info "BEFORE update: tournament_monitor.innings_goal = #{@tournament.tournament_monitor.innings_goal.inspect}"
        
        update_result = @tournament.tournament_monitor.update(current_admin: current_user,
                                              timeout: (params[:timeout].presence || 0).to_i,
                                              timeouts: (params[:timeouts].presence || @tournament.timeouts).to_i,
                                              innings_goal: innings_goal_value,
                                              balls_goal: balls_goal_value,
                                              sets_to_play: (params[:sets_to_play].presence || @tournament.sets_to_play).to_i,
                                              sets_to_win: (params[:sets_to_win].presence || @tournament.sets_to_win).to_i,
                                              kickoff_switches_with: params[:kickoff_switches_with].presence || @tournament.kickoff_switches_with,
                                              color_remains_with_set: params.key?(:color_remains_with_set) ? (params[:color_remains_with_set] == "1") : @tournament.color_remains_with_set,
                                              allow_overflow: params.key?(:allow_overflow) ? (params[:allow_overflow] == "1") : @tournament.allow_overflow,
                                              allow_follow_up: params.key?(:allow_follow_up) ? (params[:allow_follow_up] == "1") : @tournament.allow_follow_up,
                                              fixed_display_left: params[:fixed_display_left].to_s.presence || @tournament.fixed_display_left)
        
        Rails.logger.info "update_result: #{update_result.inspect}"
        Rails.logger.info "AFTER update: tournament_monitor.innings_goal = #{@tournament.tournament_monitor.reload.innings_goal.inspect}"
        Rails.logger.info "===== CONTROLLER START DEBUG END ====="
        
        # CRITICAL: Aktualisiere ALLE TableMonitors mit den aktuellen TournamentMonitor-Parametern
        # Dies muss NACH dem tournament_monitor.update passieren, damit die Werte korrekt sind!
        # Beim erneuten Start werden existierende Spiele einfach wieder auf "warmup" gesetzt,
        # OHNE dass do_placement/initialize_game aufgerufen wird!
        tm = @tournament.tournament_monitor
        # Biathlon: Variante am lokalen TournamentMonitor ablegen (nicht in tournament.data —
        # globale Turniere ueberschreibt ein Sync). Spaetere Runden liest initialize_game von dort.
        biathlon = @tournament.discipline&.name == "Biathlon"
        if biathlon
          tm.data["biathlon"] = TableMonitor::GameSetup.biathlon_params(params[:biathlon])
          tm.data_will_change!
          tm.save!
        end
        Rails.logger.info "===== UPDATING TableMonitors ====="
        Rails.logger.info "TournamentMonitor[#{tm.id}]: innings_goal=#{tm.innings_goal}, balls_goal=#{tm.balls_goal}, handicap_tournier=#{@tournament.handicap_tournier?}"
        tm.table_monitors.each do |table_mon|
          Rails.logger.info "Updating TableMonitor[#{table_mon.id}] with innings_goal=#{tm.innings_goal}"
          
          # Bei Handicap-Turnieren: balls_goal NICHT überschreiben (wurde in do_placement individuell gesetzt)
          # Bei normalen Turnieren: balls_goal einheitlich für beide Spieler setzen
          update_data = {
            "innings_goal" => tm.innings_goal
          }
          # Die erste Runde wurde schon platziert, bevor die Variante am TournamentMonitor stand.
          update_data["biathlon"] = tm.data["biathlon"] if biathlon
          
          unless @tournament.handicap_tournier?
            # Nur bei NICHT-Handicap-Turnieren die balls_goal überschreiben
            update_data["playera"] = { "balls_goal" => tm.balls_goal }
            update_data["playerb"] = { "balls_goal" => tm.balls_goal }
            Rails.logger.info "  Setting balls_goal=#{tm.balls_goal} for both players (normal tournament)"
          else
            Rails.logger.info "  Keeping individual balls_goal values (handicap tournament): playera=#{table_mon.data.dig('playera', 'balls_goal')}, playerb=#{table_mon.data.dig('playerb', 'balls_goal')}"
          end
          
          table_mon.deep_merge_data!(update_data)
          table_mon.save!
          Rails.logger.info "TableMonitor[#{table_mon.id}] updated: innings_goal=#{table_mon.data['innings_goal']}, playera_balls_goal=#{table_mon.data.dig('playera', 'balls_goal')}, playerb_balls_goal=#{table_mon.data.dig('playerb', 'balls_goal')}"
        end
        Rails.logger.info "===== TableMonitors UPDATED ====="
        
        # Broadcast individual teaser updates für tournament_scores view
        # (tournament_scores view hat nur #teaser_X frames, kein #table_scores container)
        Rails.logger.info "===== Broadcasting teasers for all table monitors ====="
        tm.table_monitors.each do |table_mon|
          TableMonitorJob.perform_later(table_mon.id, "teaser") if table_mon.game.present?
        end
      end
      if @tournament.tournament_monitor.present?
        redirect_to tournament_monitor_path(@tournament.tournament_monitor)
      else
        redirect_to tournament_path(@tournament)
      end
    else
      flash[:alert] = @tournament.errors.full_messages
      redirect_to tournament_path(@tournament)
    end
    nil
  end

  # GET /tournaments/new
  def new
    # Phase 25-01: Vorbelegung von season/organizer — ohne beide schlaegt #create still fehl
    # (belongs_to :season und :organizer sind nicht optional). Region aus Carambus.config.context
    # wie in Admin::UserFormHelper#server_region (region-agnostisch, kein hartes Shortname).
    @season = Season.current_season
    @tournament = Tournament.new(season: @season, organizer: server_region_for_new)
  end

  # GET /tournaments/1/edit
  def edit; end

  # POST /tournaments
  def create
    @tournament = Tournament.new(tournament_params)
    @league = League.find_by_id(params["league_id"])
    if @league.present?
      @tournament.organizer = @league.organizer
      @tournament.single_or_league = "league"
      @tournament.season = @league.season
      @tournament.league = @league
    else
      @tournament.single_or_league = "single"
    end
    # Phase 25-01: CC-lose Neuanlage — kein automatischer CC-Upload. Nur im create-Pfad,
    # der Spalten-Default bleibt unberuehrt (Setter schreibt bei new_record? direkt ins Attribut).
    @tournament.auto_upload_to_cc = false

    if @tournament.save
      redirect_to @tournament, notice: "Tournament was successfully created."
    else
      # Fehler sichtbar machen statt still zurueckzuleiten (redirect_back verwarf sie).
      @season = @tournament.season || Season.current_season
      render :new, status: :unprocessable_entity
    end
  end

  # PATCH/PUT /tournaments/1
  def update
    @tournament.unprotected = true

    # Plan 14-G.3 / F3-B: Pundit-authorize bei TL-Change.
    # Nur prüfen wenn turnier_leiter_user_id im Payload abweicht vom Bestand.
    new_tl = tournament_params[:turnier_leiter_user_id]
    if new_tl.present? && new_tl.to_s != @tournament.turnier_leiter_user_id.to_s
      begin
        authorize @tournament, :assign_leiter?
      rescue Pundit::NotAuthorizedError
        flash[:alert] = I18n.t("tournaments.errors.assign_leiter_denied",
          default: "Authority-Denied: kein Recht TL zu benennen für dieses Turnier.")
        redirect_to(@tournament) and return
      end
    end

    if @tournament.update(tournament_params)
      redirect_to @tournament, notice: "Tournament was successfully updated."
    else
      render :edit
    end
  rescue StandardError => e
    # Vorher wurde hier nur geloggt — ohne Render/Redirect antwortete Rails mit
    # 204 No Content, das Update war fuer den Nutzer stillschweigend verschwunden.
    Rails.logger.error "#{e} #{e.backtrace.join("\n")}"
    raise if performed? # Fehler nach dem Rendern — nicht noch einmal rendern

    flash.now[:alert] = I18n.t("tournaments.errors.update_failed",
      default: "Aktualisierung fehlgeschlagen: %{message}", message: e.message)
    render :edit, status: :unprocessable_entity
  end

  # DELETE /tournaments/1
  def destroy
    @tournament.destroy
    redirect_to tournaments_url, notice: "Tournament was successfully destroyed."
  end

  # POST /tournaments/1/release_draft
  #
  # Gibt einen Saison-Kopie-Entwurf frei: entfernt `data["draft"]`, sodass ihn der
  # Meldelisten-Ingest der Authority holt (der Endpunkt liefert nur `without_drafts`).
  # Vorher werden die Felder geprueft, die ein Turnier fuer den Ingest tragbar machen — ein
  # freigegebenes Turnier ohne Disziplin oder mit Platzhalter-Datum waere auf der Authority Muell.
  def release_draft
    unless @tournament.draft?
      redirect_to tournaments_path(drafts: 1),
        alert: t("tournaments.release_draft.not_a_draft", default: "Dieses Turnier ist kein Entwurf.")
      return
    end

    missing = draft_release_blockers(@tournament)
    if missing.any?
      redirect_to tournaments_path(drafts: 1),
        alert: t("tournaments.release_draft.incomplete", fields: missing.join(", "),
          default: "Freigabe nicht möglich — es fehlt: %{fields}.")
      return
    end

    @tournament.unprotected = true
    @tournament.update!(data: @tournament.data.except("draft"))

    # ① CC-loser Short-Circuit: die Authority sofort (fehlertolerant, im Hintergrund) anstoßen, die
    # Meldeliste einzulesen — statt bis zum stündlichen Cron zu warten. Scheitert der Job, bleibt die
    # Freigabe trotzdem gültig (lokaler Stand führt); der Cron bzw. ein On-demand-Reload zieht nach.
    EntryListSyncJob.enqueue_for(tournament: @tournament)

    redirect_to tournaments_path,
      notice: t("tournaments.release_draft.done", title: @tournament.title,
        default: "„%{title}“ ist freigegeben und wird von der Authority übernommen.")
  end

  def define_participants
    # Plan 36-06 (Betreiber 2026-08-06): Die Liste wird beim ÖFFNEN lokal, nicht erst bei der ersten
    # Änderung. Grund ist der Ablauf: "Teilnehmerliste abschließen" (finish_seeding) wird erst
    # erreichbar, wenn lokale Seedings existieren — `wizard_current_step` steigt sonst nicht auf 3
    # (tournament_wizard_helper.rb:53). Wer über den Direktlink der Detailseite hereinkommt, blieb
    # damit im Ablauf stecken, obwohl die Liste vor ihm stand.
    #
    # Dass ein GET schreibt, ist hier vertretbar: die Action ist doppelt gegated
    # (`ensure_local_server` + `authorize_manage_teilnehmerliste`), und dieses Formular ZU ÖFFNEN
    # ist genau der Vorgang, die Meldeliste in die lokale Bearbeitung zu übernehmen — dasselbe, was
    # der Wizard-Knopf in Schritt 2 ausdrücklich tut. Idempotent: liegt schon eine lokale Liste vor,
    # passiert nichts.
    RegionServer::PlayerRegistration.materialize_effective_seedings!(@tournament)

    @seedings = @tournament.seedings
    @league = @tournament.league

    # Berechne mögliche Turnierpläne und Gruppenzuordnungen (wie in finalize_modus)
    @tournament.seedings.where(player_id: nil).destroy_all

    # Plan 32-03: effective_seedings (lokale bevorzugen, sonst ClubCloud) statt dupliziertem has_local-Idiom
    @participant_count = @tournament.effective_participants
                                    .count

    # Versuche TournamentPlan anhand extrahierter Info zu finden (z.B. "T21", aber NICHT T0/T00)
    # Plan-Name aus der Einladung, normalisiert (siehe TournamentPlan.from_modus_label)
    @proposed_discipline_tournament_plan =
      ::TournamentPlan.from_modus_label(@tournament.data["extracted_plan_info"])

    # Fallback: Suche nach Spielerzahl + Disziplin (aber NICHT T0/T00/T000)
    unless @proposed_discipline_tournament_plan.present?
      # Erst mit player_class versuchen
      @proposed_discipline_tournament_plan = ::TournamentPlan.joins(discipline_tournament_plans: :discipline)
                                                             .where(discipline_tournament_plans: {
                                                                      players: @participant_count,
                                                                      player_class: @tournament.player_class,
                                                                      discipline_id: @tournament.discipline_id
                                                                    })
                                                             .where.not(name: ['T0', 'T00', 'T000'])
                                                             .first

      # Fallback ohne player_class (wenn keiner gefunden wurde)
      unless @proposed_discipline_tournament_plan.present?
        @proposed_discipline_tournament_plan = ::TournamentPlan.joins(discipline_tournament_plans: :discipline)
                                                               .where(discipline_tournament_plans: {
                                                                        players: @participant_count,
                                                                        discipline_id: @tournament.discipline_id
                                                                      })
                                                               .where.not(name: ['T0', 'T00', 'T000'])
                                                               .first
      end
    end

    if @proposed_discipline_tournament_plan.present?
      # Berechne IMMER die NBV-Standard-Gruppenbildung
      @nbv_groups = TournamentMonitor.distribute_to_group(
        @tournament.effective_participants.order(:position).map(&:player),
        @proposed_discipline_tournament_plan.ngroups,
        @proposed_discipline_tournament_plan.group_sizes
      )

      # Wenn extrahierte Gruppenbildung vorhanden: vergleiche
      if @tournament.data["extracted_group_assignment"].present?
        @extracted_groups = convert_position_groups_to_player_groups(
          @tournament.data["extracted_group_assignment"],
          @tournament
        )

        @groups_match = groups_identical?(@extracted_groups, @nbv_groups)
        @groups = @extracted_groups
        @groups_source = @groups_match ? :extracted_matches_nbv : :extracted_differs_from_nbv
      else
        # Keine Extraktion: Verwende NBV
        @groups = @nbv_groups
        @groups_source = :algorithm
      end
    end

    # Alternative Pläne (gleiche Disziplin, maximal 3)
    @alternatives_same_discipline = ::TournamentPlan.joins(discipline_tournament_plans: :discipline)
                                                    .where.not(tournament_plans: { id: @proposed_discipline_tournament_plan&.id })
                                                    .where(discipline_tournament_plans: {
                                                             players: @participant_count,
                                                             discipline_id: @tournament.discipline_id
                                                           }).limit(3).to_a.uniq

    # Weitere alternative Pläne (andere Disziplinen, OHNE Default- und KO-Pläne)
    @alternatives_other_disciplines = ::TournamentPlan
                                      .where.not(tournament_plans: { id: [@proposed_discipline_tournament_plan&.id] + @alternatives_same_discipline.map(&:id) })
                                      .where(players: @participant_count)
                                      .where.not("name LIKE 'Default%'")  # Keine Default-Pläne
                                      .where.not("name LIKE 'KO%'")       # Keine KO-Pläne
                                      .to_a.uniq

    # Entferne bereits vorhandene Pläne
    @alternatives_other_disciplines -= [@proposed_discipline_tournament_plan] + @alternatives_same_discipline
  end

  def new_team; end

  def add_team
    team_players = []
    (1..@tournament.team_size).each_with_index do |n, ix|
      next unless params["player_#{n}_ba_id"].present?

      player = Player.find_by_ba_id(params["player_#{n}_ba_id"])
      if player.present?
        team_players[ix] = player
      else
        redirect_to define_participants_tournament_path(@tournament),
                    alert: t("No Player with ba_id #{params["player_#{n}_ba_id"]}")
        return
      end
    end
    team_players.sort_by!(&:ba_id)
    team = Team.find_or_create_by!(tournament_id: @tournament.id, firstname: team_players[0].firstname,
                                   lastname: team_players[0].lastname)
    ary = team_players.map do |pl|
      {
        "firstname" => pl.firstname,
        "lastname" => pl.lastname,
        "player_id" => pl.id,
        "ba_id" => pl.ba_id
      }
    end
    team.deep_merge_data!("players" => ary)
    team.save!
    @tournament.reload
    redirect_to define_participants_tournament_path(@tournament)
  rescue StandardError => e
    Rails.logger.info "#{e} #{e.backtrace.join("\n")}"
  end

  # GET /tournaments/:id/compare_seedings
  def compare_seedings
    @local_seedings = @tournament.seedings
                                 .where("seedings.id >= #{Seeding::MIN_ID}")
                                 .order(:position)
    @clubcloud_seedings = @tournament.seedings
                                     .where("seedings.id < #{Seeding::MIN_ID}")
                                     .order(:position)
  end

  # POST /tournaments/:id/upload_invitation
  def upload_invitation
    if params[:invitation_file].present?
      uploaded_file = params[:invitation_file]

      # Speichere temporär
      file_path = Rails.root.join("tmp", "invitation_#{@tournament.id}#{File.extname(uploaded_file.original_filename)}")
      File.binwrite(file_path, uploaded_file.read)

      # Speichere Pfad im Tournament (mit unprotected für global records)
      @tournament.unprotected = true
      @tournament.data = @tournament.data.merge({
                                                  "invitation_file_path" => file_path.to_s,
                                                  "invitation_filename" => uploaded_file.original_filename
                                                })
      @tournament.save!
      @tournament.unprotected = false

      # Automatisch parsen
      redirect_to parse_invitation_tournament_path(@tournament)
    else
      flash[:alert] = "Bitte wählen Sie eine Datei aus"
      redirect_to compare_seedings_tournament_path(@tournament)
    end
  end

  # GET /tournaments/:id/parse_invitation
  def parse_invitation
    file_path = @tournament.data["invitation_file_path"]

    if file_path.blank? || !File.exist?(file_path)
      flash[:alert] = "Keine Einladung hochgeladen"
      redirect_to compare_seedings_tournament_path(@tournament)
      return
    end

    # Extrahiere Setzliste
    @extraction_result = SeedingListExtractor.extract_from_file(file_path)

    if @extraction_result[:success]
      # Matched mit Datenbank
      @match_result = SeedingListExtractor.match_with_database(
        @extraction_result[:players],
        @tournament
      )

      # Speichere extrahierte Daten
      data_updates = {}
      if @extraction_result[:group_assignment].present?
        data_updates["extracted_group_assignment"] =
          @extraction_result[:group_assignment]
      end
      data_updates["extracted_plan_info"] = @extraction_result[:plan_info] if @extraction_result[:plan_info].present?

      # Speichere extrahierte Turnier-Parameter
      if @extraction_result[:extracted_params].present?
        if @extraction_result[:extracted_params][:balls_goal].present?
          data_updates["extracted_balls_goal"] =
            @extraction_result[:extracted_params][:balls_goal]
        end
        if @extraction_result[:extracted_params][:innings_goal].present?
          data_updates["extracted_innings_goal"] =
            @extraction_result[:extracted_params][:innings_goal]
        end
      end

      if data_updates.any?
        @tournament.unprotected = true
        @tournament.data = @tournament.data.merge(data_updates)
        @tournament.save!
        @tournament.unprotected = false
      end
    end

    # Zeige Ergebnis
    render :parse_invitation
  end

  # POST /tournaments/:id/recalculate_groups
  # Option C: Verwirft extrahierte Gruppenbildung und berechnet neu
  def recalculate_groups
    @tournament.unprotected = true
    @tournament.data = @tournament.data.except("extracted_group_assignment")
    @tournament.save!
    @tournament.unprotected = false

    redirect_to finalize_modus_tournament_path(@tournament),
                notice: "✅ Gruppenbildung neu berechnet (NBV-Algorithmus)"
  end

  # POST /tournaments/:id/add_player_by_dbu
  def add_player_by_dbu
    dbu_input = params[:dbu_nr]

    if dbu_input.blank?
      redirect_to define_participants_tournament_path(@tournament),
                  alert: "Bitte DBU-Nummer(n) eingeben"
      return
    end

    # Plan 35-01: Melde-Datenschicht liegt in RegionServer::PlayerRegistration — geteilt mit dem
    # CC-losen Meldelisten-Fluss, damit die dbu_nr-Auflösung nicht in zwei Kopien driftet.
    # Verhalten unverändert: Split/Strip, Dublettencheck über effective_seedings (Plan 32-03),
    # fortlaufende Position, CC-Push (Plan 44-02, no-op ohne tournament_cc).
    result = RegionServer::PlayerRegistration.register_by_dbu(
      tournament: @tournament, dbu_input: dbu_input, acting_user: current_user
    )

    # Wortlaute bleiben wie gewachsen — die Formulierung gehört dem Controller, nicht dem Service.
    added = result.added.map { |e| "#{e[:player].fullname} (#{e[:dbu_nr]}, Pos. #{e[:position]})" }
    already_exists = result.already_exists.map { |e| "#{e[:player].fullname} (#{e[:dbu_nr]}, Pos. #{e[:position]})" }
    not_found = result.not_found

    # Build summary message
    messages = []
    messages << "✅ #{added.size} Spieler hinzugefügt: #{added.join(', ')}" if added.any?
    messages << "ℹ️ #{already_exists.size} bereits vorhanden: #{already_exists.join(', ')}" if already_exists.any?
    messages << "❌ #{not_found.size} nicht gefunden (DBU): #{not_found.join(', ')}" if not_found.any?

    message_type = if added.any?
                     :notice
                   elsif not_found.any?
                     :alert
                   else
                     :notice
                   end

    redirect_to define_participants_tournament_path(@tournament),
                message_type => messages.join(' | ')
  end

  # GET /tournaments/:id/players_by_club?club_id=N (JSON)
  #
  # Plan 26-01: speist die Club->Spieler-Kaskade der Meldeliste. Liefert die Spieler eines Vereins
  # aus der laufenden Saison, OHNE die bereits gemeldeten — die `dbu_nr` im Payload traegt die
  # Uebernahme in den bestehenden add_player_by_dbu-Pfad.
  #
  # Abgrenzung zu Admin::UsersController#players_by_club: der ist `system_admin?`-only und damit
  # fuer Sportwarte nicht nutzbar. Schutz hier = `ensure_local_server` wie bei define_participants.
  def players_by_club
    # Plan 35-01: Query liegt in RegionServer::PlayerRegistration (geteilt mit dem CC-losen
    # Meldelisten-Fluss). Verhalten unverändert, inkl. Turniersaison-Fallstrick und Sortierung.
    render json: RegionServer::PlayerRegistration.selectable_players(
      tournament: @tournament, club_id: params[:club_id]
    )
  end

  # POST /tournaments/:id/apply_seeding_order
  def apply_seeding_order
    seeding_order = params[:seeding_order] # Array von Player IDs in Reihenfolge
    balls_goal_hash = params[:balls_goal] || {} # Hash mit player_id => balls_goal

    if seeding_order.present?
      # Erstelle oder aktualisiere lokale Seedings in der neuen Reihenfolge
      Seeding.transaction do
        # Lösche alte lokale Seedings
        @tournament.seedings.where("seedings.id >= #{Seeding::MIN_ID}").destroy_all

        # Erstelle neue in der richtigen Reihenfolge (inkl. Vorgaben)
        seeding_order.each_with_index do |player_id, index|
          @tournament.seedings.create!(
            player_id: player_id,
            position: index + 1,
            balls_goal: balls_goal_hash[player_id.to_s]&.to_i
          )
        end
      end

      # Plan 32-04 (Konzern B, Modell X): Setzliste gesetzt → Teilnehmer-Seedings auf seeded
      # transitionieren. Verhaltensneutral (effective_seedings liest bis 32-05 noch MIN_ID-basiert).
      @tournament.mark_effective_seedings!(:seed)

      # Info-Message: Mit/ohne Vorgaben
      has_handicaps = balls_goal_hash.values.any?(&:present?)
      notice_text = if has_handicaps
                      "✅ Setzliste mit Vorgaben übernommen (#{seeding_order.count} Spieler)"
                    else
                      "✅ Setzliste übernommen (#{seeding_order.count} Spieler)"
                    end

      # Leite zu Schritt 3 weiter (Teilnehmerliste bearbeiten)
      redirect_to define_participants_tournament_path(@tournament), notice: notice_text
    else
      redirect_to compare_seedings_tournament_path(@tournament),
                  alert: "Keine Reihenfolge ausgewählt"
    end
  end

  # POST /tournaments/:id/use_clubcloud_as_participants
  # Konvertiert ClubCloud-Seedings zu lokalen Seedings, sortiert nach Rangliste und leitet zu Schritt 3 weiter
  def use_clubcloud_as_participants
    clubcloud_seedings = @tournament.seedings
                                    .where("seedings.id < #{Seeding::MIN_ID}")
                                    .order(:position)

    if clubcloud_seedings.any?
      # Konvertiere ClubCloud-Seedings zu lokalen Seedings
      Seeding.transaction do
        # Lösche alte lokale Seedings
        @tournament.seedings.where("seedings.id >= #{Seeding::MIN_ID}").destroy_all

        # Erstelle neue lokale Seedings (ohne Position, wird gleich sortiert)
        #
        # Plan 36-05: Ein `no_show` reist ALS `no_show` mit (Betreiber 2026-08-05, nach dem Test auf
        # bcw). Bisher startete jede Kopie im Initialzustand "registered" (seeding.rb:29) — ein in
        # der Quelle gestrichener Spieler kam damit als regulaerer Teilnehmer zurueck. Ihn gar nicht
        # zu kopieren waere die andere Uebertreibung: dann verschwindet er aus der Liste und laesst
        # sich nur ueber die Spielereingabe zurueckholen. Als `no_show` kopiert steht er mit leerem
        # Haken da und ist mit einem Klick wieder dabei — genau wie vor der Uebernahme.
        # Plan 56-08: "gestrichen" = nicht aktiv nach Tournament#effective_participants. Mit
        # CC-Teilnehmerliste (56-09) sind das auch die nur Gemeldeten; mit alten Daten genau no_show.
        # Nach dem destroy_all oben ist die effektive Menge die CC-Menge.
        active_ids = @tournament.effective_participants.pluck(:id)
        clubcloud_seedings.each do |cc_seeding|
          attrs = {player_id: cc_seeding.player_id, balls_goal: cc_seeding.balls_goal}
          attrs[:state] = "no_show" unless active_ids.include?(cc_seeding.id)
          @tournament.seedings.create!(attrs)
        end
      end

      # Sortiere nach Rangliste (verwende effective_gd Logik)
      if local_server?
        # Berechne effektive Rankings (wie in calculate_and_cache_rankings)
        if @tournament.organizer.is_a?(Region) && @tournament.discipline.present?
          # Recency ueber den Saison-NAMEN (id/ba_id sind durch internationales Scrapen verrutscht).
          seasons = Season.recent_valid(3)

          all_rankings = PlayerRanking.where(
            discipline_id: @tournament.discipline_id,
            season_id: seasons.pluck(:id),
            region_id: @tournament.organizer_id
          ).to_a

          rankings_by_player = all_rankings.group_by(&:player_id)
          player_effective_gd = {}

          rankings_by_player.each do |player_id, rankings|
            gd_values = seasons.map do |season|
              ranking = rankings.find { |r| r.season_id == season.id }
              ranking&.gd
            end
            effective_gd = gd_values[2] || gd_values[1] || gd_values[0]
            player_effective_gd[player_id] = effective_gd if effective_gd.present?
          end

          sorted_players = player_effective_gd.sort_by { |_player_id, gd| -gd }
          player_rank = {}
          sorted_players.each_with_index do |(player_id, _gd), index|
            player_rank[player_id] = index + 1
          end
        else
          player_rank = {}
        end

        hash = {}
        @tournament.seedings.where("seedings.id >= #{Seeding::MIN_ID}").each do |seeding|
          if @tournament.handicap_tournier
            # Bei Handicap-Turnieren: Nach Vorgabe sortieren (höhere Vorgabe = schwächer = höhere Position)
            hash[seeding] = -seeding.balls_goal.to_i
          else
            # Normale Turniere: Nach effektivem Ranking sortieren
            hash[seeding] = if @tournament.team_size > 1
                              999
                            else
                              player_rank[seeding.player_id] || 999
                            end
          end
        end

        # Sortiere und setze Positionen
        sorted = hash.to_a.sort_by { |a| a[1] }
        sorted.each_with_index do |a, ix|
          seeding, = a
          seeding.update(position: ix + 1)
        end
      end

      # Plan 32-04 (Konzern B, Modell X): Meldeliste als Teilnehmer uebernommen/sortiert → auf seeded
      # transitionieren. Verhaltensneutral (effective_seedings liest bis 32-05 noch MIN_ID-basiert).
      @tournament.mark_effective_seedings!(:seed)

      redirect_to define_participants_tournament_path(@tournament),
                  notice: "✅ Meldeliste übernommen und nach Rangliste sortiert (#{clubcloud_seedings.count} Spieler)"
    elsif @tournament.seedings.any?
      # Falls keine ClubCloud-Seedings, aber andere Seedings existieren
      # Überspringe die Konvertierung und gehe direkt zu Schritt 3
      redirect_to define_participants_tournament_path(@tournament),
                  notice: "✅ Weiter zu Schritt 3 mit vorhandenen Seedings (#{@tournament.seedings.count} Spieler)"
    else
      redirect_to compare_seedings_tournament_path(@tournament),
                  alert: "Keine Spieler verfügbar. Bitte zuerst Meldeliste laden (Schritt 1)."
    end
  end

  # POST /tournaments/:id/update_seeding_position
  # Aktualisiert die Position eines Seedings (für Drag & Drop oder Up/Down)
  def update_seeding_position
    seeding_id = params[:seeding_id]
    new_position = params[:position].to_i

    if seeding_id.present? && new_position.positive?
      seeding = @tournament.seedings.find(seeding_id)

      # Verwende acts_as_list move_to_position wenn verfügbar
      if seeding.respond_to?(:move_to_position)
        seeding.move_to_position(new_position)
      else
        # Fallback: Manuelles Verschieben
        old_position = seeding.position
        if old_position != new_position
          Seeding.transaction do
            # Verschiebe andere Seedings
            if old_position < new_position
              # Nach unten verschoben
              @tournament.seedings
                         .where("seedings.id >= #{Seeding::MIN_ID}")
                         .where("position > ? AND position <= ?", old_position, new_position)
                         .update_all("position = position - 1")
            else
              # Nach oben verschoben
              @tournament.seedings
                         .where("seedings.id >= #{Seeding::MIN_ID}")
                         .where("position >= ? AND position < ?", new_position, old_position)
                         .update_all("position = position + 1")
            end
            # Setze neue Position
            seeding.update_column(:position, new_position)
          end
        end
      end

      head :ok
    else
      head :bad_request
    end
  end

  private

  # UI-07 D-17/D-18: vergleicht die im Start-Formular übermittelten
  # Parameter mit Discipline#parameter_ranges und liefert eine Liste von
  # Ausreißern. Liefert [] wenn alles in Ordnung.
  #
  # Shape des Rückgabewerts:
  #   [{ field: :balls_goal, value: 9999, range: (50..500),
  #      label: "Bälle-Ziel" }, ...]
  def verify_tournament_start_parameters(tournament, raw_params)
    ranges = tournament.discipline&.parameter_ranges(tournament: tournament) || {}
    return [] if ranges.empty?

    UI_07_FIELDS.each_with_object([]) do |field, failures|
      range = ranges[field]
      next unless range

      raw = raw_params[field]
      next if raw.nil? || raw.to_s.strip.empty?

      value = raw.to_i
      next if range.cover?(value)

      failures << {
        field: field,
        value: value,
        range: range,
        label: I18n.t("tournaments.monitor_form.labels.#{field}", default: field.to_s.humanize)
      }
    end
  end

  # UI-07: baut das Hash, das an shared/confirmation_modal übergeben wird,
  # inklusive des Body-Textes, der alle Ausreißer inkl. Bereich auflistet.
  # Der Body-String wird in echtem Ruby mit "\n" gebaut (echte Newlines),
  # damit das Modal via whitespace-pre-line korrekt umbricht.
  def build_verification_failure_payload(failures)
    body_lines = failures.map do |f|
      "#{f[:label]} = #{f[:value]} (üblich: #{f[:range].first}-#{f[:range].last})"
    end
    body_intro = I18n.t(
      "tournaments.monitor_form.verification.body_intro",
      default: "Die folgenden Werte liegen außerhalb des üblichen Bereichs für diese Disziplin. Bitte prüfen und bestätigen, wenn sie wirklich gewollt sind:"
    )
    # JSON cookie-session contract: string keys are the wire format. Symbol keys
    # would survive Marshal (development.rb redis_session_store) but become strings
    # under Rails 7.2's default :json serializer (test.rb / staging.rb / production-*.rb).
    # Writing strings here makes the round-trip a no-op and prevents nil reads in the view.
    # See quick-260506-k3t for the bug history.
    {
      "failures" => failures,
      "body_text" => body_intro + "\n\n" + body_lines.join("\n")
    }
  end

  # Stellt sicher dass Rankings gecacht sind (für alte lokale Turniere)
  def ensure_rankings_cached
    return unless @tournament
    return unless @tournament.id.present? && @tournament.id >= Tournament::MIN_ID # Nur für lokale Tournaments
    return if @tournament.data["player_rankings"].present?

    # Berechne Rankings wenn Seedings vorhanden sind (auch wenn State noch nicht korrekt)
    return unless @tournament.seedings.any?

    Rails.logger.info "[ensure_rankings_cached] Calculating rankings for tournament #{@tournament.id}"
    @tournament.calculate_and_cache_rankings
  end

  # Konvertiert Positions-basierte Gruppenbildung zu Player-IDs
  # Input: { 1 => [1, 5, 9], 2 => [2, 6, 10], ... } (Positionen)
  # Output: { "group1" => [player_id1, player_id5, ...], ... }
  def convert_position_groups_to_player_groups(position_groups, tournament)
    # Plan 32-03: effective_seedings (lokale bevorzugen, sonst ClubCloud) statt dupliziertem has_local-Idiom
    seedings = tournament.effective_participants
                         .order(:position)
                         .to_a

    player_groups = {}
    position_groups.each do |group_no, positions|
      player_groups["group#{group_no}"] = positions.map do |pos|
        seedings[pos - 1]&.player_id # Position 1 = Index 0
      end.compact
    end

    player_groups
  end

  # Vergleicht zwei Gruppenbildungen (als Hash mit Player-IDs)
  # Returns true wenn identisch, false wenn unterschiedlich
  def groups_identical?(groups_a, groups_b)
    return false if groups_a.nil? || groups_b.nil?
    return false if groups_a.keys.sort != groups_b.keys.sort

    groups_a.keys.all? do |group_key|
      # Vergleiche als Sets (Reihenfolge egal innerhalb der Gruppe)
      groups_a[group_key].sort == groups_b[group_key].sort
    end
  end

  def load_clubcloud_seedings
    @clubcloud_seedings = @tournament.seedings
                                    .where("seedings.id < ?", Seeding::MIN_ID)
                                    .order(:position)
  end

  # Use callbacks to share common setup or constraints between actions.
  def set_tournament
    @tournament = Tournament.find(params[:id])
  end

  # Only allow a trusted parameter "white list" through.
  def tournament_params
    permitted = params.require(:tournament).permit(:title, :discipline_id, :modus, :age_restriction, :date, :accredation_end,
                                       :location_text, :location_id, :ba_id, :season_id, :region_id, :end_date, :plan_or_show,
                                       :single_or_league, :shortname, :data, :ba_state, :state, :last_ba_sync_date,
                                       :player_class, :tournament_plan_id, :innings_goal, :timeouts, :timeout, :balls_goal,
                                       :handicap_tournier, :league_id, :organizer_id, :organizer_type, :manual_assignment, :continuous_placements,
                                       :sets_to_win, :sets_to_play, :team_size, :kickoff_switches_with, :fixed_display_left,
                                       :color_remains_with_set, :allow_overflow, :allow_follow_up,
                                       :turnier_leiter_user_id, :source_url)
    # Bugfix (HANDOFF tournament-create-500, 2026-08-18): Das "Lokale Konfiguration"-text_area
    # im _form submittet `data` als String; `serialize :data, type: Hash` wirft sonst
    # SerializationTypeMismatch beim Speichern (create + update, 100% Ausfall von /tournaments/new).
    # Blank-String -> {}, sonst JSON parsen (ungueltiges JSON faellt auf {} zurueck).
    if permitted[:data].is_a?(String)
      raw = permitted[:data].strip
      permitted[:data] = raw.empty? ? {} : (JSON.parse(raw) rescue {})
    end
    permitted
  end

  # Phase 25-01: Server-Region aus der Scenario-Config (Carambus.config.context) fuer die
  # Organizer-Vorbelegung bei Neuanlage. Muster aus Admin::UserFormHelper#server_region.
  # nil, wenn kein Kontext gesetzt ist — dann muss der Organizer im Formular gewaehlt werden.
  def server_region_for_new
    ctx = (Carambus.config.context.to_s if Carambus.config.respond_to?(:context))
    return nil if ctx.blank?

    Region.find_by("UPPER(shortname) = ?", ctx.upcase)
  rescue
    nil
  end

  # Setzt @region, @to_season und @from_season fuer die Saison-Kopie.
  # false + redirect, wenn eine der drei nicht bestimmbar ist.
  def prepare_season_copy
    @region = server_region_for_new
    if @region.nil?
      redirect_to tournaments_path,
        alert: t("tournaments.copy_season.no_region",
          default: "Diese Instanz hat keine Region (scenario.context). Saison-Kopie nicht möglich.")
      return false
    end

    # Zielsaison ist die AKTUELLE Saison, nicht die des Scope-Bands: dessen Default ist bis zum
    # 15.08. bewusst die VORsaison (ScopeResolver#transition_previous_season). Der Sportwart will im
    # Sommer aber genau die kommende Saison fuellen — der Scope-Default waere hier ein Fallstrick.
    @to_season = Season.find_by(id: params[:to_season_id]) || Season.current_season
    @from_season = @to_season&.previous

    if @to_season.nil? || @from_season.nil?
      redirect_to tournaments_path,
        alert: t("tournaments.copy_season.no_season",
          default: "Ziel- oder Vorsaison nicht bestimmbar.")
      return false
    end

    true
  end

  def season_copier
    Tournament::SeasonCopier.new(region: @region, from_season: @from_season, to_season: @to_season)
  end

  # Branch = Wurzel des Disziplin-Baums (Karambol/Pool/Snooker/Kegel).
  def branch_name(tournament)
    tournament.discipline&.root&.name
  end
  helper_method :branch_name

  # Felder, ohne die ein freigegebenes Turnier auf der Authority unbrauchbar waere. Als Liste
  # zurueckgegeben, damit die Freigabe dem Sportwart genau sagt, was noch fehlt.
  # `tournament_plan_id` ist bewusst NICHT dabei — der Plan wird erst im Turniermanagement anhand
  # der Spielerzahl gesetzt.
  def draft_release_blockers(tournament)
    blockers = []
    blockers << t("tournament.shortname", default: "Kurzname") if tournament.shortname.blank?
    blockers << t("tournament.discipline", default: "Disziplin") if tournament.discipline_id.blank?
    # copy_season verschiebt das Datum; ein Platzhalter (Epoch) bedeutet "kein echtes Datum".
    blockers << t("tournament.date", default: "Datum") if tournament.date.blank? || tournament.date.year <= 1970
    blockers
  end

  # Stellt sicher, dass Turniermanagement nur auf lokalen Servern möglich ist
  # API Server dient nur zum Lesen und als Datenquelle
  # Auch auf lokalen Servern: Wenn ClubCloud-Ergebnisse vorliegen, ist das Turnier schreibgeschützt
  # Plan 32-07: Pundit-Gate für die Teilnehmerlisten-Schreibaktionen. Ablehnung → Flash + Redirect auf das
  # Turnier (before_action-Redirect halted die Kette). Muster wie der assign_leiter?-Guard in #update.
  def authorize_manage_teilnehmerliste
    authorize @tournament, :manage_teilnehmerliste?
  rescue Pundit::NotAuthorizedError
    flash[:alert] = I18n.t("tournaments.errors.manage_teilnehmerliste_denied")
    redirect_to(@tournament)
  end

  # Plan 17-05: Gate fuer Stammdaten. Bewusst nicht `admin_only_check` — dessen Ausnahme
  # `guest_player_creation?` liesse das Scoreboard-Konto mit club_id + season_id durch.
  def require_tournament_admin
    return if current_user&.admin?

    flash[:alert] = I18n.t("tournaments.errors.admin_required")
    redirect_to(@tournament || tournaments_path)
  end

  # Plan 17-05: Gate fuer das Einrichten eines Turniers, Aufbau wie authorize_manage_teilnehmerliste.
  def authorize_prepare_tournament
    authorize @tournament, :prepare_tournament?
  rescue Pundit::NotAuthorizedError
    flash[:alert] = I18n.t("tournaments.errors.prepare_tournament_denied")
    redirect_to(@tournament)
  end

  def ensure_local_server
    unless local_server?
      flash[:alert] =
        "⚠️ Turniermanagement ist nur auf lokalen Servern möglich. Der API Server dient ausschließlich als zentrale Datenquelle."
      redirect_to tournaments_path
      return
    end

    # Auch auf lokalen Servern: Prüfe ob ClubCloud-Ergebnisse vorliegen
    return unless @tournament&.has_clubcloud_results?

    # Sysadmin darf mit reload_games=true auch geschlossene Turniere neu laden
    if action_name == 'reload_from_cc' && params[:reload_games] == 'true' && current_user&.privileged_access?
      return
    end

    flash[:alert] =
      "⚠️ Dieses Turnier hat bereits Ergebnisse aus der ClubCloud und ist schreibgeschützt. Die ClubCloud ist die führende Datenquelle für abgeschlossene Turniere."
    redirect_to tournament_path(@tournament)
  end
end
