# frozen_string_literal: true

# Whenever schedule configuration
# Learn more: https://github.com/javan/whenever
#
# Deploy with: whenever --update-crontab
# Clear with: whenever --clear-crontab
# View cron: crontab -l

# Capistrano passes variables via the `--set` option (see config/deploy.rb).
# We provide fallback defaults for local execution without Capistrano.
@environment  ||= ENV.fetch("RAILS_ENV", "production")
@path         ||= "/var/www/carambus_api/current"
@scenarioname ||= "carambus_api"
# Plan 21-11 (Cleanup): @location_id-Default entfernt — wurde nur von der
# carambus:retrieve_updates-Cron-Line genutzt, die jetzt auch ohne Arg läuft
# (Task signature `task retrieve_updates: :environment do` akzeptiert keine
# Rake-Args; Region kommt aus Carambus.config.context).

# Plan 21-08 (Region-Generalisierung): aktive Regionen für Phase-21-Cluster-Cron-Jobs.
# ENV-driven Operations-Konfig (D-21-08-A/B); Default = NBV → kein Verhaltens-Change
# bei Deploy ohne neuen Setup. Hebt D-21-06-D (NBV-Pilot) auf.
# Setzen via systemd Environment="ACTIVE_SCRAPE_REGIONS=NBV,BBBV,BVBW" oder ENV-Var.
# Whitespace + Case werden normalisiert.
@active_scrape_regions ||= ENV.fetch("ACTIVE_SCRAPE_REGIONS", "NBV")
                              .split(",")
                              .map { |r| r.strip.upcase }
                              .reject(&:empty?)
                              .freeze

set :output, "log/cron.log"
set :environment, @environment
set :path, @path

# Use absolute paths for commands with proper rbenv
job_type :rake, "cd :path && RAILS_ENV=:environment /var/www/.rbenv/shims/bundle exec rake :task :output"
job_type :runner,
         "cd :path && RAILS_ENV=:environment /var/www/.rbenv/shims/bundle exec rails runner -e :environment ':task' :output"
# Shell-Skripte ohne Rails-Boot (Backup: muss auch laufen, wenn die App nicht startet)
job_type :bash, "cd :path && /bin/bash :task :output"

# ============================================================================
# REGIONSDUMPS (Plan 18-02)
# ============================================================================
# Jede Nacht je Region ein gefilterter, bereinigter Dump fuer die Erstbefuellung
# eines Vereinsservers (docs/administrators/region-dumps). Vor den Scraping-Jobs
# ab 2:00; lokal gemessen ~5 min fuer alle 17 Regionen.
every 1.day, at: "1:00 am", roles: [:api] do
  rake "region_dump:build[all]"
end

# ============================================================================
# INTERNATIONAL CONTENT SCRAPING
# ============================================================================

# Daily YouTube scraping + auto-tagging + processing
# Runs at 2:00 AM every day
# - Scrapes all 19 YouTube channels (last 3 days)
# - Auto-tags videos (players, content type, quality)
# - Discovers tournaments
# - Translates titles (if configured)
every 1.day, at: "2:00 am", roles: [:api] do
  rake "international:daily_scrape"
end

# Daily UMB tournament data scraping & maintenance
# Runs at 3:00 AM every day
# - Scrapes future tournaments
# - Finds new tournament IDs
# - Auto-fixes missing organizers (ensures all have UMB as organizer)
# - Updates recent tournaments with results
every 1.day, at: "3:00 am", roles: [:api] do
  rake "umb:update"
end

# Daily Cuesco (Five&Six) tournament and live results scraping
# Runs at 4:00 AM every day
# - Syncs recent/active tournaments from cuesco.net
# - Resolves game participations and maps to videos
every 1.day, at: "4:00 am", roles: [:api] do
  rake "cuesco:scrape_live"
end

# Weekly cleanup: Process all remaining untagged videos
# Runs every Sunday at 5:00 AM (after daily_update at 4am)
# - Ensures no videos are left unprocessed
# - Catches any videos that were skipped during daily runs
every :sunday, at: "5:00 am", roles: [:api] do
  rake "international:process_untagged_videos"
end

# ============================================================================
# REGIONAL/LOCAL SCRAPING (Authority-only, monitored)
# ============================================================================

