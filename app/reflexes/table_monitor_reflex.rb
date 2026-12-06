# frozen_string_literal: true

class TableMonitorReflex < ApplicationReflex
  # Add Reflex methods in this file.
  #
  # All Reflex instances expose the following properties:
  #
  #   - connection - the ActionCable connection
  #   - channel - the ActionCable channel
  #   - request - an ActionDispatch::Request proxy for the socket connection
  #   - session - the ActionDispatch::Session store for the current visitor
  #   - url - the URL of the page that triggered the reflex
  #   - element - a Hash like object that represents the HTML element that triggered the reflex
  #   - params - parameters from the element's closest form (if any)
  #
  # Example:
  #
  #   def example(argument=true)
  #     # Your logic here...
  #     # Any declared instance variables will be made available to the Rails controller and view.
  #   end
  #
  # Learn more at: https://docs.stimulusreflex.com
  #
  DEBUG = Rails.env != "production"
  (0..9).each do |i|
    define_method :"nnn_#{i}" do
      Rails.logger.info "+++++++++++++++++>>> #{"nnn_#{i}"} <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
      key(element.dataset[:id], i)
    end
  end

  def key(table_monitor_id, val)
    if DEBUG
      Rails.logger.info "+++++++++++++++++>>> #{"key(#{table_monitor_id}, #{val})"} <<<++++++++++++++++++++++++++++++++++++++"
    end
    
    # Skip broadcasts on API Server (no scoreboards running)
    # This reflex should rarely be triggered on API server anyway
    unless ApplicationRecord.local_server?
      Rails.logger.info "🔔 TableMonitorReflex skipped (API Server - no scoreboards)"
      morph :nothing
      return
    end
    
    morph :nothing
    if TableMonitor::NNN == "db"
      table_monitor_id = element.andand.dataset[:id]
      @table_monitor = TableMonitor.find(table_monitor_id)
      @table_monitor.update(nnn: if val == "c"
                                   0
                                 else
                                   (val == "bsp" ? @table_monitor.nnn.to_i / 10 : (@table_monitor.nnn || 0) * 10 + val)
                                 end)
      # cable_ready["table-monitor-stream"].inner_html(
      #   selector: "#number_field",
      #   html: @table_monitor.nnn.to_s
      # )
      # cable_ready.broadcast
    else
      session_key = :"nnn_#{table_monitor_id}"
      session[session_key] = val == "c" ? 0 : (session[session_key] || 0) * 10 + val
      cable_ready["table-monitor-stream"].inner_html(
        selector: "#number_field",
        html: session[session_key].to_s
      )
      cable_ready.broadcast
    end
  end

  def nnn_del
    Rails.logger.info "+++++++++++++++++>>> nnn_del <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    key(element.andand.dataset[:id], "c")
  end

  def nnn_bsp
    Rails.logger.info "+++++++++++++++++>>> nnn_del <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    key(element.andand.dataset[:id], "bsp")
  end

  def nnn_enter
    Rails.logger.info "+++++++++++++++++>>> nnn_enter <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    table_monitor_id = element.andand.dataset[:id]
    @table_monitor = TableMonitor.find(table_monitor_id)
    @table_monitor.suppress_broadcast = true
    @table_monitor.reset_timer!

    if TableMonitor::NNN == "db"
      @table_monitor.set_n_balls(@table_monitor.nnn, true)
    else
      session_key = :"nnn_#{table_monitor_id}"
      @table_monitor.set_n_balls(session[session_key].to_i, true)
    end
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def outside
    Rails.logger.info "+++++++++++++++++>>> outside <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    table_monitor_id = element.andand.dataset[:id]
    @table_monitor = TableMonitor.find(table_monitor_id)
    @table_monitor.suppress_broadcast = true
    @table_monitor.touch
    @table_monitor.assign_attributes(nnn: nil, panel_state: "pointer_mode", current_element: "pointer_mode")
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def key_pressed
    Rails.logger.info "+++++++++++++++++>>> key_pressed <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
  end

  def key_a
    Rails.logger.info "+++++++++++++++++>>> key_a <<<++++++++++++++++++++++++++++++++++++++"
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])

    # Removed: bk2_kombi_commit_if_active intercept. BK-Familie folgt der legacy
    # karambol-Routing-Pfad (terminate_current_inning → evaluate_result → AASM
    # set_over → Protokoll-Modal). BK-spezifische Logik (Nachstoß-Gate,
    # Phase-Switch, Negativ-Routing) ist als Guards in follow_up?, end_of_set?,
    # bk2_kombi_current_phase und score_engine eingehängt.

    @table_monitor.suppress_broadcast = true
    return if @table_monitor.locked_scoreboard

    # noinspection RubyResolve
    if @table_monitor.warmup_modal_should_be_open?
      # noinspection RubyResolve
      warmup_state_change("a") if @table_monitor.warmup? || @table_monitor.warmup_b?
    elsif @table_monitor.shootout_modal_should_be_open?
      @table_monitor.reset_timer!
      @table_monitor.switch_players
    elsif @table_monitor.playing?
      if @table_monitor.data["free_game_form"] == "pool" && @table_monitor.data["playera"].andand["discipline"] != "14.1 endlos"
        @table_monitor.add_n_balls(1, "playera")
      else
        current_role = @table_monitor.data["current_inning"]["active_player"]
        case current_role
        when "playera"
          @table_monitor.reset_timer!
          if @table_monitor.data["current_left_player"] == "playerb"
            terminate_current_inning_unless_stray(current_role)
          else
            #+++++++
            @table_monitor.add_n_balls((@table_monitor.discipline == "Eurokegel" ? 2 : 1))
          end
          @table_monitor.do_play
          # Lost-update-Guard: terminate_current_inning kann via AASM set_over ->
          # set_game_over den panel_state auf "protocol_final" gesetzt haben. Dieses
          # unbedingte "pointer_mode" wuerde das ueberschreiben -> beim folgenden save
          # rendert das Scoreboard das ALTE innings_list-Panel statt des ProtokollEditors
          # (selten: nur wenn der letzte Ball per A/B-Taste faellt). Bei set_over NICHT ueberschreiben.
          @table_monitor.assign_attributes(panel_state: "pointer_mode", current_element: "pointer_mode") unless @table_monitor.set_over?
        when "playerb"
          @table_monitor.reset_timer!
          if @table_monitor.data["current_left_player"] == "playerb"
            #+++++++
            @table_monitor.add_n_balls((@table_monitor.discipline == "Eurokegel" ? 2 : 1))
          else
            terminate_current_inning_unless_stray(current_role)
          end
          @table_monitor.do_play
          # Lost-update-Guard: terminate_current_inning kann via AASM set_over ->
          # set_game_over den panel_state auf "protocol_final" gesetzt haben. Dieses
          # unbedingte "pointer_mode" wuerde das ueberschreiben -> beim folgenden save
          # rendert das Scoreboard das ALTE innings_list-Panel statt des ProtokollEditors
          # (selten: nur wenn der letzte Ball per A/B-Taste faellt). Bei set_over NICHT ueberschreiben.
          @table_monitor.assign_attributes(panel_state: "pointer_mode", current_element: "pointer_mode") unless @table_monitor.set_over?
        else
          # type code here
        end
      end
    elsif (@table_monitor.set_over? && @table_monitor.player_controlled?) || @table_monitor.final_match_score? || @table_monitor.final_set_score?
      # FIX: Remove duplicate elsif block - evaluate_result handles everything
      # including calling report_result and finish_match! (inside lock)
      #
      # Solange das Protokoll-Modal offen steht, wird NUR ueber dessen eigenen
      # beschrifteten Button bestaetigt (GameProtocolReflex#confirm_result).
      # Der Feld-Klick war ein zweiter, unbeschrifteter Weg zum selben Ziel —
      # und weil er dieselbe Flaeche benutzt wie "Punkt", bestaetigte ein
      # nachlaufender Tastendruck das Protokoll selbsttaetig. Danach ist
      # can_undo? tot und der Zustand nicht mehr korrigierbar.
      # Die spaeteren Zustaende (final_set_score / final_match_score) behalten
      # den Feld-Klick als "weiter"-Geste — dort steht kein Modal mehr.
      unless @table_monitor.set_over? && @table_monitor.protocol_modal_should_be_open?
        @table_monitor.evaluate_result unless @table_monitor.discard_stray_after_auto_switch?
      end
      # @table_monitor.acknowledge_result!
      # @table_monitor.prepare_final_game_result
    end
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
    Rails.logger.info "key_a completed"
  end

  def key_b
    Rails.logger.info "+++++++++++++++++>>> key_b <<<++++++++++++++++++++++++++++++++++++++"
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])

    # Removed: bk2_kombi_commit_if_active intercept (siehe Kommentar in key_a).
    # BK-Familie folgt legacy karambol-Routing.

    @table_monitor.suppress_broadcast = true
    return if @table_monitor.locked_scoreboard

    # noinspection RubyResolve
    if @table_monitor.warmup_modal_should_be_open?
      # noinspection RubyResolve
      warmup_state_change("b") if @table_monitor.warmup? || @table_monitor.warmup_a?
    elsif @table_monitor.shootout_modal_should_be_open?
      @table_monitor.reset_timer!
      @table_monitor.switch_players
    elsif @table_monitor.playing?
      if @table_monitor.data["free_game_form"] == "pool" && @table_monitor.data["playera"].andand["discipline"] != "14.1 endlos"
        @table_monitor.add_n_balls(1, "playerb")
      else
        current_role = @table_monitor.data["current_inning"]["active_player"]
        case current_role
        when "playerb"
          @table_monitor.reset_timer!
          if @table_monitor.data["current_left_player"] == "playera"
            #+++++++
            @table_monitor.add_n_balls((@table_monitor.discipline == "Eurokegel" ? 2 : 1))
          else
            terminate_current_inning_unless_stray(current_role)
          end
          @table_monitor.do_play
          # Lost-update-Guard: terminate_current_inning kann via AASM set_over ->
          # set_game_over den panel_state auf "protocol_final" gesetzt haben. Dieses
          # unbedingte "pointer_mode" wuerde das ueberschreiben -> beim folgenden save
          # rendert das Scoreboard das ALTE innings_list-Panel statt des ProtokollEditors
          # (selten: nur wenn der letzte Ball per A/B-Taste faellt). Bei set_over NICHT ueberschreiben.
          @table_monitor.assign_attributes(panel_state: "pointer_mode", current_element: "pointer_mode") unless @table_monitor.set_over?
        when "playera"
          @table_monitor.reset_timer!
          if @table_monitor.data["current_left_player"] == "playerb"
            #+++++++
            @table_monitor.add_n_balls((@table_monitor.discipline == "Eurokegel" ? 2 : 1))
          else
            terminate_current_inning_unless_stray(current_role)
          end
          @table_monitor.do_play
          # Lost-update-Guard: terminate_current_inning kann via AASM set_over ->
          # set_game_over den panel_state auf "protocol_final" gesetzt haben. Dieses
          # unbedingte "pointer_mode" wuerde das ueberschreiben -> beim folgenden save
          # rendert das Scoreboard das ALTE innings_list-Panel statt des ProtokollEditors
          # (selten: nur wenn der letzte Ball per A/B-Taste faellt). Bei set_over NICHT ueberschreiben.
          @table_monitor.assign_attributes(panel_state: "pointer_mode", current_element: "pointer_mode") unless @table_monitor.set_over?
        else
          # type code here
        end
      end
    elsif (@table_monitor.set_over? && @table_monitor.player_controlled?) || @table_monitor.final_match_score? || @table_monitor.final_set_score?
      # FIX: Remove duplicate elsif block - evaluate_result handles everything
      # including calling report_result and finish_match! (inside lock)
      #
      # Solange das Protokoll-Modal offen steht, wird NUR ueber dessen eigenen
      # beschrifteten Button bestaetigt (GameProtocolReflex#confirm_result).
      # Der Feld-Klick war ein zweiter, unbeschrifteter Weg zum selben Ziel —
      # und weil er dieselbe Flaeche benutzt wie "Punkt", bestaetigte ein
      # nachlaufender Tastendruck das Protokoll selbsttaetig. Danach ist
      # can_undo? tot und der Zustand nicht mehr korrigierbar.
      # Die spaeteren Zustaende (final_set_score / final_match_score) behalten
      # den Feld-Klick als "weiter"-Geste — dort steht kein Modal mehr.
      unless @table_monitor.set_over? && @table_monitor.protocol_modal_should_be_open?
        @table_monitor.evaluate_result unless @table_monitor.discard_stray_after_auto_switch?
      end
      # @table_monitor.acknowledge_result!
      # @table_monitor.prepare_final_game_result
    end
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
    Rails.logger.info "key_b completed"
  end

  def key_c
    Rails.logger.info "+++++++++++++++++>>> key_c <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    # noinspection RubyResolve
    if @table_monitor.warmup_modal_should_be_open?
      # noinspection RubyResolve
      if @table_monitor.warmup_a? || @table_monitor.warmup_b?
        # void
      end
    elsif @table_monitor.set_over? || @table_monitor.final_match_score?
      @table_monitor.evaluate_result
      # @table_monitor.acknowledge_result!
      # @table_monitor.prepare_final_game_result
    elsif @table_monitor.final_set_score?
      @table_monitor.evaluate_result
    end
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def key_d
    Rails.logger.info "+++++++++++++++++>>> key_dc <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    # noinspection RubyResolve
    if @table_monitor.warmup_modal_should_be_open?
      # noinspection RubyResolve
      if @table_monitor.warmup? || @table_monitor.warmup_a? || @table_monitor.warmup_b?
        # start shootout
        @table_monitor.reset_timer!
        @table_monitor.finish_warmup!
      end
    elsif @table_monitor.shootout_modal_should_be_open?
      # start game
      # Phase 38.3-08 I6: initialize bk2_state on the keyboard (d key) shootout-confirm path.
      # No mode payload here — relies on previously-written bk2_options[first_set_mode]
      # OR the DEFAULT_FIRST_SET_MODE fallback in derive_first_set_mode (see T4).
      # Phase 38.4 I7: extended from bk2_kombi-only to all 5 BK-* disciplines.
      if bk_family?
        Bk2::AdvanceMatchState.initialize_bk2_state!(@table_monitor)
      end
      @table_monitor.reset_timer!
      @table_monitor.finish_shootout!
      @table_monitor.evaluate_result
      # @table_monitor.do_play
    elsif @table_monitor.playing?
      @table_monitor.terminate_current_inning if @table_monitor.end_of_set?
    elsif @table_monitor.set_over? || @table_monitor.final_match_score?
      @table_monitor.evaluate_result
      # @table_monitor.acknowledge_result!
      # @table_monitor.prepare_final_game_result
    elsif @table_monitor.final_set_score?
      @table_monitor.evaluate_result
      # @table_monitor.tournament_monitor.report_result(@table_monitor)
    end
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  # Nachstoss-Panel: beendet die Ausgleichsaufnahme ueber einen BESCHRIFTETEN
  # Button statt ueber eine Klickflaeche, deren Bedeutung sich beim automatischen
  # Spielerwechsel geaendert hat (siehe TableMonitor#follow_up_lock?).
  # Nur hierueber wird im Nachstoss gewertet; das Feld des Anstoss-Spielers
  # traegt in diesem Zustand keine Action mehr.
  def finish_follow_up
    Rails.logger.info "+++++++++++++++++>>> finish_follow_up <<<++++++++++++++++++++++++++++++++++++++"
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    return if @table_monitor.locked_scoreboard
    # Der Button existiert nur im Nachstoss — ein Event aus einem anderen
    # Zustand ist veraltet und wird verworfen.
    return unless @table_monitor.follow_up_lock?

    current_role = @table_monitor.data["current_inning"]["active_player"]
    @table_monitor.reset_timer!
    terminate_current_inning_unless_stray(current_role)
    @table_monitor.assign_attributes(panel_state: "pointer_mode", current_element: "pointer_mode") unless @table_monitor.set_over?
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
    Rails.logger.info "finish_follow_up completed"
  end

  def undo
    Rails.logger.info "+++++++++++++++++>>> undo <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    @table_monitor.panel_state = "inputs"
    @table_monitor.undo_last_input
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def redo
    Rails.logger.info "+++++++++++++++++>>> redo <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    @table_monitor.panel_state = "inputs"
    @table_monitor.redo
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def minus_n
    n = element.andand.dataset[:n].to_i
    Rails.logger.info "+++++++++++++++++>>> #{"minus_#{n}"} <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing

    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    return if @table_monitor.locked_scoreboard
    return unless @table_monitor.playing?

    @table_monitor.panel_state = "inputs"
    @table_monitor.current_element = "minus_#{n}"
    @table_monitor.reset_timer!
    @table_monitor.add_n_balls(-n)
    @table_monitor.suppress_broadcast = false
    @table_monitor.save! # Use save! to ensure commit
    Rails.logger.info "minus_#{n} completed successfully" if DEBUG
  rescue StandardError => e
    Rails.logger.error("[minus_#{n}] ERROR: #{e}")
    Rails.logger.error("Backtrace: #{e.backtrace.first(5).join("\n")}")
    raise e
  end

  def switch_players_and_start_game
    Rails.logger.info "+++++++++++++++++>>> switch_players <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    # Einmaliger Übergang match_shootout -> playing: ein zweiter Druck (träger Raspi,
    # Doppelzustellung) darf nichts mehr ändern. Unter der Zeilensperre frisch gelesen,
    # damit auch zwei gleichzeitig zugestellte Events nacheinander laufen; alle Änderungen
    # (auch die sofort gespeicherten Rollen aus switch_players) in EINER Transaktion.
    # Befund bc-wedel 2026-12-06, TM 50000021: der zweite Druck tauschte die Spieler zurück.
    @table_monitor.with_lock do
      unless @table_monitor.match_shootout?
        Rails.logger.info "[switch_players_and_start_game] TM[#{@table_monitor.id}] ⊘ kein Ausstoßen mehr (#{@table_monitor.state}) – Doppeldruck ignoriert"
        next
      end
      # Phase 38.3-05 D-18: if this TableMonitor is BK2-Kombi and the shootout button
      # carried a bk2_first_set_mode, persist it into bk2_options before transitioning.
      # Phase 38.4 I7: bk2_first_set_mode payload is bk2_kombi-only; bk_family? guard
      # ensures init runs for all 5 BK-* disciplines.
      if @table_monitor.data["free_game_form"] == "bk2_kombi"
        bk2_mode = element.andand.dataset[:bk2_first_set_mode].to_s
        if %w[direkter_zweikampf serienspiel].include?(bk2_mode)
          @table_monitor.data["bk2_options"] ||= {}
          @table_monitor.data["bk2_options"]["first_set_mode"] = bk2_mode
          # Quick 260501-wfv: clear stale bk2_state seeded earlier in GameSetup so the
          # subsequent initialize_bk2_state! call (line 375) actually re-seeds with the
          # operator-picked first_set_mode. Safe at shootout transition — no play yet,
          # only initial values (sets_won 0:0, all set_scores zero) would be lost.
          @table_monitor.data.delete("bk2_state")
        end
      end
      @table_monitor.suppress_broadcast = true
      # Phase 38.3-08 I6: initialize bk2_state from the just-written bk2_options BEFORE
      # the AASM transition to playing. Without this, the playing-state scoreboard renders
      # the GAP-05 "Spiel nicht initialisiert" fallback banner. Idempotent — safe no-op if
      # bk2_state is already populated.
      # Phase 38.4 I7: extended from bk2_kombi-only to all 5 BK-* disciplines.
      if bk_family?
        Bk2::AdvanceMatchState.initialize_bk2_state!(@table_monitor)
      end
      # @table_monitor.panel_state = 'input
      @table_monitor.switch_players
      @table_monitor.reset_timer!
      # noinspection RubyResolve
      @table_monitor.finish_shootout!
      @table_monitor.panel_state = "pointer_mode"
      @table_monitor.do_play
      @table_monitor.suppress_broadcast = false
      @table_monitor.save!
      # morph dom_id(@table_monitor), render(@table_monitor)
    end
  end

  def start_game
    Rails.logger.info "+++++++++++++++++>>> start_game <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    # Einmaliger Übergang match_shootout -> playing: ein zweiter Druck (träger Raspi,
    # Doppelzustellung) darf nichts mehr ändern. Unter der Zeilensperre frisch gelesen,
    # damit auch zwei gleichzeitig zugestellte Events nacheinander laufen; alle Änderungen
    # (auch die sofort gespeicherten Rollen aus switch_players) in EINER Transaktion.
    # Befund bc-wedel 2026-12-06, TM 50000021: der zweite Druck tauschte die Spieler zurück.
    @table_monitor.with_lock do
      unless @table_monitor.match_shootout?
        Rails.logger.info "[start_game] TM[#{@table_monitor.id}] ⊘ kein Ausstoßen mehr (#{@table_monitor.state}) – Doppeldruck ignoriert"
        next
      end
      # Phase 38.3-05 D-18: if this TableMonitor is BK2-Kombi and the shootout button
      # carried a bk2_first_set_mode, persist it into bk2_options before transitioning.
      # Phase 38.4 I7: bk2_first_set_mode payload is bk2_kombi-only; bk_family? guard
      # ensures init runs for all 5 BK-* disciplines.
      if @table_monitor.data["free_game_form"] == "bk2_kombi"
        bk2_mode = element.andand.dataset[:bk2_first_set_mode].to_s
        if %w[direkter_zweikampf serienspiel].include?(bk2_mode)
          @table_monitor.data["bk2_options"] ||= {}
          @table_monitor.data["bk2_options"]["first_set_mode"] = bk2_mode
          # Quick 260501-wfv: clear stale bk2_state seeded earlier in GameSetup so the
          # subsequent initialize_bk2_state! call (line 411) actually re-seeds with the
          # operator-picked first_set_mode. Safe at shootout transition — no play yet,
          # only initial values (sets_won 0:0, all set_scores zero) would be lost.
          @table_monitor.data.delete("bk2_state")
        end
      end
      @table_monitor.suppress_broadcast = true
      # Phase 38.3-08 I6: initialize bk2_state from the just-written bk2_options BEFORE
      # the AASM transition to playing. Without this, the playing-state scoreboard renders
      # the GAP-05 "Spiel nicht initialisiert" fallback banner. Idempotent — safe no-op if
      # bk2_state is already populated.
      # Phase 38.4 I7: extended from bk2_kombi-only to all 5 BK-* disciplines.
      if bk_family?
        Bk2::AdvanceMatchState.initialize_bk2_state!(@table_monitor)
      end
      @table_monitor.reset_timer!
      # noinspection RubyResolve
      @table_monitor.finish_shootout!
      @table_monitor.panel_state = "pointer_mode"
      @table_monitor.do_play
      @table_monitor.suppress_broadcast = false
      @table_monitor.save!
      # morph dom_id(@table_monitor), render(@table_monitor)
    end
  end

  def home
    Rails.logger.info "+++++++++++++++++>>> home <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def add_n
    n = element.andand.dataset[:n].to_i
    Rails.logger.info "+++++++++++++++++>>> #{"add_#{n}"} <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing

    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    # Wie key_a/key_b: ausserhalb des Spiels keine Eingabe, und ein Nachlaeufer eines Klick-Bursts
    # nach dem automatischen Wechsel zaehlt nicht beim Gegner (TM 50000006, 2026-10-13: +10 nach
    # dem Ziel landete beim anderen Spieler).
    return if @table_monitor.locked_scoreboard
    return unless @table_monitor.playing?
    return @table_monitor.save! if @table_monitor.discard_stray_after_auto_switch? # gleitende Frist sichern

    @table_monitor.panel_state = "inputs"
    @table_monitor.current_element = "add_#{n}"
    @table_monitor.reset_timer!
    @table_monitor.add_n_balls(n)
    @table_monitor.do_play
    @table_monitor.suppress_broadcast = false
    @table_monitor.save! # Use save! to ensure commit before broadcasts
    Rails.logger.info "add_#{n} completed successfully" if DEBUG
  rescue StandardError => e
    Rails.logger.error("[add_#{n}] ERROR: #{e}")
    Rails.logger.error("Backtrace: #{e.backtrace.first(5).join("\n")}")
    raise e
  end

  def set_balls
    Rails.logger.info "+++++++++++++++++>>> set_balls <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.panel_state = "inputs"
    @table_monitor.reset_timer!
    @table_monitor.set_n_balls(element.andand.value.to_i)
    @table_monitor.save
  end

  def numbers
    Rails.logger.info "+++++++++++++++++>>> numbers <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.reset_timer!
    @table_monitor.numbers
  end

  def foul
    Rails.logger.info "+++++++++++++++++>>> foul <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow foul modal for snooker games
    unless @table_monitor.data["free_game_form"] == "snooker"
      Rails.logger.warn "🚫 Foul modal only available for snooker games (current: #{@table_monitor.data["free_game_form"]})"
      return
    end
    
    @table_monitor.reset_timer!
    @table_monitor.panel_state = "foul"
    @table_monitor.data["foul"] ||= { "ball_value" => 4, "points" => 4, "free_ball" => false, "miss" => false, "reds_to_remove" => 0 }
    @table_monitor.save
  end

  def foul_select_ball
    Rails.logger.info "+++++++++++++++++>>> foul_select_ball <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow for snooker games
    return unless @table_monitor.data["free_game_form"] == "snooker"
    
    ball_value = element.andand.dataset[:ball].to_i
    @table_monitor.data["foul"] ||= {}
    @table_monitor.data["foul"]["ball_value"] = ball_value
    
    # Calculate foul points based on ball value
    # Red(1), Yellow(2), Green(3), Brown(4) = 4 points minimum
    # Blue(5) = 5 points, Pink(6) = 6 points, Black(7) = 7 points
    foul_points = case ball_value
                  when 1, 2, 3, 4 then 4
                  when 5 then 5
                  when 6 then 6
                  when 7 then 7
                  else 4
                  end
    @table_monitor.data["foul"]["points"] = foul_points
    @table_monitor.save
  end

  def foul_toggle_free_ball
    Rails.logger.info "+++++++++++++++++>>> foul_toggle_free_ball <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow for snooker games
    return unless @table_monitor.data["free_game_form"] == "snooker"
    
    @table_monitor.data["foul"] ||= {}
    @table_monitor.data["foul"]["free_ball"] = !@table_monitor.data["foul"]["free_ball"]
    @table_monitor.save
  end

  def foul_toggle_miss
    Rails.logger.info "+++++++++++++++++>>> foul_toggle_miss <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow for snooker games
    return unless @table_monitor.data["free_game_form"] == "snooker"
    
    @table_monitor.data["foul"] ||= {}
    @table_monitor.data["foul"]["miss"] = !@table_monitor.data["foul"]["miss"]
    @table_monitor.save
  end

  def foul_increase_reds
    Rails.logger.info "+++++++++++++++++>>> foul_increase_reds <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow for snooker games
    return unless @table_monitor.data["free_game_form"] == "snooker"
    
    @table_monitor.data["foul"] ||= {}
    current_reds = @table_monitor.data["foul"]["reds_to_remove"].to_i
    @table_monitor.data["foul"]["reds_to_remove"] = [current_reds + 1, 15].min
    @table_monitor.save
  end

  def foul_decrease_reds
    Rails.logger.info "+++++++++++++++++>>> foul_decrease_reds <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow for snooker games
    return unless @table_monitor.data["free_game_form"] == "snooker"
    
    @table_monitor.data["foul"] ||= {}
    current_reds = @table_monitor.data["foul"]["reds_to_remove"].to_i
    @table_monitor.data["foul"]["reds_to_remove"] = [current_reds - 1, 0].max
    @table_monitor.save
  end

  def foul_cancel
    Rails.logger.info "+++++++++++++++++>>> foul_cancel <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow for snooker games
    return unless @table_monitor.data["free_game_form"] == "snooker"
    
    @table_monitor.panel_state = "pointer_mode"
    @table_monitor.data.delete("foul")
    @table_monitor.save
  end

  def concede_snooker_frame
    Rails.logger.info "+++++++++++++++++>>> concede_snooker_frame <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow for snooker games
    unless @table_monitor.data["free_game_form"] == "snooker"
      Rails.logger.warn "🚫 Concede only available for snooker games (current: #{@table_monitor.data["free_game_form"]})"
      return
    end
    
    # Get current active player
    active_player = @table_monitor.data["current_inning"]["active_player"]
    opponent_player = active_player == "playera" ? "playerb" : "playera"
    
    Rails.logger.info "[concede_snooker_frame] Player #{active_player} concedes frame"
    Rails.logger.info "[concede_snooker_frame] Current state: #{@table_monitor.state}"
    Rails.logger.info "[concede_snooker_frame] Player A points: #{Array(@table_monitor.data["playera"]["innings_redo_list"]).sum}"
    Rails.logger.info "[concede_snooker_frame] Player B points: #{Array(@table_monitor.data["playerb"]["innings_redo_list"]).sum}"
    
    # IMPORTANT: Do NOT terminate_current_inning here!
    # evaluate_result -> save_result needs the innings_redo_list intact to count points
    # The frame will be properly closed by evaluate_result -> switch_to_next_set
    
    # Mark frame as complete (current player concedes = opponent wins based on points)
    @table_monitor.data["snooker_frame_complete"] = true
    @table_monitor.data_will_change!
    @table_monitor.save!
    
    Rails.logger.info "[concede_snooker_frame] Frame marked complete, calling evaluate_result"
    @table_monitor.evaluate_result
    Rails.logger.info "[concede_snooker_frame] After evaluate_result - state: #{@table_monitor.state}, Sets1: #{@table_monitor.data["ba_results"]&.dig("Sets1")}, Sets2: #{@table_monitor.data["ba_results"]&.dig("Sets2")}"
  end

  def foul_submit
    Rails.logger.info "+++++++++++++++++>>> foul_submit <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    
    # Only allow foul submission for snooker games
    unless @table_monitor.data["free_game_form"] == "snooker"
      Rails.logger.warn "🚫 Foul submit only available for snooker games (current: #{@table_monitor.data["free_game_form"]})"
      return
    end
    
    @table_monitor.suppress_broadcast = true
    
    foul_data = @table_monitor.data["foul"] || {}
    ball_value = foul_data["ball_value"] || foul_data["ball"] || 4  # Fallback for old format
    foul_points = foul_data["points"].to_i
    free_ball = foul_data["free_ball"] || false
    miss = foul_data["miss"] || false
    reds_to_remove = foul_data["reds_to_remove"].to_i
    
    # Get active and opponent players
    # active_player = the one who made the foul (currently active)
    # opponent_player = the one who gets the points (NOT currently active)
    active_player = @table_monitor.data["current_inning"]["active_player"]
    opponent_player = active_player == "playera" ? "playerb" : "playera"
    
    # Mark data as changed
    @table_monitor.data_will_change!
    
    # Create foul info hash (used for both last_foul and pending_foul)
    foul_info = {
      "ball_value" => ball_value,
      "points" => foul_points,
      "free_ball" => free_ball,
      "miss" => miss,
      "reds_removed" => reds_to_remove,
      "fouling_player" => active_player,  # Who made the foul
      "receiving_player" => opponent_player  # Who gets the points
    }
    
    # Store foul information for scoreboard display
    @table_monitor.data["last_foul"] = foul_info
    
    # Set free ball status if free ball was selected
    if free_ball
      @table_monitor.data["snooker_state"] ||= {}
      @table_monitor.data["snooker_state"]["free_ball_active"] = true
    end
    
    # Update reds remaining if reds were removed
    if reds_to_remove > 0
      initial_reds = @table_monitor.initial_red_balls
      @table_monitor.data["snooker_state"] ||= { "reds_remaining" => initial_reds }
      current_reds = @table_monitor.data["snooker_state"]["reds_remaining"].to_i
      @table_monitor.data["snooker_state"]["reds_remaining"] = [current_reds - reds_to_remove, 0].max
    end
    
    # STEP 1: Terminate the fouling player's break
    # Store foul info with the fouling player
    if @table_monitor.data["free_game_form"] == "snooker"
      # Initialize fouling player's lists if needed
      @table_monitor.init_lists(active_player)
      
      # Ensure break_balls_redo_list exists
      @table_monitor.data[active_player]["break_balls_redo_list"] ||= []
      if @table_monitor.data[active_player]["break_balls_redo_list"].empty?
        @table_monitor.data[active_player]["break_balls_redo_list"] = [[]]
      end
      @table_monitor.data[active_player]["break_balls_redo_list"][-1] = [] # Clear break balls
      
      # Ensure innings_redo_list exists and reset break points to 0
      @table_monitor.data[active_player]["innings_redo_list"] ||= []
      if @table_monitor.data[active_player]["innings_redo_list"].empty?
        @table_monitor.data[active_player]["innings_redo_list"] = [0]
      end
      @table_monitor.data[active_player]["innings_redo_list"][-1] = 0
      
      # Terminate the foul break (stores in protocol with foul info)
      @table_monitor.terminate_current_inning(active_player)
    end
    
    # STEP 2: Add foul points to opponent WITHOUT terminating their inning
    # Switch to opponent player
    @table_monitor.data["current_inning"]["active_player"] = opponent_player
    
    # Initialize opponent's break if needed
    @table_monitor.init_lists(opponent_player)
    
    # Ensure innings_redo_list exists and has at least one element
    @table_monitor.data[opponent_player]["innings_redo_list"] ||= []
    if @table_monitor.data[opponent_player]["innings_redo_list"].empty?
      @table_monitor.data[opponent_player]["innings_redo_list"] = [0]
    end
    
    # Add foul points to opponent's CURRENT break (not terminated yet!)
    current_break = @table_monitor.data[opponent_player]["innings_redo_list"][-1].to_i
    @table_monitor.data[opponent_player]["innings_redo_list"][-1] = current_break + foul_points
    
    # Store foul info temporarily for opponent's break (will be saved when they terminate)
    @table_monitor.data[opponent_player]["pending_foul"] = foul_info
    
    # Recompute opponent's result
    @table_monitor.recompute_result(opponent_player)
    
    # Close modal - set panel_state BEFORE deleting foul data
    @table_monitor.panel_state = "pointer_mode"
    @table_monitor.current_element = "pointer_mode"
    @table_monitor.data.delete("foul")
    
    @table_monitor.do_play
    @table_monitor.reset_timer!
    @table_monitor.suppress_broadcast = false
    @table_monitor.save!
  end

  def up
    Rails.logger.info "+++++++++++++++++>>> up <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    t_no = @table_monitor.internal_name.match(/table(\d+)/).andand[1].to_i
    switch_to = @table_monitor.tournament_monitor.table_monitors.map do |tm|
      tm.internal_name.match(/table(\d+)/).andand[1].to_i
    end.sort
    ix = switch_to.index(t_no)
    ix2 = ix + switch_to.length
    switch_to += switch_to
    new_t_no = switch_to[ix2 - 1]
    tm1 = @table_monitor
    tm2 = @table_monitor.tournament_monitor.table_monitors.where(name: "table#{new_t_no}").first
    game1 = tm1.game
    Rails.logger.info ";;; game1.id=#{game1.andand.id}, tm1: #{JSON.pretty_generate(tm1.attributes)}"
    game2 = tm2.game
    Rails.logger.info ";;; game2.id=#{game2.andand.id}, tm2: #{JSON.pretty_generate(tm2.attributes)}"
    tm1_data = tm1.data.dup
    tm2_data = tm2.data.dup
    tm1.assign_attributes(game_id: game2.id, data: tm2_data)
    tm2.assign_attributes(game_id: game1.id, data: tm1_data)
    tm1.save
    tm2.save
    @table_monitor.reload
  rescue StandardError => e
    Rails.logger.info ";;; ERROR: up #{e} #{e.backtrace.to_a.join("\n")}"
  end

  def down
    Rails.logger.info "+++++++++++++++++>>> down <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    t_no = @table_monitor.internal_name.match(/table(\d+)/).andand[1].to_i
    switch_to = @table_monitor.tournament_monitor.table_monitors.map do |tm|
      tm.internal_name.match(/table(\d+)/).andand[1].to_i
    end.sort
    ix = switch_to.index(t_no)
    switch_to += switch_to
    new_t_no = switch_to[ix + 1]
    tm1 = @table_monitor
    tm2 = @table_monitor.tournament_monitor.table_monitors.where(name: "table#{new_t_no}").first
    game1 = tm1.game
    Rails.logger.info ";;; game1.id=#{game1.andand.id}, tm1: #{JSON.pretty_generate(tm1.attributes)}"
    game2 = tm2.game
    Rails.logger.info ";;; game2.id=#{game2.andand.id}, tm2: #{JSON.pretty_generate(tm2.attributes)}"
    tm1_data = tm1.data.dup
    tm2_data = tm2.data.dup
    tm1.assign_attributes(game_id: game2.id, data: tm2_data)
    tm2.assign_attributes(game_id: game1.id, data: tm1_data)
    tm1.save
    tm2.save
    @table_monitor.reload
  rescue StandardError => e
    Rails.logger.info ";;; down ERROR:  #{e} #{e.backtrace.to_a.join("\n")}"
  end

  def next_step
    Rails.logger.info "+++++++++++++++++>>> next_step <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    Rails.logger.info "next_step from connection #{connection.connection_identifier}"
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])

    # Removed: bk2_kombi_commit_if_active intercept (siehe Kommentar in key_a).
    # BK-Familie folgt legacy karambol-Routing.

    @table_monitor.reset_timer!
    @table_monitor.terminate_current_inning
  end

  def admin_ack_result
    Rails.logger.info "+++++++++++++++++>>> admin_ack_result <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    from_admin = element.andand.dataset[:from_admin]
    return if @table_monitor.locked_scoreboard && !from_admin

    @table_monitor.admin_ack_result
  end

  def force_next_state
    Rails.logger.info "+++++++++++++++++>>> force_next_state <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing # true
    from_admin = element.andand.dataset[:from_admin]
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    return if @table_monitor.locked_scoreboard && !from_admin
    @table_monitor.suppress_broadcast = true
    @table_monitor.force_next_state
    @table_monitor.suppress_broadcast = false
    @table_monitor.save!
  end

  # Phase 38.8 — Operator-gate button reflex for TRAINING mode. Fires AASM
  # event :start_rematch (added in Plan 38.8-02) which transitions
  # :final_match_score -> :playing and runs revert_players + do_play as
  # after-callbacks (replacing the deleted auto-rematch block from
  # ResultRecorder, Plan 38.8-03).
  #
  # Bound from _scoreboard.html.erb final_match_score branch (training arm).
  # AASM `from: :final_match_score` guard rejects any out-of-state invocation.
  def start_rematch
    Rails.logger.info "+++++++++++++++++>>> start_rematch <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    from_admin = element.andand.dataset[:from_admin]
    return if @table_monitor.locked_scoreboard && !from_admin

    @table_monitor.suppress_broadcast = true
    @table_monitor.start_rematch! if @table_monitor.may_start_rematch?
    @table_monitor.suppress_broadcast = false
    @table_monitor.save!
  end

  # Phase 38.8 — Operator-gate button reflex for TOURNAMENT mode. Fires AASM
  # event :close_match which transitions :final_match_score -> :ready_for_new_match
  # AND runs the deferred round-progression cascade via the after-callback
  # advance_tournament_round_if_present (added in Plan 38.8-04).
  #
  # Bound from _scoreboard.html.erb final_match_score branch (tournament arm).
  # In training mode (tournament_monitor blank) advance_tournament_round_if_present
  # is a no-op; the TM still cleanly transitions to :ready_for_new_match.
  def close_match
    Rails.logger.info "+++++++++++++++++>>> close_match <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    from_admin = element.andand.dataset[:from_admin]
    return if @table_monitor.locked_scoreboard && !from_admin

    @table_monitor.suppress_broadcast = true
    @table_monitor.close_match! if @table_monitor.may_close_match?
    @table_monitor.suppress_broadcast = false
    @table_monitor.save!
  end

  def stop
    Rails.logger.info "+++++++++++++++++>>> stop <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.reset_timer!
    @table_monitor.save
  end

  def warm_up_finished
    Rails.logger.info "+++++++++++++++++>>> warm_up_finished <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    @table_monitor.reset_timer!
    # noinspection RubyResolve
    @table_monitor.finish_warmup!
    @table_monitor.suppress_broadcast = false
    @table_monitor.save!
  end

  def play_warm_up_a
    Rails.logger.info "+++++++++++++++++>>> play_warm_up_a <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    warmup_state_change("a")
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def play_warm_up_b
    Rails.logger.info "+++++++++++++++++>>> play_warm_up_b <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    warmup_state_change("b")
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def balls_left
    Rails.logger.info "+++++++++++++++++>>> balls_left <<<------------------------------------------" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    n_balls_left = element.andand.dataset[:ball_no].to_i
    @table_monitor.balls_left(n_balls_left)
    @table_monitor.do_play
    # Lost-update-Guard (siehe key_a/key_b): foul/balls_left koennen das Set beenden
    # (AASM set_over -> set_game_over: panel_state="protocol_final"). Bei set_over das
    # unbedingte "pointer_mode" NICHT setzen, sonst erscheint das alte innings_list-Panel.
    @table_monitor.assign_attributes(panel_state: "pointer_mode", current_element: "pointer_mode") unless @table_monitor.set_over?
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def foul_two
    Rails.logger.info "+++++++++++++++++>>> foul_two <<<------------------------------------------" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    @table_monitor.foul_two
    @table_monitor.do_play
    # Lost-update-Guard (siehe key_a/key_b): foul/balls_left koennen das Set beenden
    # (AASM set_over -> set_game_over: panel_state="protocol_final"). Bei set_over das
    # unbedingte "pointer_mode" NICHT setzen, sonst erscheint das alte innings_list-Panel.
    @table_monitor.assign_attributes(panel_state: "pointer_mode", current_element: "pointer_mode") unless @table_monitor.set_over?
    @table_monitor.suppress_broadcast = false
    @table_monitor.save!
  end

  def foul_one
    Rails.logger.info "+++++++++++++++++>>> foul_one <<<------------------------------------------" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    @table_monitor.foul_one
    @table_monitor.do_play
    # Lost-update-Guard (siehe key_a/key_b): foul/balls_left koennen das Set beenden
    # (AASM set_over -> set_game_over: panel_state="protocol_final"). Bei set_over das
    # unbedingte "pointer_mode" NICHT setzen, sonst erscheint das alte innings_list-Panel.
    @table_monitor.assign_attributes(panel_state: "pointer_mode", current_element: "pointer_mode") unless @table_monitor.set_over?
    @table_monitor.suppress_broadcast = false
    @table_monitor.save!
  end

  def play
    Rails.logger.info "+++++++++++++++++>>> play <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    @table_monitor.panel_state = "timer"
    @table_monitor.current_element = "play"
    @table_monitor.do_play
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  end

  def pause
    Rails.logger.info "+++++++++++++++++>>> pause <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.assign_attributes(timer_halt_at: Time.now)
    @table_monitor.save
  end

  def timeout
    Rails.logger.info "+++++++++++++++++>>> timeout <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
    morph :nothing
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    # noinspection RubyResolve
    if @table_monitor.playing?
      @table_monitor.suppress_broadcast = true
      data = @table_monitor.data
      current_role = data["current_inning"]["active_player"]
      if data["timeout"].to_i.positive? && data[current_role]["tc"].to_i.positive?
        data[current_role]["tc"] = data[current_role]["tc"].to_i - 1
        units = /min$/.match?(@table_monitor.active_timer) ? "minutes" : "seconds"
        delta = if @table_monitor.tournament_monitor.present?
                  @table_monitor.tournament_monitor.tournament.send(@table_monitor.active_timer.to_sym).send(units.to_sym)
                else
                  (data["timeout"].to_i.positive? ? data["timeout"].to_i.seconds : 5.minutes)
                end
        @table_monitor.assign_attributes(
          timer_halt_at: nil,
          timer_finish_at: @table_monitor.timer_finish_at + delta,
          data: data
        )
      end
      @table_monitor.suppress_broadcast = false
      @table_monitor.save
    end
  rescue StandardError => e
    Rails.logger.info("[add_one] ERROR: #{e} #{e.backtrace.to_a.join("\n")}")
  end

  private

  def warmup_state_change(player)
    if DEBUG
      Rails.logger.info "+++++++++++++++++>>> #{"warmup_state_change(#{player})"} <<<++++++++++++++++++++++++++++++++++++++"
    end
    # morph :nothing
    other_player = player == "a" ? "b" : "a"
    @table_monitor = TableMonitor.find(element.andand.dataset[:id])
    @table_monitor.suppress_broadcast = true
    active_timer = if @table_monitor.send(:"player_#{player}_on_table_before")
                     "time_out_warm_up_follow_up_min"
                   else
                     "time_out_warm_up_first_min"
                   end
    # noinspection RubyResolve
    if @table_monitor.warmup? || @table_monitor.send(:"warmup_#{player}?") || @table_monitor.send(:"warmup_#{other_player}?")
      @table_monitor.send(:"warmup_#{player}!")
      units = "minutes" # active_timer =~ /min$/ ? "minutes" : "seconds"
      start_at = Time.now
      delta = @table_monitor.warmup_minutes(player).send(units.to_sym)
      finish_at = Time.now + delta
      if @table_monitor.timer_halt_at.present?
        extend = Time.now - @table_monitor.timer_halt_at
        start_at += extend
        finish_at += extend
      end
      @table_monitor.update(
        active_timer: active_timer,
        timer_halt_at: nil,
        timer_start_at: start_at,
        timer_finish_at: finish_at
      )
      @table_monitor.update_every_n_seconds(1)
    else
      Time.now
    end
    @table_monitor.suppress_broadcast = false
    @table_monitor.save
  rescue StandardError => e
    Rails.logger.info("[add_one] ERROR: #{e} #{e.backtrace.to_a.join("\n")}")
    raise StandardError unless Rails.env == "production"
  end

  def submit
    Rails.logger.info "+++++++++++++++++>>> submit <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def discipline
    Rails.logger.info "+++++++++++++++++>>> discipline <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def innings
    Rails.logger.info "+++++++++++++++++>>> innings <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def balls_goal
    Rails.logger.info "+++++++++++++++++>>> balls_goal <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def player_a_name
    Rails.logger.info "+++++++++++++++++>>> player_a_name <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def discipline_a
    Rails.logger.info "+++++++++++++++++>>> discipline_a <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def balls_goal_a
    Rails.logger.info "+++++++++++++++++>>> balls_goal_a <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def player_b_name
    Rails.logger.info "+++++++++++++++++>>> player_b_name <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def discipline_b
    Rails.logger.info "+++++++++++++++++>>> discipline_b <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  def balls_goal_b
    Rails.logger.info "+++++++++++++++++>>> balls_goal_b <<<++++++++++++++++++++++++++++++++++++++" if DEBUG
  end

  # Phase 38.4 I7 D-10/D-11: True wenn die aktuelle TableMonitor-Disziplin zur BK-Familie gehört.
  # Deckt alle 5 BK-* free_game_form-Werte ab (bk2_kombi, bk50, bk100, bk_2, bk_2plus).
  # Verwendet als Dispatcher-Guard in start_game, switch_players_and_start_game, key_d,
  # und bk2_kombi_commit_if_active.
  def bk_family?
    Discipline::BK2_FREE_GAME_FORMS.include?(@table_monitor.data["free_game_form"])
  end

  # Nachstoss-Race-Guard (siehe TableMonitor::AUTO_SWITCH_GRACE).
  # Beendet die laufende Aufnahme — ausser das Event ist ein Nachlaeufer, der
  # unmittelbar auf den automatischen Spielerwechsel folgt. Ein Event, das als
  # "Punkt fuer den Anstoss-Spieler" abgeschickt wurde, darf nach dem Wechsel
  # nicht stillschweigend als "Aufnahme des Nachstoss-Spielers beenden"
  # ausgefuehrt werden — sonst faellt der Ausgleichsstoss lautlos aus.
  def terminate_current_inning_unless_stray(current_role)
    return if @table_monitor.discard_stray_after_auto_switch?

    @table_monitor.data[current_role]["fouls_1"] = 0
    @table_monitor.terminate_current_inning
  end

end
