# For details on the DSL available within this file, see http://guides.rubyonrails.org/routing.html
Rails.application.routes.draw do
  # D-41-B: Dev-Mailbox via letter_opener_web — Devise-Confirmation- und Reset-Mails
  # landen unter http://localhost:3000/letter_opener (development only).
  if Rails.env.development?
    mount LetterOpenerWeb::Engine, at: "/letter_opener"
  end

  # MCP HTTP-Mount (v0.3 Plan 13-03, D-13-01-A Pattern B + D-13-01-F Backwards-Compat).
  # Stdio-Pfad bleibt parallel via bin/mcp-server für technische-Stellvertretung-Persona.
  match "/mcp", to: "mcp#dispatch_request", via: [:get, :post, :delete], as: :mcp

  # International section
  namespace :international do
    resources :tournaments, only: %i[index show]
    resources :videos, only: %i[index show] do
      member do
        post :hide
        post :unhide
      end
    end
  end
  get "international", to: "international#index", as: :international

  # Admin section
  namespace :admin do
    resources :translations, only: [:index]
    
    resources :incomplete_records, only: %i[index show update] do
      collection do
        post :auto_fix_all
      end
      member do
        post :create_location_from_text
      end
    end
  end

  devise_for :users,
             controllers: {
               registrations: "registrations",
               sessions: "sessions"
             },
             path: "",
             path_names: {
               sign_in: "login",
               sign_out: "logout",
               registration: "users",
               edit: "edit"
             }

  # Plan 14-01.5: MCP-Setup-Helper-UI (Devise-protected via authenticate_user! im Controller)
  get "/mcp/setup", to: "mcp_setup#show", as: :mcp_setup

  # API routes
  namespace :api do
    # Weihnachts-Challenge (public/christmas_carom.html)
    resources :christmas_challenge, only: [:index, :create, :update]

    # AI-powered search
    resources :ai_search, only: [:create]

    # AI-powered documentation search
    resources :ai_docs, only: [:create]

    resources :players, only: [] do
      collection do
        get :autocomplete
      end
    end

    # Plan 28-01: Meldeliste einer Region/Saison als JSON — die Authority holt sie sich hier ab
    # (Pull, analog CC-Scrape) und uebersetzt die lokalen IDs in globale.
    resources :entry_lists, only: [:index]

    # Plan 29-03: Der Location Server meldet hier den Abschluss eines Turniers an den Region Server.
    # Von dort traegt ihn der Ingest (28-01) auf die Authority — die bleibt schreibgeschuetzt.
    resources :tournament_results, only: [:create]

    # Plan 32-08: Der Location Server meldet hier EINZELNE Spielergebnisse waehrend des Turniers.
    # Abgrenzung zu tournament_results: dort die Gesamtrangliste beim Abschluss, hier je Spiel.
    resources :game_results, only: [:create]

    # Plan 32-10 / Betreiber-Entscheidung D9: LESEN ist oeffentlich, SCHREIBEN authentifiziert —
    # wie beim CC, wo der Admin-Account fuers Scrapen aufgegeben wurde. Der Scope (region+season)
    # ist der Schutz, nicht ein Token. Eigener Namespace, damit die Trennung sichtbar bleibt.
    namespace :public do
      resources :game_results, only: [:index]
    end

    resources :locations, only: [] do
      collection do
        get :autocomplete
      end
    end

    # Plan 15-02: External-Tournament-Bridge Seeding-Endpoint (devise-jwt-authentifiziert)
    # D-15-01-A: Service-Account-Pattern analog G.14 (carambus-app-{region}-bridge@carambus.de).
    get "external_tournament/seeding",
        to: "external_tournaments#seeding",
        as: :external_tournament_seeding

    # Plan 15-03: External-Tournament-Bridge Round-Start-Endpoint (devise-jwt-authentifiziert)
    # D-15-03-A: TableMonitor-Lookup via Table.name == table_no.to_s.
    post "external_tournament/round_start",
         to: "external_tournaments#round_start",
         as: :external_tournament_round_start

    # Plan 15-04: External-Tournament-Bridge Round-Result-Endpoint (devise-jwt, read-only)
    # D-15-04-A..F: Aggregator-Pattern; round_no required; empty round → 200/[].
    get "external_tournament/round_result",
        to: "external_tournaments#round_result",
        as: :external_tournament_round_result

    # Plan 41-01: Ergebnisarchiv — die App schickt Endstand + Spieletabelle, Carambus legt sie
    # als lokale Records ab. Idempotent, bewusst mehrfach waehrend des Turniers aufrufbar.
    post "external_tournament/tournament_result",
         to: "external_tournaments#tournament_result",
         as: :external_tournament_tournament_result

    # Plan 15-06: External-Tournament-Bridge Tables-Discovery-Endpoint (devise-jwt, read-only)
    # R1: liefert echte Table#name-Strings + table_kind + has_monitor pro Location,
    # damit externe Apps Tisch-Namen nicht raten müssen (D-15-06-A supersedes D-15-03-A).
    get "external_tournament/tables",
        to: "external_tournaments#tables",
        as: :external_tournament_tables

    # Plan 17-02: App-driven Local Tournament Lifecycle — lokale Turnier-Anlage (no plan)
    # + App-getriebener Tisch-Lock via TournamentMonitor-Bindung (table_monitor.tournament_monitor_id).
    post "external_tournament/tournament",
         to: "external_tournaments#tournament",
         as: :external_tournament_tournament
    post "external_tournament/lock_table",
         to: "external_tournaments#lock_table",
         as: :external_tournament_lock_table

    # Plan 17-03 (B1): App-getriebener Spielstart mit per-Spiel/Spieler-Disziplinen
    # (ersetzt round_start im App-Lifecycle). Erzeugt Game + Warmup.
    post "external_tournament/start_game",
         to: "external_tournaments#start_game",
         as: :external_tournament_start_game
    # Plan 17-04 (Vision J): App ruft erfasstes Ergebnis ab + gibt Tisch frei (Result-Hold + Pull).
    post "external_tournament/acknowledge_result",
         to: "external_tournaments#acknowledge_result",
         as: :external_tournament_acknowledge_result
    # Phase 28-01: Versehentlich angesetztes Spiel zuruecknehmen — Tisch frei, Bindung bleibt.
    # Phase 30-01: Seitenbelegung laufender App-Spiele (nach dem Ausstossen), rein lesend.
    get "external_tournament/running_games",
        to: "external_tournaments#running_games",
        as: :external_tournament_running_games
    post "external_tournament/cancel_game",
         to: "external_tournaments#cancel_game",
         as: :external_tournament_cancel_game
    # Plan 17-05 (Vision L): App meldet Turnierende → alle Tische frei + TournamentMonitor closed.
    post "external_tournament/end_tournament",
         to: "external_tournaments#end_tournament",
         as: :external_tournament_end_tournament
    # Plan 17-06 (Vision C/D): App-Teilnehmerliste gegen Carambus-lokal reconcilen (dbu_nr-Rueckgabe).
    post "external_tournament/player_reconcile",
         to: "external_tournaments#player_reconcile",
         as: :external_tournament_player_reconcile
    # Plan 18-01 (Club/Player-Discovery): Read-Endpoints fuer die App-Spielerzuordnung.
    # clubs = Clubs der Region (Picker); club_players = in der laufenden Saison
    # spielberechtigte (status active) Spieler eines Clubs, je cc_id + dbu_nr.
    get "external_tournament/clubs",
        to: "external_tournaments#clubs",
        as: :external_tournament_clubs
    get "external_tournament/club_players",
        to: "external_tournaments#club_players",
        as: :external_tournament_club_players
    # Plan 19-01 (Ranking-Setzliste): Spielerliste nach Disziplin-Ranking sortiert
    # (bestes Ranking = Setzplatz 1) fuer App-Setzlisten wie Doppel-KO.
    get "external_tournament/player_rankings",
        to: "external_tournaments#player_rankings",
        as: :external_tournament_player_rankings
    # Plan 48-04 (Party-API, b1): Liga-Spieltag laden / Direkteingabe-Push / Spielbericht schließen
    # für das autarke carambus_app-Schema "spieltag". Dünn über den 48-03-Nähten.
    get "external_tournament/party",
        to: "external_tournaments#party",
        as: :external_tournament_party
    post "external_tournament/party_game_result",
         to: "external_tournaments#party_game_result",
         as: :external_tournament_party_game_result
    post "external_tournament/party_close",
         to: "external_tournaments#party_close",
         as: :external_tournament_party_close
    # Plan 20-01 (Setup-Discovery F3): region-relevante Disziplinen + TournamentPlan-Matrix
    # fuer den App-Disziplin-Selektor (carambus.disciplines/v1).
    get "external_tournament/disciplines",
        to: "external_tournaments#disciplines",
        as: :external_tournament_disciplines
    # Plan 20-02 (Setup-Discovery F4): Kategorie-/Klassen-Listen (player_classes + age_classes +
    # genders + categories[]) fuer den App-Kategorie-Selektor (carambus.categories/v1).
    get "external_tournament/categories",
        to: "external_tournaments#categories",
        as: :external_tournament_categories
    # Plan 21-05 (v0.6 Slice B): Meldelisten-Discovery (deadline/status/category/discipline
    # + optionale tournament_cc-Verknuepfung) fuer die App; carambus.registration_lists/v1.
    get "external_tournament/registration_lists",
        to: "external_tournaments#registration_lists",
        as: :external_tournament_registration_lists
  end

  # Debug routes (development only)
  if Rails.env.development? || Rails.env.test?
    namespace :debug do
      get "scoreboard_status", to: "debug#scoreboard_status"
      get "dom_health", to: "debug#dom_health"
      delete "clear_logs", to: "debug#clear_debug_logs"
    end

    # Phase 58: CC-Prüftool – eingefügte CC-Seiten durch den echten Scraper (ohne Netz, Trockenlauf)
    namespace :dev do
      resource :cc_probe, only: %i[show create]
    end
  end

  resources :table_locals
  resources :slots
  resources :uploads
  resources :discipline_phases
  resources :party_monitors do
    member do
      post :assign_player
      post :remove_player
      get :upload_form
    end
  end
  resources :game_plans
  resources :versions do
    collection do
      get :get_updates
      get :last_version
      get :current_revision
      post :update_carambus
    end
  end
  resources :club_locations
  resources :discipline_ccs
  resources :tournament_series_ccs
  resources :tournament_ccs
  resources :tournament_series_ccs do
    collection do
      get :synchronize
    end
  end
  resources :group_ccs
  resources :championship_type_ccs
  resources :category_ccs
  resources :ion_modules
  resources :ion_contents
  resources :game_plan_ccs
  resources :game_plan_row_ccs
  resources :meta_maps
  resources :party_game_ccs
  resources :party_ccs
  resources :league_team_ccs
  resources :league_ccs
  resources :season_ccs
  resources :competition_ccs
  resources :branch_ccs
  resources :region_ccs do
    member do
      get :check
      post :fix
      get :check_branch_cc
      post :fix_branch_cc
      get :check_competition_cc
      post :fix_competition_cc
      get :check_party_cc
      post :fix_party_cc
      get :check_party_game_cc
      post :fix_party_game_cc
      get :check_league_cc
      post :fix_league_cc
      get :check_league_team_cc
      post :fix_league_team_cc
      get :check_season_cc
      post :fix_season_cc
      get :check_game_plan_cc
      post :fix_game_plan_cc
    end
  end
  resources :party_games
  resources :parties do
    member do
      get :party_monitor
      post :assign_leiter
      delete :remove_leiter
    end
  end
  resources :league_teams
  resources :leagues do
    member do
      post :reload_from_cc
      post :reload_from_cc_with_details
      post :reload_from_cc_all_new
    end
  end
  resources :seedings do
    member do
      post :up
      post :down
      get :up
      get :down
    end
  end
  # Scoreboard message acknowledgement (public endpoint for scoreboards)
  resources :scoreboard_messages, only: [] do
    member do
      post :acknowledge
    end
  end

  resources :table_monitors do
    member do
      get :print_protocol
    end
    member do
      post :set_balls
      post :add_one
      post :add_ten
      post :minus_one
      post :minus_ten
      post :next_step
      get :next_step
      post :start_game
      get :start_game
      post :evaluate_result
      get :evaluate_result
      post :undo
      post :up
      post :down
      get :up
      get :down
      get :toggle_dark_mode
    end
  end
  resources :settings do
    collection do
      get :club_settings
      post :update_club_settings
      get :tournament_settings
      post :update_tournament_settings
      post :manage_tournament
    end
  end

  resources :tournament_monitors do
    member do
      post :switch_players
      post :update_games
      post :start_round_games
      # Plan 23-01: der Turnierleiter schaltet die Runde weiter (vorher am gruenen Knopf des Tisches)
      post :advance_round
    end
  end
  resources :discipline_tournament_plans
  resources :player_classes
  resources :player_rankings
  resources :player_tournament_participations
  resources :locations do
    collection do
      post :merge
    end
    member do
      post :create_event
      post :add_tables_to
      post :placement
      post :game_results
      post :new_league_tournament
      get :game_results
      get :placement
      get :scoreboard
      get :scoreboard_overlay
      get :scoreboard_text
      get :toggle_dark_mode
    end
  end
  # Terminkalender (Phase 42): Turniere und Liga-Spieltage gemeinsam, oeffentlich.
  #
  # OHNE :region_id im Pfad — Region, Saison und Sparte kommen aus dem globalen Scope-Band
  # (Scopable/Current.scope). 42-01 hatte die Region in den Pfad und die Sparte als eigene Chips
  # gelegt und damit einen ZWEITEN Selektor neben das Band gestellt; 42-02 loest das auf.
  # Die kalender-eigenen Achsen bleiben Query-Parameter, damit ein Blatt teilbar ist:
  # month, dbu, view, kind, group, discipline.
  get "calendar", to: "calendars#show", as: :calendar
  # Nachschub fuer den Kalender-Strom (42-04): eine Reihe Monatskacheln als HTML-Fragment.
  # `from` = Monat, von dem aus geladen wird (exklusiv), `count` positiv = spaeter, negativ =
  # frueher. Ausschnitt kommt aus der Session, nur die Achsen stehen im URL.
  get "calendar/months", to: "calendars#months", as: :calendar_months

  resources :seasons
  resources :table_kinds
  resources :disciplines do
    collection do
      post :merge
    end
  end
  resources :tournaments do
    member do
      post :order_by_ranking_or_handicap
      post :select_modus
      post :start
      post :reset
      get :finalize_modus
      get :tournament_monitor
      post :reload_from_cc
      post :finish_seeding
      get :define_participants
      post :placement
      get :placement
      get :new_team
      post :add_team
      get :compare_seedings
      post :upload_invitation
      get :parse_invitation
      post :apply_seeding_order
      post :use_clubcloud_as_participants
      post :update_seeding_position
      post :add_player_by_dbu
      # Plan 26-01: Spieler eines Vereins (JSON) fuer die Club->Spieler-Kaskade der Meldeliste.
      get :players_by_club
      post :recalculate_groups
      post :test_tournament_status_update
      # Entwurf aus der Saison-Kopie freigeben (data["draft"] entfernen) — danach holt ihn der
      # Meldelisten-Ingest der Authority. Loeschen laeuft ueber das Standard-DELETE (destroy).
      post :release_draft
      # CC-loser On-demand-Reload: der managende Local Server holt die frische Meldeliste von der
      # Authority (analog reload_from_cc, nur ohne ClubCloud).
      post :reload_entry_list
    end

    # Plan 35-01: CC-loser MELDELISTEN-Fluss auf dem Region Server (LSW-Verwaltungsplatz).
    # Eigener Controller statt eines Zweigs in define_participants — der ist zur Haelfte
    # Modus-Findung und gehoert damit auf den Location Server, nicht hierher.
    resource :entry_list, only: %i[show create], controller: "tournaments/entry_lists" do
      get :players_by_club, on: :collection
      delete ":id", action: :destroy, as: :seeding, on: :collection
    end

    # Plan 35-03: CC-lose ERGEBNISLISTE (manuelle Erfassung aus Spielberichten). Geschwister-
    # ressource zur Meldeliste; entkoppelt vom TableMonitor, der am Spielort laeuft.
    resource :game_results, only: %i[show create], controller: "tournaments/game_results" do
      delete ":id", action: :destroy, as: :game, on: :collection
    end

    # Plan 36-01: CC-lose RANGLISTE — die Abschlusswerte je gemeldetem Spieler. Dritte
    # Geschwisterressource; erfassend, nicht berechnend (Rang und Punkte sind Handeingabe).
    resource :ranking, only: %i[show create], controller: "tournaments/rankings"
    collection do
      # Saison-Kopie mit Auswahl (Sportwart-Weg zum bestehenden Rake-Task tournaments:copy_season).
      get :copy_season
      post :copy_season_execute
    end
  end
  resources :users do
    member do
      # Pretender: system_admin schluepft in die Identitaet dieses Users.
      post :impersonate
    end
    collection do
      # Pretender: zurueck zum eigenen Konto.
      delete :stop_impersonating
    end
  end
  resources :season_participations
  resources :game_participations
  resources :games
  resources :tournament_plans
  resources :tables
  resources :seedings do
    member do
      post :down
      post :up
    end
  end

  resources :players do
    member do
      post :create_admin
    end
    collection do
      post :merge
    end
  end
  resources :clubs do
    member do
      get :get_club_details
      post :reload_from_cc
      post :reload_from_cc_with_details
      post :new_club_tournament
      get :new_club_location
      get :new_club_guest
      post :add_club_guest
    end
    collection do
      post :merge
    end
  end
  resources :regions do
    member do
      get :get_club_selector
      post :reload_from_cc
      post :reload_from_cc_with_details
      post :reload_tournaments
      post :reload_leagues
      post :reload_leagues_with_details
      get :migration_cc
      post :set_base_parameters
      post :reload_upcoming_tournaments
    end
  end
  resources :countries

  # Sportwart Chat-UI (Phase 28 v0.8)
  scope "/sportwart" do
    resource :spielleiter_chat, only: %i[show create destroy],
             path: "chat", controller: "spielleiter_chat" do
      get :print, on: :member
    end
  end

  scope controller: :static do
    get :start
    get :intro
    get :about
    get :terms
    get :privacy
    get :search
    get :index_t
    get :training

    # Neue Routen für integrierte MkDocs-Dokumentation
    # Use *path to match paths with slashes (e.g., managers/tournament-management)
    get "docs_page/:locale/*path" => :docs_page, as: :docs_page_with_locale, constraints: { locale: /de|en/ }
    get "docs_page/*path" => :docs_page, as: :docs_page, defaults: { locale: "de" }
  end

  match "/404", to: "errors#not_found", via: :all
  match "/500", to: "errors#internal_server_error", via: :all
  get "/repo_version", to: "static#repo_version"
  post "/update_version", to: "static#update_version"
  post "/sync_data", to: "static#sync_data"

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", :as => :rails_health_check

  # MkDocs documentation routes
  get "docs/*path" => "docs#show", constraints: ->(req) { req.path.start_with?("/docs/") }

  # MkDocs assets routes (CSS, JS, Bilder)
  get "carambus-docs/*path" => "docs#assets", constraints: ->(req) { req.path.start_with?("/carambus-docs/") }

  # Render dynamic PWA files from app/views/pwa/*
  get "service-worker" => "rails/pwa#service_worker", :as => :pwa_service_worker
  get "manifest" => "rails/pwa#manifest", :as => :pwa_manifest

  # Cable health check
  namespace :cable do
    get "health", to: "cable_health#show"
    post "health/check", to: "cable_health#check"
  end

  # Mount ActionCable
  mount ActionCable.server => "/cable"

  # Public marketing homepage
  root to: "static#index"
  # The priority is based upon order of creation: first created -> highest priority.
  # See how all your routes lay out with "rake routes".

  # You can have the root of your site routed with "root"
  # root 'home#index'

  # Example of regular route:
  #   get 'products/:id' => 'catalog#view'

  # Example of named route that can be invoked with purchase_url(id: product.id)
  #   get 'products/:id/purchase' => 'catalog#purchase', as: :purchase

  # Example resource route (maps HTTP verbs to controller actions automatically):
  #   resources :products

  # Example resource route with options:
  #   resources :products do
  #     member do
  #       get 'short'
  #       post 'toggle'
  #     end
  #
  #     collection do
  #       get 'sold'
  #     end
  #   end

  # Example resource route with sub-resources:
  #   resources :products do
  #     resources :comments, :sales
  #     resource :seller
  #   end

  # Example resource route with more complex sub-resources:
  #   resources :products do
  #     resources :comments
  #     resources :sales do
  #       get 'recent', on: :collection
  #     end
  #   end

  # Example resource route with concerns:
  #   concern :toggleable do
  #     post 'toggle'
  #   end
  #   resources :posts, concerns: :toggleable
  #   resources :photos, concerns: :toggleable

  # Example resource route within a namespace:
  #   namespace :admin do
  #     # Directs /admin/products/* to Admin::ProductsController
  #     # (app/controllers/admin/products_controller.rb)
  #     resources :products
  #   end

  namespace :admin do
    resources :users do
      collection do
        # Phase 37-01: Player-Cascade (Club -> Spieler aktuelle Saison) im Admin-User-Formular.
        get :players_by_club
        # 2026-06-20: Vorgeschaltete Region-Stufe fuer Server OHNE Region-Context (carambus.de, Authority).
        get :clubs_by_region
        get :locations_by_region
      end
    end
    # Phase 37-03: Turnierleiter-Zuordnungen (UserTournament) verwalten (Local-Server).
    resources :user_tournaments, only: %i[index show new create destroy]
    resources :settings, only: %i[index create update] do
      collection do
        patch :update
      end
    end
    
    # Monitor controls
    get 'monitor_controls', to: 'monitor_controls#index'
    post 'monitor_controls/force_reload', to: 'monitor_controls#force_reload'

    resources :scoreboard_messages do
      member do
        post :acknowledge
      end
    end

    resources :stream_configurations do
      member do
        post :start
        post :stop
        post :restart
        post :health_check
      end
      collection do
        post :deploy_all
      end
    end

    resources :player_duplicates, only: %i[index show] do
      collection do
        get :stats
      end
      member do
        post :merge
        post :keep_separate
      end
    end

    # Lokale Kontaktdaten der Clubmitglieder (E-Mail + Einwilligung). Bewusst NUR hier im
    # Admin-Bereich: `Admin::ApplicationController` laesst ausschliesslich System-Admins durch,
    # und `clubs#show` — die oeffentliche Mitgliederliste — darf diese Daten nicht zeigen.
    resources :player_locals do
      # Massenpflege der E-Mail-Adressen (Quick-Task 2026-08-30). Die Einzelpflege ueber
      # Administrate braucht ein Formular JE Datensatz — bei 23 Clubmitgliedern zu muehsam.
      collection do
        get :bulk_edit
        patch :bulk_update
      end
      # Einladung zum PIN-Setzen (Plan 02.2-01) — je Datensatz, kein Sammelversand.
      member do
        post :send_pin_invitation
      end
    end

    resources :international_sources
    resources :videos

    resources :training_concepts do
      member do
        post :translate
      end
      resources :training_examples, shallow: true do
        resources :shots, shallow: true do
          member do
            patch :move_up
            patch :move_down
          end
        end
      end
    end

    # Standalone route for Administrate dashboard navigation
    resources :training_examples, only: [:index]

    resources :shots, only: [:index] do
      member do
        patch :move_up
        patch :move_down
      end
    end
    
    resources :training_sources do
      member do
        delete :delete_attachment
      end
    end
    
    resources :tags do
      member do
        post :translate
      end
    end
    
    root to: "users#index"
  end

  scope module: :users do
    resource :profile, only: %i[edit update], controller: "profiles"
  end

  resources :rankings, only: %i[index show] do
    collection do
      get :germany
    end
  end

  # Scraping Monitor Dashboard
  get "scraping_monitor", to: "scraping_monitor#index", as: :scraping_monitor
  get "scraping_monitor/:id", to: "scraping_monitor#operation", as: :scraping_monitor_operation

  # Demo route for testing optimistic updates
  # Anmeldung im Spielerkontext (Plan 02.1-01). Singular: es gibt genau eine je Browser.
  resource :player_session, only: %i[new create show destroy]

  # PIN per Einmal-Link setzen (Plan 02.2-01).
  #
  # ⚠️ OEFFENTLICH — ohne jede Anmeldung erreichbar, und der Clubserver haengt per DynDNS am
  # offenen Netz. Der Zugriffsschutz ist ALLEIN der signierte Token; es gibt hier bewusst
  # keinen Pfad-Parameter mit einer id.
  get "pin_setup/:token", to: "pin_setups#edit", as: :pin_setup
  patch "pin_setup/:token", to: "pin_setups#update"

  # Der persoenliche Bereich (Plan 02.1-02). Singular: es gibt genau einen je angemeldetem
  # Mitglied — der Datensatz kommt IMMER aus der Sitzung, nie aus dem Pfad.
  resource :player_profile, only: %i[show update] do
    patch :pin
  end

  get "demo/scoreboard", to: "table_monitors#demo_scoreboard"
end