# Daily ClubCloud-Pull mit ScrapingMonitor-Instrumentierung
# (lib/tasks/scrape_monitored.rake):
#   Region → Locations → Clubs/Players → Tournaments → Leagues
# Schreibt ScrapingLog-Einträge (Counts + Errors + Duration);
# `rake scrape:stats` / `scrape:check_health` lesen daraus.
# Plan 21-11 T2 hat den Season[16]-Hardcode in scrape.rake gefixt → safe to enable.
#
# Slot 04:00 daily: Long-Running (bis ~2h). Zeitliche Überlappungen sind gewollt
# bzw. unkritisch:
# - 04:00 cuesco:scrape_live: andere Quelle, kein Daten-Konflikt
# - 04:30/05:30/06:30 Phase-21-Cluster (scrape_admin_params/player_class/heuristic):
#   arbeitet auf den von daily_update_monitored frisch gepullten Records →
#   Reihenfolge ist fachlich richtig (erst Datenpull, dann Anreicherung).
#
# AUSGESETZT seit 2026-12-08: Der Betreiber der ClubCloud verlangt, alle automatisierten Abrufe einzustellen;
# Wiederaufnahme nur nach seiner ausdrücklichen Freigabe. Zusätzlich sperrt config/initializers/club_cloud_guard.rb
# jeden CC-Zugriff der Authority.
# every 1.day, at: "4:00 am", roles: [:api] do
#   rake "scrape:daily_update_monitored"
# end

# Phase 12 (v0.4 TBV-Cutover): Laufender TBV-Import aus dem LigaManager (ligen.billard.center).
# Ersetzt den CC-Scrape für TBV (TBV aus Region::SHORTNAMES_OTHERS/SHORTNAMES_CC entfernt).
# ARMED, association_id=1/region 16, Zielsaison = Season.current_season. Slot 03:30 (vor 04:00-CC-Pull).
every 1.day, at: "3:30 am", roles: [:api] do
  rake "liga_manager:daily_import"
end

# Phase 18-03 (v0.5 BBV/NuLiga-Cutover): Laufender BBV-Import aus NuLiga (bbv-billard.liga.nu).
# ARMED, region 3, Pool+Snooker+Karambol, Zielsaison = neueste NuLiga-verfügbare (Probe, NICHT blind current_season).
# Idempotent/version-sauber (nur neue Parties tief). Slot 03:45 (kollisionsarm zu 03:30 LM / 04:00 CC).
# HINWEIS (Stand 2026-09-14, gemessen): der api-Crontab ist AKTIV — die fruehere Sperre per
# whenever:clear_crontab ("solange CC ruht") gilt nicht mehr.
every 1.day, at: "3:45 am", roles: [:api] do
  rake "nu_liga:daily_import"
end

# ============================================================================
# PHASE 21 CLUBCLOUD-ADMIN-SCRAPING (Plan 21-06 Slice E + 21-08 Region-Generalisierung)
# ============================================================================
# Cron-Verdrahtung der Phase-21-Cluster-Operations. Alle Jobs laufen mit
# roles: [:api] = NUR auf carambus_api (Authority-only Sub-Property von :app,
# D-21-10-G; D-21-06-A überholt durch 21-10 Role-Semantik-Fix); carambus_gu
# pullt Daten via existierendem Sync-Layer ([[project_clubcloud_scraping_authority_only]]).
#
# Multi-Region (D-21-08-A/B): aktive Regionen aus @active_scrape_regions oben (Default
# ["NBV"], via ENV ACTIVE_SCRAPE_REGIONS=NBV,BBBV,... erweiterbar).
# Hebt D-21-06-D (NBV-Pilot) auf — Phase-21-Cluster-Cron ist nicht mehr NBV-only by design.
# Aktivierung weiterer Regionen: systemd Environment="ACTIVE_SCRAPE_REGIONS=NBV,BBBV,BVBW"
# + cap production deploy (cron-update via cap-Whenever-Hook).
#
# Frequency-Staffelung (D-21-06-B / D-21-08-D): alle Regionen einer Operation teilen
# denselben Zeitslot (sequentielle Cron-Lines, kein Per-Region-Offset).
#
# Per-Operation-Doku:
# - Meldeliste-Sync 2h: zeit-sensitiv (Status/Deadline/Qualifying-Date wechseln
#   stuendlich kurz vor Meldeschluss). Quelle: ExternalTournament-App liest dies via
#   Endpoint 16 (Plan 21-05). Plan 21-06 T2 (Rake-Wrapper) + 21-06 T1 (Status-Bug-Fix).
# - TournamentCc-Admin-Parameter 04:30: Shot-Clock, points_to_win, best_of_sets,
#   tournament_plan_cc_id. Plan 21-03 Slice A.
# - PlayerRanking.player_class_id 05:30: PlayerClassCalculator (max GD aus 2 abgeschl.
#   Vorsaisons, STO-BTK §1.4). Plan 21-01.
# - Player age_class + gender 06:30: PlayerAgeClassGenderHeuristic (MAX(category_cc.min_age)
#   + juengste seedings.sex). Plan 21-04 Slice C.

@active_scrape_regions.each do |region|
  # Plan 25-01 T1 (2026-06-02): clubcloud:sync_meldelisten-Cron entfernt.
  # TournamentCc.meldeliste_cc_id wird seit Phase 24 T3 vom Resolver
  # cc_lookup_meldeliste_for_tournament lazy on-demand aufgeloest + gecached.
  # Bulk-Sync war 95% Verschwendung + zusaetzliche Fehlerquelle (base_url-Drift
  # 2026-06-02). Public-Daten (Meldeschluss etc.) kommen via PublicCcScraper.

  # Plan 21-14 Re-Activation (2026-05-29): scrape_admin_params ist nach Pre-Existing-
  # Bug-Fixes (a) context-aware cc_id-Lookup `find_or_initialize_by(cc_id:, context:)`
  # + (b) m[0]→m[1] für showMeisterschaft-Detail-Call wieder produktiv (Commit
  # 665de0a1). Live-Verify NBV 2025/2026 zeigt delta=+32 (best_of=+32, plan=+32,
  # plan_records=+1) ohne Cross-Context-Pollution (0 Updates auf bvbw/bvnr/blmr).
  # Concerns für Slice 21-15 dokumentiert: 7 NBV-Karambol-Records untouched trotz
  # Pre-Plan-Spike-Befund (cc_id=834/835/836), shot_clock/points_to_win blieben
  # +0 trotz „60 Minuten"-Werten im HTML — alle 3 Concerns sind Pre-Existing-Edge-
  # Cases außerhalb 21-14-Scope.
  # AUSGESETZT seit 2026-12-08 (CC-Betreiber, siehe scrape:daily_update_monitored oben).
  # every 1.day, at: "4:30 am", roles: [:api] do
  #   rake "clubcloud:scrape_admin_params[#{region}]"
  # end

  every 1.day, at: "5:30 am", roles: [:api] do
    rake "player_class:calculate[#{region}]"
  end

  every 1.day, at: "6:30 am", roles: [:api] do
    rake "players:heuristic_age_class_gender[#{region}]"
  end
end

# ============================================================================
# MAINTENANCE TASKS
# ============================================================================

# Naechtliches PostgreSQL-Backup aller "*_production"-Datenbanken des Clusters.
#
# Um 0:30 und damit VOR allen Scrape-Jobs (ab 2:00) — der Stand des Vortages
# wird gesichert, bevor ihn der naechste Scrape-Lauf veraendert.
#
# roles: [:api] — der Job landet nur in der Crontab des carambus_api-Deployments.
# Das genuegt: die vier Instanzen (carambus, carambus_api, carambus_nbv,
# carambus_train) teilen sich einen PostgreSQL-Cluster auf
# derselben Maschine, das Skript sichert sie in einem Lauf mit. Ein Job je
# Deployment wuerde dieselben Daten mehrfach dumpen.
#
# Das Muster "*_production" trifft zusaetzlich provision_production (8,7 MB) —
# ein 2023 ausgemustertes Deployment ohne nginx-Site und ohne Dienst. Bewusst
# nicht ausgenommen: eine Ausnahmeliste wuerde die selbstpflegende Eigenschaft
# des Musters kosten (neue Szenarien werden sonst nicht mehr mitgesichert).
#
# Stellschrauben per ENV (systemd Environment= oder Crontab): BACKUP_DIR,
# KEEP_DAILY, KEEP_WEEKLY, MIN_FREE_MB. Defaults stehen in bin/pg_backup.sh und
# sind wegen der knappen Platte bewusst konservativ (3 Tages-, 4 Wochenstaende).
#
# ⚠️ Damit ist erst die Haelfte getan: die Dumps liegen auf derselben Platte wie
# die Datenbank. Gegen Platten-/VM-Verlust schuetzt nur eine Kopie vom Host
# herunter (z.B. rsync von /var/www/backups im Zuge des naechsten
# scenario:sync_production_db).
every 1.day, at: "0:30 am", roles: [:api] do
  bash "bin/pg_backup.sh"
end

# Eigenstaendige Standorte sichern ihre eigene Datenbank selbst.
#
# Warum nicht ueber roles: [:local]: die Rolle unterscheidet nicht zwischen
# "eigene Maschine" und "teilt sich die Maschine mit der Authority". Ein
# :local-Job landete auch in den vier :local-Crontabs auf api.carambus.de und
# wuerde dort denselben PostgreSQL-Cluster ein weiteres Mal dumpen, den der
# :api-Job oben bereits vollstaendig abdeckt.
#
# Ein Vereins-Raspi dagegen traegt Daten, die es sonst nirgends gibt: lokale
# Turniere, Spiele und Gastspieler (id >= MIN_ID) reisen nicht zur Authority.
# Auf bc-wedel sind das gut 3 500 Spiele aus 41 Turnieren.
#
# 1:20 Uhr, weil der stuendliche carambus:retrieve_updates jeweils zur vollen
# Stunde laeuft — kein Grund, den Sync und einen pg_dump auf einem Raspi
# gleichzeitig zu fahren.
#
# ⚠️ Ohne gesetztes BACKUP_DIR landen die Dumps auf der SD-Karte. Das schuetzt
# gegen versehentliches Loeschen und misslungene Migrationen, NICHT gegen den
# Kartentod — und genau der ist auf einem Raspi der erwartbare Ausfall.
# Seit 2026-08-20 steckt auf bc-wedel ein USB-Stick (SanDisk Ultra Fit, 14,5 GB,
# ext4, LABEL=carambus-backup), per UUID mit nofail auf /mnt/backup eingehaengt.
# MIN_FREE_MB bleibt beim Default 3000: bei 52 MB je Lauf und 15 GB Stick ist die
# Schwelle unkritisch.
#
# BACKUP_REQUIRE_MOUNT ist die Gegenwache zu nofail. Faehrt der Pi ohne Stick
# hoch, bootet er dank nofail durch — /mnt/backup existiert dann trotzdem, als
# leeres Verzeichnis AUF DER SD-KARTE. Ohne die Wache sicherte das Backup
# unbemerkt wieder genau dorthin, wovor es schuetzen soll, und meldete Erfolg.
STANDALONE_BACKUP_SCENARIOS = %w[carambus_bcw].freeze
if STANDALONE_BACKUP_SCENARIOS.include?(@scenarioname)
  env :BACKUP_DIR, "/mnt/backup"
  env :BACKUP_REQUIRE_MOUNT, "1"

  every 1.day, at: "1:20 am" do
    bash "bin/pg_backup.sh"
  end
end

# Weekly: Clean up old logs (keep last 90 days)
# Runs every Sunday at 6:00 AM
every :sunday, at: "6:00 am", roles: [:api] do
  rake "scrape:cleanup_logs[90]"
end

# Bot-Schutz: taeglich unbestaetigte Karteileichen-Accounts (>7 Tage, nie bestaetigt,
# nie eingeloggt, kein Player) loeschen. Idempotent.
every 1.day, at: "1:30 am", roles: [:api] do
  rake "users:purge_unconfirmed[7]"
end

# Monthly: Update video statistics and tag counts
# Runs on the 1st of each month at 7:00 AM
every "0 7 1 * *", roles: [:api] do
  rake "international:update_statistics"
end

# ============================================================================
# LOCAL SERVER TASKS
# ============================================================================

# Every hour, or any desired interval for local sync tasks.
# Plan 21-11 (Cleanup): Task akzeptiert keine Rake-Args (`task retrieve_updates:
# :environment do` ohne args); Region kommt aus Carambus.config.context (z.B. NBV
# auf carambus_gu via config/carambus.yml). Frühere `[#{@location_id}]`-Param
# wurde von der Task IGNORIERT (kosmetischer Cleanup, Funktion unverändert).
every 1.hour, roles: [:local] do
  rake "carambus:retrieve_updates"
end

# Plan 17-05 (Vision N): Mitternachts-Auto-Abbruch für App-getriebene lokale Turniere.
# Safety-Net: gibt über Nacht hängende Tischbindungen lokaler App-Turniere
# (id>=MIN_ID + manual_assignment) frei. Idempotent.
every 1.day, at: "12:01 am", roles: [:local] do
  rake "external_tournament:release_stale_local_tables"
end

# ============================================================================
# NOTES
# ============================================================================
#
# After editing this file, deploy to cron with:
#   whenever --update-crontab --set environment=production
#
# To see what will be generated:
#   whenever
#
# To clear all whenever jobs:
#   whenever --clear-crontab
#
# View current crontab:
#   crontab -l
