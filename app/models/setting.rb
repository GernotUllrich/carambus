require "open-uri"
require "uri"
require "net/http"

# == Schema Information
#
# Table name: settings
#
#  id            :bigint           not null, primary key
#  data          :text
#  state         :string
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  club_id       :integer
#  region_id     :integer
#  tournament_id :integer
#
# Foreign Keys
#
#  fk_rails_...  (club_id => clubs.id)
#  fk_rails_...  (region_id => regions.id)
#  fk_rails_...  (tournament_id => tournaments.id)
#
class Setting < ApplicationRecord
  # acts_as_singleton
  serialize :data, coder: JSON, type: Hash
  attr_reader :key
  attr_reader :value

  belongs_to :region, optional: true
  belongs_to :club, optional: true
  belongs_to :tournament, optional: true

  before_save do
    # Rails.logger.info "!!!!!!!" + JSON.pretty_generate(self.attributes)
  end

  SETTING = Setting.first || Setting.create!
  MIN_ID = 50_000_000

  include AASM
  include ActiveModel::Model
  include ActiveModel::Attributes

  aasm column: "state" do
    state :startup, initial: true
    state :ready
    state :maintenance
  end

  def self.instance
    SETTING
  end

  # Holt ClubCloud Credentials aus Rails Credentials (lokal, verschlüsselt)
  # Fallback auf RegionCc für Rückwärtskompatibilität
  #
  # Rails Credentials Format (config/credentials/development.yml.enc oder production.yml.enc):
  #   clubcloud:
  #     nbv:
  #       username: "your-email@example.com"
  #       password: "your-password"
  #     dbu:
  #       username: "..."
  #       password: "..."
  #
  # Verwendung:
  #   credentials = Setting.get_cc_credentials("nbv")
  #   # => { username: "...", password: "..." }
  def self.get_cc_credentials(context)
    context_key = context.to_s.downcase.to_sym
    
    # Primär: Aus Rails Credentials (lokal, verschlüsselt, nicht synchronisiert)
    if Rails.application.credentials.clubcloud.present?
      cc_config = Rails.application.credentials.clubcloud[context_key]
      if cc_config.present?
        Rails.logger.debug "[get_cc_credentials] Using credentials from Rails Credentials for context: #{context}"
        return {
          username: cc_config[:username],
          password: cc_config[:password]
        }
      end
    end
    
    # Fallback: Aus RegionCc (für Rückwärtskompatibilität, aber nicht empfohlen)
    region = Region.find_by(shortname: context.upcase)
    if region&.region_cc.present?
      region_cc = region.region_cc
      if region_cc.username.present? && region_cc.userpw.present?
        Rails.logger.warn "[get_cc_credentials] WARNING: Using credentials from RegionCc (deprecated). Please move to Rails Credentials for security."
        return {
          username: region_cc.username,
          password: region_cc.userpw
        }
      end
    end
    
    # Keine Credentials gefunden
    Rails.logger.error "[get_cc_credentials] No ClubCloud credentials found for context: #{context}"
    Rails.logger.error "[get_cc_credentials] Please configure in Rails Credentials: rails credentials:edit --environment #{Rails.env}"
    { username: nil, password: nil }
  end

  # Plan 39-02 (D-39-2): Reine Credential-Auswahl für login_to_cc — testbare Naht ohne Net::HTTP.
  # Explizite username+password (per-User-CC-Identität, D-39) übersteuern die Region-Admin-Quelle 1:1;
  # sonst Delegation an get_cc_credentials(context) (Region-Admin aus Rails Credentials/RegionCc).
  def self.resolve_login_credentials(context, username: nil, password: nil)
    if username.present? && password.present?
      {username: username, password: password}
    else
      get_cc_credentials(context)
    end
  end

  def self.login_to_cc(username: nil, password: nil)
    # Plan 39-02 (D-39-2/D-39-6): Explizite per-User-Creds übersteuern die Region-Admin-Quelle;
    # bei Override die globale Setting-Session NICHT überschreiben (per-Account-SID lebt im CcSession-Cache).
    persist_global = username.blank? || password.blank?
    opts = RegionCcAction.context_opts_from_environment
    region = Region.find_by(shortname: opts[:context].upcase)
    raise "Region not found for context: #{opts[:context]}" unless region

    region_cc = region.region_cc
    raise "RegionCc not found for region: #{region.shortname}" unless region_cc
    raise "RegionCc base_url not set for region: #{region.shortname}" unless region_cc.base_url.present?
    
    # Hole Credentials: explizite Override-Args (per-User, Plan 39-02) ODER Region-Admin
    # (Rails Credentials/RegionCc). resolve_login_credentials kapselt die Auswahl (testbar ohne HTTP).
    cc_credentials = resolve_login_credentials(opts[:context], username: username, password: password)
    username = cc_credentials[:username]
    password = cc_credentials[:password]
    
    raise "ClubCloud username not configured for region: #{region.shortname}" unless username.present?
    raise "ClubCloud password not configured for region: #{region.shortname}" unless password.present?

    # Schritt 1: Login-Seite abrufen, um call_police zu bekommen und Session-Cookie zu erhalten
    url = region_cc.base_url + "/index.php"
    uri = URI(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.verify_mode = Carambus.ssl_verify_mode
    http.read_timeout = 30
    http.open_timeout = 10
    req = Net::HTTP::Get.new(uri.request_uri)
    res = http.request(req)
    
    # Extrahiere Session-ID vom ersten Request (wird oft beim ersten Seitenaufruf gesetzt)
    initial_session_id = nil
    initial_cookies = res.get_fields("set-cookie")
    if initial_cookies
      initial_cookies.each do |cookie|
        cookie_match = cookie.match(/PHPSESSID=([a-f0-9]+)/i)
        if cookie_match
          initial_session_id = cookie_match[1]
          Rails.logger.debug "Found initial session ID: #{initial_session_id}"
          break
        end
      end
    end
    
    # Prüfe auf Redirects
    if res.is_a?(Net::HTTPRedirection)
      redirect_url = res['location']
      Rails.logger.warn "Login page redirected to: #{redirect_url}"
      # Versuche die Redirect-URL
      redirect_uri = URI(redirect_url)
      if redirect_uri.relative?
        redirect_uri = URI.join(url, redirect_url)
      end
      http = Net::HTTP.new(redirect_uri.host, redirect_uri.port)
      http.use_ssl = true
      http.verify_mode = Carambus.ssl_verify_mode
      http.read_timeout = 30
      http.open_timeout = 10
      req = Net::HTTP::Get.new(redirect_uri.request_uri)
      # Setze Cookie vom ersten Request
      req["cookie"] = "PHPSESSID=#{initial_session_id}" if initial_session_id
      res = http.request(req)
      
      # Prüfe auf neue Session-ID nach Redirect
      redirect_cookies = res.get_fields("set-cookie")
      if redirect_cookies
        redirect_cookies.each do |cookie|
          cookie_match = cookie.match(/PHPSESSID=([a-f0-9]+)/i)
          if cookie_match
            initial_session_id = cookie_match[1]
            break
          end
        end
      end
    end
    
    unless res.is_a?(Net::HTTPSuccess)
      raise "Failed to fetch login page: #{res.class} - #{res.message} (Status: #{res.code})"
    end

    unless res.body.present?
      raise "Login page response is empty (Status: #{res.code})"
    end

    doc = Nokogiri::HTML(res.body)
    unless doc
      raise "Failed to parse login page HTML"
    end

    call_police_input = doc.css("input[name=\"call_police\"]")[0]
    unless call_police_input
      Rails.logger.warn "call_police input not found in login page, using 0"
    end
    call_police = call_police_input&.[]("value")&.to_i || 0

    # Schritt 2: Login-Daten direkt senden an /login/checkUser.php (nicht /index.php!)
    userpw = password
    
    # Prüfe ob Passwort bereits URL-decoded ist (falls es in DB encoded gespeichert ist)
    # Versuche zu decodieren, falls es encoded ist
    begin
      decoded_pw = URI.decode_www_form_component(userpw)
      if decoded_pw != userpw
        Rails.logger.debug "Password was URL-encoded, decoded it"
        userpw = decoded_pw
      end
    rescue
      # Falls Decoding fehlschlägt, verwende Original
    end
    
    md5pw = Digest::MD5.hexdigest(userpw)
    
    # WICHTIG: Login-URL ist /login/checkUser.php, nicht /index.php!
    login_url = region_cc.base_url + "/login/checkUser.php"
    login_uri = URI(login_url)
    
    # Debug: Zeige Login-Parameter (ohne Passwort)
    Rails.logger.debug "Login attempt - URL: #{login_url}, username: #{username}, call_police: #{call_police}, has_session: #{initial_session_id.present?}, pw_length: #{userpw.length}"
    
    login_http = Net::HTTP.new(login_uri.host, login_uri.port)
    login_http.use_ssl = true
    login_http.verify_mode = Carambus.ssl_verify_mode
    login_http.read_timeout = 30
    login_http.open_timeout = 10
    
    login_req = Net::HTTP::Post.new(login_uri.request_uri)
    login_req["Content-Type"] = "application/x-www-form-urlencoded"
    # Plan 23-01 T5: Browser-Probe (NBV cloud-subdomain 2026-05-31) ergab:
    # - Referer = Root-URL (mit trailing /), NICHT der Login-Endpoint-Pfad.
    # - User-Agent = realistischer Browser-UA (alte Carambus/1.0-UA lieferte 404).
    # Mit beidem geändert geht der POST auf 200 statt 404.
    login_req["referer"] = region_cc.base_url.sub(%r{/?$}, "/")
    login_req["User-Agent"] = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36"
    login_req["Origin"] = region_cc.base_url.chomp("/")
    login_req["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
    login_req["Accept-Language"] = "de-DE,de;q=0.9,en-US;q=0.8,en;q=0.7"
    
    # WICHTIG: Setze Cookie vom ersten Request, damit Session beibehalten wird
    # Falls keine Session-ID gefunden wurde, versuchen wir trotzdem den Login
    # (die Session-ID wird möglicherweise erst beim Login gesetzt)
    if initial_session_id
      login_req["cookie"] = "PHPSESSID=#{initial_session_id}"
      Rails.logger.debug "Using session ID from initial request: #{initial_session_id}"
    else
      Rails.logger.warn "No session ID found from initial request - proceeding without cookie (session may be set during login)"
    end
    
    # Erstelle Form-Daten - set_form_data kodiert automatisch
    form_data = {
      username: username,
      userpassword: md5pw,
      call_police: call_police.to_s,
      loginUser: username,
      userpw: userpw,  # Klartext-Passwort (wird von set_form_data kodiert)
      loginButton: "ANMELDEN"
    }
    
    # Manuell Form-Daten erstellen, um mehr Kontrolle zu haben
    form_string = form_data.map { |k, v| "#{URI.encode_www_form_component(k.to_s)}=#{URI.encode_www_form_component(v.to_s)}" }.join("&")
    login_req.body = form_string
    
    Rails.logger.debug "Login form data (without password): #{form_data.except(:userpw, :userpassword).inspect}"
    
    login_res = login_http.request(login_req)
    
    # Prüfe auf Redirects nach Login (Redirect ist oft ein Zeichen für erfolgreichen Login)
    if login_res.is_a?(Net::HTTPRedirection)
      redirect_url = login_res['location']
      Rails.logger.info "Login response is redirect to: #{redirect_url}"
      
      # Extrahiere Session-ID aus dem Redirect-Response
      redirect_cookies = login_res.get_fields("set-cookie")
      if redirect_cookies
        redirect_cookies.each do |cookie|
          cookie_match = cookie.match(/PHPSESSID=([a-f0-9]+)/i)
          if cookie_match
            session_id = cookie_match[1]
            Rails.logger.info "Got session ID from redirect: #{session_id}"
          end
        end
      end
      
      # Falls keine Session-ID im Redirect, verwende die initiale (falls vorhanden)
      session_id ||= initial_session_id
      
      unless session_id
        Rails.logger.warn "Login redirect but no session ID found - login may have failed"
      else
        # WICHTIG: Folge dem Redirect, um die Session zu aktivieren!
        # ClubCloud erwartet, dass wir die Zielseite tatsächlich besuchen
        Rails.logger.info "Following redirect to: #{redirect_url}"
        
        redirect_uri = URI(redirect_url)
        # Wenn relative URL, mache sie absolut
        if redirect_uri.relative?
          redirect_uri = URI.join(url, redirect_url)
        end
        
        redirect_http = Net::HTTP.new(redirect_uri.host, redirect_uri.port)
        redirect_http.use_ssl = true
        redirect_http.verify_mode = Carambus.ssl_verify_mode
        redirect_http.read_timeout = 30
        redirect_http.open_timeout = 10
        
        redirect_req = Net::HTTP::Get.new(redirect_uri.request_uri)
        redirect_req["cookie"] = "PHPSESSID=#{session_id}"
        redirect_req["User-Agent"] = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"
        redirect_req["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        
        redirect_follow_res = redirect_http.request(redirect_req)
        Rails.logger.info "Redirect follow response: #{redirect_follow_res.code}"
        
        # Plan 21-13 T2 (D-21-13-H): Anti-Silent-Failure Sedo-Parking-Detection
        verify_clubcloud_reachable!(region_cc, session_id)

        # Speichere Session-ID nach erfolgreichem Redirect-Follow (nur Default/Shared-Pfad, Plan 39-02 D-39-6)
        if persist_global
          Setting.key_set_value("session_id", session_id)
          Setting.key_set_value("session_login_time", Time.now.to_f.to_s)
        end
        Rails.logger.info "Successfully logged in to ClubCloud (via redirect + follow), session_id: #{session_id}"
        return session_id
      end
    end

    unless login_res.is_a?(Net::HTTPSuccess)
      raise "Login failed: #{login_res.class} - #{login_res.message} (Status: #{login_res.code})"
    end

    # Schritt 3: Session-ID aus Set-Cookie Header extrahieren
    session_id = nil
    
    # Debug: Zeige alle Set-Cookie Header
    all_cookies = login_res.get_fields("set-cookie")
    Rails.logger.debug "Set-Cookie headers (count: #{all_cookies&.length || 0}): #{all_cookies.inspect}" if all_cookies
    
    # WICHTIG: Wenn mehrere PHPSESSID cookies gesetzt werden, nutze den LETZTEN (neuesten)
    if all_cookies && all_cookies.length > 1
      phpsessid_cookies = all_cookies.select { |c| c.include?("PHPSESSID=") }
      if phpsessid_cookies.length > 1
        Rails.logger.warn "Multiple PHPSESSID cookies received (#{phpsessid_cookies.length}), using the LAST one"
        Rails.logger.debug "All PHPSESSID cookies: #{phpsessid_cookies.inspect}"
      end
    end
    
    # Prüfe ob Login erfolgreich war (wenn Response noch Login-Seite ist, war Login fehlgeschlagen)
    login_doc = Nokogiri::HTML(login_res.body)
    still_login_page = login_doc.css("input[name=\"call_police\"]").present? || 
                       login_doc.css("input[name=\"loginButton\"]").present? ||
                       login_doc.css("form").any? { |f| f["action"]&.include?("index.php") }
    
    if still_login_page
      # Login-Seite wird noch angezeigt - Login war nicht erfolgreich
      # Suche nach Fehlermeldungen im HTML
      error_messages = []
      
      # Verschiedene Selektoren für Fehlermeldungen
      error_selectors = [
        ".error", ".alert", ".warning", ".danger",
        "[class*='error']", "[class*='alert']", "[class*='warning']",
        "div[style*='color: red']", "div[style*='color:red']",
        "font[color='red']", "span[style*='color: red']",
        "td[style*='color: red']", "td[style*='color:red']"
      ]
      
      error_selectors.each do |selector|
        login_doc.css(selector).each do |elem|
          text = elem.text.strip
          error_messages << text if text.present? && text.length < 200
        end
      end
      
      # Suche auch nach Text-Inhalten, die auf Fehler hindeuten
      body_text = login_doc.text
      if body_text.match(/falsch|ungültig|fehler|error|invalid|wrong/i)
        error_messages << "Page contains error-related text"
      end
      
      # Prüfe auch den Titel der Seite
      page_title = login_doc.css("title").text
      if page_title.include?("Anmeldung") || page_title.include?("Login")
        error_messages << "Page title still shows login page: #{page_title}"
      end
      
      # Extrahiere alle Text-Inhalte aus dem Body für bessere Analyse
      all_text = login_doc.css("body").text.gsub(/\s+/, " ").strip[0..500]
      
      # Debug: Zeige einen Teil des HTML-Body und Formular-Felder
      Rails.logger.error "Login failed - Response analysis:"
      Rails.logger.error "  Status: #{login_res.code}"
      Rails.logger.error "  Title: #{page_title}"
      Rails.logger.error "  Form fields found: #{login_doc.css('form input').map { |i| i['name'] }.compact.join(', ')}"
      Rails.logger.error "  Body text preview: #{all_text}"
      
      # Prüfe ob das Formular noch vorhanden ist und welche Felder es hat
      forms = login_doc.css("form")
      if forms.any?
        forms.each do |form|
          Rails.logger.error "  Form action: #{form['action']}, method: #{form['method']}"
          form.css("input").each do |input|
            Rails.logger.error "    Input: name=#{input['name']}, type=#{input['type']}, value=#{input['value']&.[](0..20)}"
          end
        end
      end
      
      if error_messages.any?
        raise "Login failed: #{error_messages.uniq.join('; ')}"
      else
        # Prüfe ob es vielleicht ein Redirect gibt, den wir verpasst haben
        if login_res.is_a?(Net::HTTPRedirection)
          raise "Login failed: Got redirect to #{login_res['location']} - might need to follow redirect"
        else
          raise "Login failed: Still showing login page. Check username/password. Response status: #{login_res.code}, Body length: #{login_res.body.length}. Form fields: #{login_doc.css('form input').map { |i| i['name'] }.compact.join(', ')}"
        end
      end
    end

    # Abgelehnter Login (z. B. „Zu viele Fehlversuche") kommt als „checking..."-Zwischenseite
    # mit PHPSESSID-Cookies — nur für die Fehlermeldung; entschieden wird im Sanity-Check.
    cc_error = cc_login_error_message(login_doc)

    # Versuche Session-ID aus dem Set-Cookie Header zu extrahieren
    # WICHTIG: Wenn mehrere PHPSESSID cookies vorhanden sind, nutze den LETZTEN
    cookies = login_res.get_fields("set-cookie")
    if cookies
      # Sammle alle PHPSESSID-Werte
      phpsessid_values = []
      cookies.each do |cookie|
        cookie_match = cookie.match(/PHPSESSID=([a-f0-9]+)/i)
        if cookie_match
          phpsessid_values << cookie_match[1]
          Rails.logger.debug "Found PHPSESSID in cookie: #{cookie_match[1]}"
        elsif cookie.include?("PHPSESSID")
          Rails.logger.debug "Cookie contains PHPSESSID but format unclear: #{cookie}"
        end
      end
      
      # Nutze den LETZTEN PHPSESSID-Wert (der neueste/gültigste)
      if phpsessid_values.any?
        session_id = phpsessid_values.last
        if phpsessid_values.length > 1
          Rails.logger.warn "Multiple PHPSESSID values found: #{phpsessid_values.inspect}, using LAST: #{session_id}"
        else
          Rails.logger.debug "Found session ID: #{session_id}"
        end
      end
    end
    
    # Fallback: Verwende Session-ID vom ersten Request (wenn keine neue gesetzt wurde)
    unless session_id
      if initial_session_id
        session_id = initial_session_id
        Rails.logger.debug "Using initial session ID: #{session_id}"
      end
    end

    # Fallback: Versuche Session-ID aus JavaScript im HTML zu extrahieren
    unless session_id
      login_doc = Nokogiri::HTML(login_res.body)
      # Verschiedene Patterns für Session-ID im JavaScript
      patterns = [
        /PHPSESSID['"]?\s*[:=]\s*['"]([a-f0-9]+)['"]/i,
        /PHPSESSID=([a-f0-9]+)/i,
        /session[_-]?id['"]?\s*[:=]\s*['"]([a-f0-9]+)['"]/i
      ]
      
      patterns.each do |pattern|
        session_match = login_doc.css("script").text.match(pattern)
        if session_match
          session_id = session_match[1]
          Rails.logger.debug "Found session ID in JavaScript: #{session_id}"
          break
        end
      end
    end

    # Fallback: Suche im gesamten HTML-Body
    unless session_id
      login_doc = Nokogiri::HTML(login_res.body)
      body_text = login_doc.text
      session_match = body_text.match(/PHPSESSID[=:]\s*([a-f0-9]{32,})/i)
      if session_match
        session_id = session_match[1]
        Rails.logger.debug "Found session ID in body text: #{session_id}"
      end
    end

    # Fallback: Prüfe ob Login erfolgreich war (vielleicht ist Session in URL oder Form)
    unless session_id
      login_doc = Nokogiri::HTML(login_res.body)
      # Prüfe ob es ein Formular mit verstecktem Session-Feld gibt
      session_input = login_doc.css("input[name*='session'], input[name*='PHPSESSID'], input[value*='PHPSESSID']").first
      if session_input
        session_id = session_input["value"]&.match(/([a-f0-9]{32,})/i)&.[](1)
        Rails.logger.debug "Found session ID in form input: #{session_id}" if session_id
      end
    end

    unless session_id
      # Debug-Informationen für Fehleranalyse
      debug_info = {
        status: login_res.code,
        message: login_res.message,
        set_cookie: login_res["set-cookie"],
        all_cookies: all_cookies,
        body_length: login_res.body.length,
        body_preview: login_res.body[0..500]
      }
      Rails.logger.error "Login response debug info: #{debug_info.inspect}"
      raise "Could not extract session ID from login response. Status: #{login_res.code}, Set-Cookie: #{login_res['set-cookie'] || '(none)'}, All cookies: #{all_cookies.inspect}, Response body length: #{login_res.body.length}"
    end

    # Plan 21-13 T2 (D-21-13-H): Anti-Silent-Failure Sedo-Parking-Detection
    verify_clubcloud_reachable!(region_cc, session_id, cc_error: cc_error)

    if persist_global
      Setting.key_set_value("session_id", session_id)
      Setting.key_set_value("session_login_time", Time.now.to_f.to_s) # Track login time
    end
    Rails.logger.info "Successfully logged in to ClubCloud, session_id: #{session_id}"
    session_id
  end

  # Plan 21-13 T2 (D-21-13-H + D-21-13-I): Anti-Silent-Failure-Detection.
  # ClubCloud kann eine fake-PHPSESSID-Cookie von einer IONOS/Sedo-Domain-
  # Parking-Page zurückgeben wenn die Tenant-Subdomain abgelaufen/inaktiv
  # ist. Bisher denkt der Code "Login OK" (HTTP 2xx + Cookie da), alle
  # Scrape-POSTs landen auf 404-Parking-Pages, der Parser findet 0 Records,
  # KEIN Fehler. Aufgespürt 2026-05-28 nach Wochen silent-failure.
  #
  # Fix: Nach Login-Success zusätzlicher GET auf /admin/verband.php (bekannter
  # echter Admin-Endpoint). Wenn Response 200 + Body NICHT von Sedo/IONOS
  # geparkt → echte ClubCloud reachable. Sonst raise mit Hinweis auf
  # Plan-21-12-Seed-Pattern für base_url-Aktualisierung.
  #
  # 2026-09-15: Ein abgelehnter Login liefert trotzdem PHPSESSID-Cookies; verband.php zeigt dann
  # nur den Auto-Logout-Stub („Club Cloud: LOGIN-BEREICH"). Bisher galt das als Erfolg → jeder
  # Folge-Call lief in den Stub, und jede Recovery machte einen weiteren Login-Versuch (hält eine
  # CC-Sperre am Leben). Stub + CC-Meldung (cc_error, siehe cc_login_error_message) → raise.
  def self.verify_clubcloud_reachable!(region_cc, session_id, cc_error: nil)
    sanity_uri = URI(region_cc.base_url.chomp("/") + "/admin/verband.php")
    sanity_http = Net::HTTP.new(sanity_uri.host, sanity_uri.port)
    sanity_http.use_ssl = true
    sanity_http.verify_mode = Carambus.ssl_verify_mode
    sanity_http.read_timeout = 15
    sanity_http.open_timeout = 10

    sanity_req = Net::HTTP::Get.new(sanity_uri.request_uri)
    sanity_req["cookie"] = "PHPSESSID=#{session_id}"
    sanity_req["User-Agent"] = "Mozilla/5.0 (compatible; Carambus/1.0)"
    sanity_res = sanity_http.request(sanity_req)

    if sanity_res.code != "200"
      raise "ClubCloud Login succeeded (session_id received) but /admin/verband.php returned HTTP #{sanity_res.code}. base_url may be stale: #{region_cc.base_url}"
    end

    if sanity_res.body.include?("sedoparking") || sanity_res.body.include?("IONOSParking")
      raise "ClubCloud Login succeeded but /admin/verband.php is a Domain-Parking-Page (Sedo/IONOS detected). Tenant-Subdomain may have changed; check ClubCloud-Public-Login-Link and update RegionCc[#{region_cc.region&.shortname}].base_url + seed db/seeds/region_cc_base_urls.rb (Plan 21-12 pattern). Current base_url: #{region_cc.base_url}"
    end

    if McpServer::CcSession.session_expired?(sanity_res.body.to_s)
      # Ohne CC-Meldung nicht eindeutig (per-User-Account evtl. ohne Verbandsrechte) → nur Warnung.
      raise "ClubCloud-Login abgelehnt: #{cc_error}" if cc_error.present?
      Rails.logger.warn "[Setting.verify_clubcloud_reachable!] admin/verband.php zeigt nach dem Login den LOGIN-BEREICH — Session evtl. nicht angemeldet"
    end

    Rails.logger.info "[Plan 21-13 T2] Sedo-Detection passed for #{region_cc.base_url} — admin/verband.php reachable + real content"
  end

  # checkUser.php antwortet bei abgelehntem Login mit einer „checking..."-Zwischenseite, die die
  # CC-Meldung als hidden errMsg/errMsgNew per JS an ../index.php weiterreicht
  # (live 2026-09-15: „Abbruch: Zu viele Fehlversuche bei der Anmeldung. …"). nil wenn keine Meldung.
  def self.cc_login_error_message(doc)
    doc.css('input[name="errMsg"], input[name="errMsgNew"]')
      .map { |input| Nokogiri::HTML.fragment(input["value"].to_s).text.strip }
      .find(&:present?)
  end

  def self.logoff_from_cc
    opts = RegionCcAction.context_opts_from_environment
    region = Region.find_by(shortname: opts[:context].upcase)
    raise "Region not found for context: #{opts[:context]}" unless region

    region_cc = region.region_cc
    raise "RegionCc not found for region: #{region.shortname}" unless region_cc

    session_id = opts[:session_id] || Setting.key_get_value("session_id")
    unless session_id
      Rails.logger.warn "No session ID found, already logged off?"
      return true
    end

    # Logoff direkt senden (ohne post_cc, da logoff nicht in PATH_MAP ist)
    url = region_cc.base_url + "/index.php"
    uri = URI(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.verify_mode = Carambus.ssl_verify_mode
    req = Net::HTTP::Post.new(uri.request_uri)
    req["cookie"] = "PHPSESSID=#{session_id}"
    req["Content-Type"] = "application/x-www-form-urlencoded"
    req["referer"] = url
    req.set_form_data(logoff: "ABMELDEN")
    res = http.request(req)

    Setting.key_delete("session_id")
    if res&.message == "OK"
      Rails.logger.info "Successfully logged off from ClubCloud"
      true
    else
      Rails.logger.warn "Logoff response: #{res&.message}"
      true # Auch bei Fehler als erfolgreich betrachten (Session wird gelöscht)
    end
  end

  # Prüft, ob die aktuelle Session noch gültig ist
  # Ruft die index.php auf und prüft, ob wir noch eingeloggt sind
  def self.validate_session(session_id = nil)
    return false unless session_id.present? || Setting.key_get_value("session_id").present?
    
    session_id ||= Setting.key_get_value("session_id")
    opts = RegionCcAction.context_opts_from_environment
    region = Region.find_by(shortname: opts[:context].upcase)
    return false unless region&.region_cc&.base_url.present?

    region_cc = region.region_cc
    
    # Rufe index.php mit Session-Cookie auf
    # Wenn eingeloggt: Zeigt Admin-Bereich oder redirect zu Admin
    # Wenn nicht eingeloggt: Zeigt Login-Form
    url = region_cc.base_url + "/index.php"
    uri = URI(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.verify_mode = Carambus.ssl_verify_mode
    http.read_timeout = 10
    http.open_timeout = 5
    
    req = Net::HTTP::Get.new(uri.request_uri)
    req["cookie"] = "PHPSESSID=#{session_id}"
    res = http.request(req)
    
    # Bei Erfolg: Prüfe ob Login-Form vorhanden
    if res.is_a?(Net::HTTPSuccess)
      doc = Nokogiri::HTML(res.body)
      # Prüfe ob Login-Formular vorhanden (= nicht eingeloggt)
      has_login_form = doc.css("input[name='call_police']").any? || 
                       doc.css("input[name='loginUser']").any? ||
                       doc.css("title").text.include?("Anmeldung")
      
      if has_login_form
        Rails.logger.debug "Session invalid: Login form detected"
        return false
      end
      
      Rails.logger.debug "Session valid: No login form, appears to be logged in"
      return true
    end
    
    # Bei Redirect oder anderen Responses: Als gültig betrachten (optimistisch)
    # Wenn Session ungültig ist, wird der nächste Request es zeigen
    Rails.logger.debug "Session validation optimistic: #{res.class} #{res.code}"
    true
  rescue StandardError => e
    Rails.logger.error "Error validating session: #{e.message}"
    # Bei Fehler: Als gültig betrachten (optimistisch)
    # Besser einmal zu viel versuchen als zu früh aufgeben
    true
  end

  # Login mit automatischem Logout-Retry bei Fehler
  # Wenn Login fehlschlägt, wird erst ein Logout versucht, dann erneut Login
  def self.login_with_retry(max_retries: 1)
    attempt = 0
    last_error = nil
    
    # Immer zuerst versuchen auszuloggen, um bestehende Sessions zu beenden
    # (z.B. wenn noch im Browser eingeloggt)
    Rails.logger.info "[login_with_retry] Attempting logout before login to clear any existing sessions..."
    begin
      logoff_from_cc
      sleep 0.1 # Sehr kurze Pause nach Logout (0.1s statt 1s)
    rescue StandardError => logout_error
      Rails.logger.warn "[login_with_retry] Initial logout failed (continuing anyway): #{logout_error.message}"
    end
    
    loop do
      attempt += 1
      
      begin
        Rails.logger.info "[login_with_retry] Attempt #{attempt}/#{max_retries + 1}"
        session_id = login_to_cc
        
        # Login war erfolgreich wenn wir eine Session-ID haben
        Rails.logger.info "[login_with_retry] Login successful, session_id: #{session_id}"
        return session_id
        
      rescue StandardError => e
        last_error = e
        Rails.logger.error "[login_with_retry] Login attempt #{attempt} failed: #{e.message}"
        
        if attempt <= max_retries
          Rails.logger.info "[login_with_retry] Attempting logout before retry..."
          begin
            logoff_from_cc
            sleep 0.1 # Sehr kurze Pause nach Logout (0.1s statt 1s)
          rescue StandardError => logout_error
            Rails.logger.warn "[login_with_retry] Logout failed (continuing anyway): #{logout_error.message}"
          end
        else
          Rails.logger.error "[login_with_retry] Max retries (#{max_retries}) reached, giving up"
          raise last_error
        end
      end
    end
  end

  # Stellt sicher, dass wir eingeloggt sind (mit Session-Validierung)
  # Ruft login_with_retry auf wenn nötig
  def self.ensure_logged_in
    session_id = Setting.key_get_value("session_id")
    
    # Wenn keine Session vorhanden: Login
    unless session_id.present?
      Rails.logger.info "[ensure_logged_in] No session found, logging in..."
      return login_with_retry
    end
    
    # Session vorhanden: Validiere sie
    if validate_session(session_id)
      Rails.logger.debug "[ensure_logged_in] Existing session is valid"
      return session_id
    end
    
    # Session ungültig: Logout + Login
    Rails.logger.info "[ensure_logged_in] Session invalid, re-logging in..."
    begin
      logoff_from_cc
    rescue StandardError => e
      Rails.logger.warn "[ensure_logged_in] Logout failed (continuing): #{e.message}"
    end
    
    login_with_retry
  end

  # Mappt game.gname (z.B. "group1:1-2", "Runde 1", "Finale") zu einem ClubCloud-Gruppennamen
  # Mappt Carambus game.gname zu ClubCloud-Gruppennamen
  # 
  # Beispiele:
  #   "group1:1-2" → "Gruppe A"
  #   "Gruppe 1" → "Gruppe A"
  #   "Platz 5-6" → "Spiel um Platz 5"
  #   "hf1" → "Halbfinale"
  #
  # Die Mapping-Regeln werden in dieser Reihenfolge angewendet:
  # 1. Direkte Mappings (exakte Übereinstimmung oder Pattern)
  # 2. Gruppenextraktion (group1, group2, etc. → Gruppe A, B, C, ...)
  # 3. Platzierungsspiele (Platz X-Y → Spiel um Platz X)
  # 4. Fallback auf nil (mit Warnung)
  def self.map_game_gname_to_cc_group_name(gname)
    return nil unless gname.present?

    # Normalisiere gname (trim whitespace)
    normalized = gname.strip

    # === DIREKTE MAPPINGS ===
    # Format: Carambus-Pattern => ClubCloud-Name
    direct_mappings = {
      # Gruppen (numerical to alphabetic)
      /^group1[:\/]/i => "Gruppe A",
      /^Gruppe 1$/i => "Gruppe A",
      /^group2[:\/]/i => "Gruppe B", 
      /^Gruppe 2$/i => "Gruppe B",
      /^group3[:\/]/i => "Gruppe C",
      /^Gruppe 3$/i => "Gruppe C",
      /^group4[:\/]/i => "Gruppe D",
      /^Gruppe 4$/i => "Gruppe D",
      /^group5[:\/]/i => "Gruppe E",
      /^Gruppe 5$/i => "Gruppe E",
      /^group6[:\/]/i => "Gruppe F",
      /^Gruppe 6$/i => "Gruppe F",
      
      # Halbfinale
      /^hf1$/i => "Halbfinale",
      /^hf2$/i => "Halbfinale",
      /^Halbfinale\s*1?$/i => "Halbfinale",
      
      # Finale
      /^fin$/i => "Finale",
      /^Finale$/i => "Finale",
      /^Endspiel$/i => "Finale",
      
      # Platzierungsspiele
      /^Platz\s*3[-\/]4$/i => "Spiel um Platz 3",
      /^p<3-4>$/i => "Spiel um Platz 3",
      /^Platz\s*5[-\/]6$/i => "Spiel um Platz 5",
      /^p<5-6>$/i => "Spiel um Platz 5",
      /^Platz\s*7[-\/]8$/i => "Spiel um Platz 7",
      /^p<7-8>$/i => "Spiel um Platz 7",
      /^Platz\s*9[-\/]10$/i => "Spiel um Platz 9",
      /^p<9-10>$/i => "Spiel um Platz 9",
      /^Platz\s*11[-\/]12$/i => "Spiel um Platz 11",
      /^p<11-12>$/i => "Spiel um Platz 11",
      /^Platz\s*13[-\/]14$/i => "Spiel um Platz 13",
      /^p<13-14>$/i => "Spiel um Platz 13",

      # Plan 35-02: KO-Stufen unterhalb des Halbfinales. Sie fehlten bisher komplett — 68 der 116
      # TournamentPlans fuehren solche Keys (alle KO_*/DKO_*, EK11, EK12, Biathlon16). Ohne sie
      # meldete der Sender diese Spiele gar nicht (game_result_reporter.rb:84, bewusst ohne
      # Fallback) und der Empfaenger haette sie abgewiesen — ein stiller Datenverlust-Pfad.
      #
      # Die Benennung folgt Game::RANKING_KEY_PATTERNS (game.rb:244-265), NICHT einer eigenen
      # Lesart: dort heisst 16f "1/16 Finale" und nicht "Sechzehntelfinale". Zwei Namen fuer
      # dasselbe Spiel in Anzeige und Ergebnisannahme waeren eine Fehlerquelle.
      #
      # `vf` (Viertelfinale) und `af` (Achtelfinale) kommen in ExecutorParams und in
      # party_monitor/result_processor.rb:227-240 vor, fehlen aber in RANKING_KEY_PATTERNS —
      # sie werden hier auf denselben Namen wie `qf` bzw. `8f` abgebildet.
      /^(?:qf|vf)\d*$/i => "Viertelfinale",
      /^(?:8f|af)\d*$/i => "Achtelfinale",
      /^16f\d*$/i => "1/16 Finale",
      /^32f\d*$/i => "1/32 Finale",
      /^64f\d*$/i => "1/64 Finale",
      /^Viertelfinale$/i => "Viertelfinale",
      /^Achtelfinale$/i => "Achtelfinale"
    }

    # Versuche direkte Mappings
    direct_mappings.each do |pattern, cc_name|
      if pattern.is_a?(Regexp)
        return cc_name if pattern.match?(normalized)
      elsif pattern.is_a?(String)
        return cc_name if normalized.casecmp(pattern).zero?
      end
    end

    # === DYNAMISCHE GRUPPENEXTRAKTION ===
    # Extrahiere Gruppennummer aus verschiedenen Formaten
    # group1, group2, Gruppe 1, etc.
    #
    # Plan 35-02: Die Schreibweise "Gruppe 7" traf hier bisher NICHT — nach "group" folgt in
    # "Gruppe" ein "e", nicht die Ziffer. Ueber "Gruppe 6" hinaus lieferte die Methode deshalb nil,
    # obwohl "Gruppe G"/"Gruppe H" real vorkommen (899 Spiele in der Dev-DB).
    if (m = normalized.match(/(?:group|Gruppe\s*)(\d+)/i))
      group_no = m[1].to_i
      # Mappe Nummer zu Buchstabe: 1→A, 2→B, 3→C, ...
      if group_no >= 1 && group_no <= 26
        letter = ('A'.ord + group_no - 1).chr
        return "Gruppe #{letter}"
      end
    end

    # === DYNAMISCHE DOPPEL-KO-RUNDEN ===
    # Plan 35-02: w<runde>.<partie> / l<runde>.<partie> aus den DKO-Plaenen. Die Vereinfachung ist
    # wie ueberall viele-zu-eins: die Partie-Nummer faellt weg, die Runde traegt den Namen.
    # Formulierung wie in Game::RANKING_KEY_PATTERNS (game.rb:255-256).
    if (m = normalized.match(/^w(\d+)\.(\d+)$/i))
      return "#{m[1]}. Gewinnerrunde"
    end
    if (m = normalized.match(/^l(\d+)\.(\d+)$/i))
      return "#{m[1]}. Verliererrunde"
    end

    # === DYNAMISCHE PLATZIERUNGSSPIELE ===
    # Extrahiere Platzierungen: "Platz 5-6", "p<5-6>", etc.
    # Plan 35-02: zusaetzlich die Doppelpunkt-Notation "p<3..4>", die
    # party_monitor/result_processor.rb:227-240 als gueltige Form fuehrt.
    if (m = normalized.match(/(?:Platz|p<)\s*(\d+)(?:\.\.|[-\/])(\d+)>?/i))
      place1 = m[1].to_i
      place2 = m[2].to_i
      lower_place = [place1, place2].min
      return "Spiel um Platz #{lower_place}"
    end

    # === FALLBACK ===
    # Wenn nichts gefunden, gib nil zurück und logge Warnung
    Rails.logger.warn "[map_game_gname_to_cc_group_name] Could not map '#{gname}' to ClubCloud group name"
    nil
  end

  # Findet die groupItemId direkt aus game.gname
  # Verwendet tournament.group_cc.data["positions"]
  def self.find_group_item_id_from_gname(game_gname, tournament = nil)
    return nil unless game_gname.present? && tournament.present?

    tournament_cc = tournament.tournament_cc
    return nil unless tournament_cc.present?

    group_cc = tournament_cc.group_cc
    return nil unless group_cc.present?

    # Prüfe ob group_cc.data["positions"] existiert
    positions_data = group_cc.data
    positions = positions_data.is_a?(String) ? JSON.parse(positions_data) : positions_data
    positions = positions["positions"] if positions.is_a?(Hash) && positions["positions"].present?

    return nil unless positions.is_a?(Hash)

    # Mappe game.gname zu CC-Gruppennamen
    cc_group_name = map_game_gname_to_cc_group_name(game_gname)
    return nil unless cc_group_name.present?

    # Suche nach dem Gruppennamen in positions
    positions.each do |group_item_id, name|
      return group_item_id.to_i if name == cc_group_name || name.include?(cc_group_name) || cc_group_name.include?(name)
    end

    Rails.logger.warn "Could not find groupItemId for game.gname '#{game_gname}' (mapped to '#{cc_group_name}') in tournament_cc[#{tournament_cc.id}]"
    nil
  end

  # Findet die groupItemId für einen ClubCloud-Gruppennamen
  # Sucht zuerst in tournament_monitor.data["cc_group_mapping"]["positions"] (lokal, nicht geschützt)
  # Fallback: tournament.tournament_cc.group_cc.data["positions"] (nur auf API-Server)
  def self.find_group_item_id(tournament, cc_group_name)
    return nil unless cc_group_name.present? && tournament.present?

    positions = nil
    
    # Primär: Suche in tournament_monitor.data (funktioniert auf lokalen Servern)
    tournament_monitor = tournament.tournament_monitor
    if tournament_monitor.present? && tournament_monitor.data["cc_group_mapping"].present?
      mapping_data = tournament_monitor.data["cc_group_mapping"]
      positions = mapping_data["positions"] if mapping_data.is_a?(Hash)
      Rails.logger.debug "[find_group_item_id] Using positions from tournament_monitor.data (#{positions&.count || 0} entries)"
    end
    
    # Fallback: Suche in tournament_cc.group_cc.data (alte Methode, nur auf API-Server)
    unless positions.present?
      tournament_cc = tournament.tournament_cc
      if tournament_cc.present? && tournament_cc.group_cc.present?
        group_cc = tournament_cc.group_cc
        positions_data = group_cc.data
        positions = positions_data.is_a?(String) ? JSON.parse(positions_data) : positions_data
        positions = positions["positions"] if positions.is_a?(Hash) && positions["positions"].present?
        Rails.logger.debug "[find_group_item_id] Using positions from group_cc.data (#{positions&.count || 0} entries)"
      end
    end

    unless positions.is_a?(Hash) && positions.present?
      Rails.logger.warn "[find_group_item_id] No positions found for tournament[#{tournament.id}]"
      return nil
    end

    # Suche nach dem Gruppennamen in positions
    positions.each do |group_item_id, name|
      if name == cc_group_name || name.include?(cc_group_name) || cc_group_name.include?(name)
        Rails.logger.debug "[find_group_item_id] Found match: '#{cc_group_name}' -> groupItemId #{group_item_id} (#{name})"
        return group_item_id.to_i
      end
    end

    Rails.logger.warn "[find_group_item_id] Could not find groupItemId for group name '#{cc_group_name}' in available positions: #{positions.keys.map { |k| "#{k}=>#{positions[k]}" }.join(', ')}"
    nil
  end

  # Trägt ein Spiel automatisch in die ClubCloud ein
  # Returns: { success: true/false, error: nil/"error message", skipped: true/false }
  # Plan 24-01 (2026-09-23): nimmt wahlweise einen TableMonitor ODER direkt ein Game.
  #
  # Ein abgeloestes Spiel (Tisch schon neu besetzt) hat keinen TableMonitor mehr — eine
  # Korrektur daran soll die ClubCloud trotzdem erreichen. Die Methode haengt nur an DREI
  # Stellen am TableMonitor: Praesenzpruefung, Ableitung des Games und `ba_results`. Alles
  # andere arbeitet ohnehin am Game, deshalb genuegt hier ein zweiter Eingang.
  # Bestehende Aufrufer uebergeben weiter einen TableMonitor und verhalten sich unveraendert.
  def self.upload_game_to_cc(table_monitor, game: nil)
    game ||= table_monitor&.game
    unless game.present?
      return { success: false, error: "No game (neither table_monitor nor game given)", skipped: false }
    end

    tournament = game.tournament
    return { success: false, error: "No tournament", skipped: false } unless tournament.present?

    tournament_cc = tournament.tournament_cc
    return { success: false, error: "No tournament_cc configuration", skipped: false } unless tournament_cc.present?

    # SCHUTZ: Prüfe ob Spiel bereits hochgeladen wurde oder wird
    # WICHTIG: Check + Markierung müssen atomar sein (mit DB-Lock)
    #
    # Gesperrt wird nur DERSELBE Upload (gleicher Fingerabdruck aus Ergebnis und Spielern)
    # innerhalb von 5 Minuten — eine Korrektur mit geändertem Ergebnis muss sofort durch
    # (bc-wedel 2026-12-06: Korrektur 57 s nach dem Erst-Upload). Bis dahin griff die Sperre
    # nie: Game#data liefert eine Kopie, `data[...] = ` darauf war ein No-op (fallstricke.de.md).
    fingerprint = cc_upload_fingerprint(table_monitor&.data&.dig("ba_results") || game.data["ba_results"], game)
    upload_allowed = false
    Game.transaction do
      # WITH LOCK verhindert Race Condition (pessimistic locking)
      game_locked = Game.lock.find(game.id)
      marker = game_locked.data

      uploaded_at = begin
        Time.zone.parse(marker["cc_uploaded_at"].to_s)
      rescue ArgumentError
        nil
      end
      if uploaded_at && uploaded_at > 5.minutes.ago && marker["cc_upload_fingerprint"] == fingerprint
        Rails.logger.info "[CC-Upload] ⊘ Skipping game[#{game.id}] - same result already uploaded at #{uploaded_at.strftime("%H:%M:%S")}"
      else
        Rails.logger.info "[CC-Upload] Re-uploading game[#{game.id}] (previous upload: #{uploaded_at})" if uploaded_at
        upload_allowed = true
        # Markiere Spiel SOFORT als "wird hochgeladen" (Race Condition Protection)
        update_cc_upload_marker(game_locked, {
          "cc_uploaded_at" => Time.current.iso8601,
          "cc_upload_fingerprint" => fingerprint,
          "cc_upload_in_progress" => true
        })
        Rails.logger.debug "[CC-Upload] Marked game[#{game.id}] as upload in progress (locked)"
      end
    end
    
    # Wenn Upload nicht erlaubt (bereits hochgeladen), return sofort
    return { success: true, error: nil, skipped: true } unless upload_allowed
    
    # Reload game nach Lock-Release
    game.reload

    # Prüfe ob TournamentCc konfiguriert ist
    region = tournament.organizer
    return { success: false, error: "No region/organizer" } unless region.present?

    region_cc = region.region_cc
    return { success: false, error: "No region_cc configuration" } unless region_cc.present?
    
    # Ensure we have the correct admin URL (auto-discover if needed)
    region_cc.ensure_admin_base_url!
    return { success: false, error: "No region_cc.base_url" } unless region_cc.base_url.present?

    # Stelle sicher, dass wir eingeloggt sind (mit Session-Validierung)
    begin
      session_id = Setting.ensure_logged_in
    rescue StandardError => e
      error_msg = "ClubCloud login failed: #{e.message}"
      Rails.logger.error "[CC-Upload] #{error_msg}"
      log_cc_upload_error(tournament, game, error_msg)
      return { success: false, error: error_msg }
    end

    # Extrahiere Spieldaten
    ba_results = table_monitor&.data&.dig("ba_results") || game.data["ba_results"]
    unless ba_results.present?
      error_msg = "No game results (ba_results) found"
      Rails.logger.warn "[CC-Upload] #{error_msg} for game[#{game.id}]"
      return { success: false, error: error_msg }
    end

    # Strategie: 
    # 1. Mappe game.gname zu ClubCloud-Gruppenname
    # 2. Suche nach groupItemId in tournament.group_cc.data["positions"]
    
    # Schritt 1: Mapping
    cc_group_name = map_game_gname_to_cc_group_name(game.gname)
    unless cc_group_name.present?
      error_msg = "Gruppe '#{game.gname}' konnte nicht zu ClubCloud-Gruppenname gemappt werden"
      Rails.logger.warn "[CC-Upload] #{error_msg} for game[#{game.id}]"
      log_cc_upload_error(tournament, game, error_msg)
      return { success: false, error: error_msg }
    end
    
    # Schritt 2: Finde groupItemId in ClubCloud
    group_item_id = find_group_item_id(tournament, cc_group_name)
    
    # Wenn Gruppe nicht gefunden: Versuche Mapping neu zu scrapen (einmalig)
    unless group_item_id
      Rails.logger.info "[CC-Upload] Gruppe '#{cc_group_name}' nicht gefunden, versuche Mapping neu zu scrapen..."
      
      begin
        # Re-scrape group mapping (für neue Gruppen wie Platzierungsspiele)
        # WICHTIG: Gebe die aktuelle session_id weiter, damit kein neues Login gemacht wird!
        opts = RegionCcAction.get_base_opts_from_environment
        opts[:session_id] = session_id
        tournament_cc.prepare_group_mapping(opts)
        
        # Versuche erneut groupItemId zu finden
        group_item_id = find_group_item_id(tournament, cc_group_name)
        
        if group_item_id
          Rails.logger.info "[CC-Upload] ✓ Gruppe '#{cc_group_name}' nach Re-Scraping gefunden (groupItemId: #{group_item_id})"
        else
          error_msg = "Gruppe '#{game.gname}' (gemappt zu '#{cc_group_name}') wurde nicht in ClubCloud-Turnier gefunden (auch nach Re-Scraping)"
          
          # INFO statt WARN für Platzierungsspiele - diese existieren manchmal erst später
          if game.gname.match?(/^p<[\d\.\-]+>/)
            Rails.logger.info "[CC-Upload] ⓘ #{error_msg} for game[#{game.id}] - Platzierungsspiel möglicherweise noch nicht in ClubCloud angelegt"
          else
            Rails.logger.warn "[CC-Upload] #{error_msg} for game[#{game.id}]"
            log_cc_upload_error(tournament, game, error_msg)
          end
          return { success: false, error: error_msg }
        end
      rescue StandardError => e
        error_msg = "Fehler beim Re-Scraping: #{e.message}"
        Rails.logger.error "[CC-Upload] #{error_msg}"
        log_cc_upload_error(tournament, game, error_msg)
        return { success: false, error: error_msg }
      end
    end

    # Hole Spieler
    gp1 = game.game_participations.where(role: %w[playera Heim]).first
    gp2 = game.game_participations.where(role: %w[playerb Gast]).first
    unless gp1.present? && gp2.present?
      error_msg = "Game participations incomplete"
      return { success: false, error: error_msg }
    end

    player1 = gp1.player
    player2 = gp2.player
    
    # DRY RUN MODE für Development Environment
    if Rails.env.development?
      Rails.logger.info "=" * 80
      Rails.logger.info "[CC-Upload] 🧪 DRY RUN MODE (Development Environment)"
      Rails.logger.info "[CC-Upload] ⚠️  NO ACTUAL UPLOAD TO CLUBCLOUD WILL BE PERFORMED"
      Rails.logger.info "=" * 80
      Rails.logger.info "[CC-Upload] Would upload game[#{game.id}]:"
      Rails.logger.info "[CC-Upload]   Tournament: #{tournament.title}"
      Rails.logger.info "[CC-Upload]   Group: #{game.gname} → #{cc_group_name}"
      Rails.logger.info "[CC-Upload]   GroupItemId: #{group_item_id}"
      Rails.logger.info "[CC-Upload]   Player 1: #{player1&.name} (DBU: #{player1&.dbu_nr})"
      Rails.logger.info "[CC-Upload]   Player 2: #{player2&.name} (DBU: #{player2&.dbu_nr})" if player2.present?
      Rails.logger.info "[CC-Upload]   Results:"
      Rails.logger.info "[CC-Upload]     - Player 1: #{ba_results['Ergebnis1']} balls, #{ba_results['Aufnahmen1']} innings, HS: #{ba_results['Höchstserie1']}"
      Rails.logger.info "[CC-Upload]     - Player 2: #{ba_results['Ergebnis2']} balls, #{ba_results['Aufnahmen2']} innings, HS: #{ba_results['Höchstserie2']}" if player2.present?
      Rails.logger.info "[CC-Upload]   URL: #{region_cc.base_url}/admin/einzel/meisterschaft/createErgebnisSave.php"
      Rails.logger.info "=" * 80
      
      # Markiere Spiel als erfolgreich hochgeladen (auch im Dry Run)
      update_cc_upload_marker(game.reload, remove: %w[cc_upload_in_progress])
      clear_cc_upload_error(tournament, game)
      
      return { success: true, error: nil, skipped: false, dry_run: true }
    end
    
    unless player1.present? && player2.present?
      error_msg = "Players not found"
      return { success: false, error: error_msg }
    end

    # Hole ClubCloud-IDs (cc_id oder ba_id als Fallback)
    sportler_one_id = player1.cc_id || player1.ba_id
    sportler_two_id = player2.cc_id || player2.ba_id
    unless sportler_one_id.present? && sportler_two_id.present?
      error_msg = "Spieler #{player1.name} oder #{player2.name} nicht in ClubCloud registriert (keine cc_id/ba_id)"
      Rails.logger.warn "[CC-Upload] #{error_msg} for game[#{game.id}]"
      log_cc_upload_error(tournament, game, error_msg)
      return { success: false, error: error_msg }
    end

    # Extrahiere Spieldaten
    partie_number = ba_results["Partie"] || game.seqno || 1
    set_number = ba_results["SetNo"] || 1
    homescore = ba_results["Ergebnis1"] || gp1.result || 0
    visitorscore = ba_results["Ergebnis2"] || gp2.result || 0
    homeinning = ba_results["Aufnahmen1"] || gp1.innings || 0
    visitorinning = ba_results["Aufnahmen2"] || gp2.innings || 0
    homebreak = ba_results["Höchstserie1"] || gp1.hs || 0
    visitorbreak = ba_results["Höchstserie2"] || gp2.hs || 0

    # Hole Tournament-Parameter
    branch_cc = tournament_cc.branch_cc
    return false unless branch_cc.present?

    # Erstelle Formular-Daten
    form_data = {
      fedId: region.cc_id,
      branchId: branch_cc.cc_id,
      disciplinId: "*",
      season: tournament.season.name,
      catId: "*",
      meisterTypeId: tournament_cc.championship_type_cc&.cc_id || "",
      meisterschaftsId: tournament_cc.cc_id,
      teilnehmerId: "*",
      groupItemId: group_item_id,
      partieNumber: partie_number.to_s,
      setNumber: set_number.to_s,
      sportlerOne: sportler_one_id.to_s,
      sportlerTwo: sportler_two_id.to_s,
      homescore: homescore.to_s,
      visitorscore: visitorscore.to_s,
      homeinning: homeinning.to_s,
      visitorinning: visitorinning.to_s,
      homebreak: homebreak.to_s,
      visitorbreak: visitorbreak.to_s
    }

    # Ein schon vorhandener Eintrag dieses Spiels (Erst-Upload vor einer Korrektur) wird ERSETZT:
    # createErgebnisSave legt sonst eine zweite Zeile an (bc-wedel 2026-12-06, Game 50017884 —
    # einmal seitenverkehrt, einmal korrigiert). Die alten Einträge werden VOR dem Upload
    # gesucht und erst NACH dessen Erfolg gelöscht — scheitert der Upload, bleibt der alte stehen.
    sets_to_play = (table_monitor&.data || game.data["tmp_results"] || {})["sets_to_play"].to_i
    old_cc_entries = if sets_to_play > 1
      # Die Ergebnisliste zeigt keine Satznummer — die Sätze einer Partie sind nicht unterscheidbar
      Rails.logger.info "[CC-Upload] ⓘ Mehrsatz-Partie game[#{game.id}]: vorhandene CC-Einträge werden nicht ersetzt"
      []
    else
      find_cc_result_entries(region_cc, form_data, session_id,
        group_name: cc_group_name, partie: partie_number, pass_ids: [sportler_one_id, sportler_two_id])
    end

    # Sende POST-Request an createErgebnisSave.php
    url = region_cc.base_url + "/admin/einzel/meisterschaft/createErgebnisSave.php"
    uri = URI(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    http.verify_mode = Carambus.ssl_verify_mode
    http.read_timeout = 30
    http.open_timeout = 10

    req = Net::HTTP::Post.new(uri.request_uri)
    req["Content-Type"] = "application/x-www-form-urlencoded"
    req["cookie"] = "PHPSESSID=#{session_id}"
    req["referer"] = region_cc.base_url + "/admin/einzel/meisterschaft/showErgebnisliste.php"
    req["User-Agent"] = "Mozilla/5.0 (compatible; Carambus/1.0)"
    req["Origin"] = region_cc.base_url
    req["Accept"] = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"

    req.set_form_data(form_data)
    res = http.request(req)

    if res.is_a?(Net::HTTPSuccess) || res.is_a?(Net::HTTPRedirection)
      Rails.logger.info "[CC-Upload] ✓ Successfully uploaded game[#{game.id}] (#{player1.name} vs #{player2.name}, #{game.gname}) to ClubCloud (Status: #{res.code})"
      
      # Markiere Spiel als erfolgreich hochgeladen (entferne "in_progress" Flag)
      update_cc_upload_marker(game.reload, remove: %w[cc_upload_in_progress])
      
      # Lösche vorherige Fehler für dieses Spiel
      clear_cc_upload_error(tournament, game)

      replaced = delete_cc_result_entries(region_cc, old_cc_entries, session_id, game)
      return { success: true, error: nil, skipped: false, replaced: replaced }
    else
      error_msg = "Upload fehlgeschlagen (HTTP #{res.code}: #{res.message})"
      Rails.logger.error "[CC-Upload] #{error_msg} for game[#{game.id}]"
      Rails.logger.error "[CC-Upload] Response body preview: #{res.body[0..500]}" if res.body.present?
      
      # Bei Fehler: Lösche Timestamp damit Retry möglich ist
      clear_upload_marker(game)
      log_cc_upload_error(tournament, game, error_msg)
      return { success: false, error: error_msg, skipped: false }
    end
  rescue StandardError => e
    error_msg = "Exception: #{e.message}"
    Rails.logger.error "[CC-Upload] #{error_msg} for game[#{game&.id}]"
    Rails.logger.error "[CC-Upload] Backtrace: #{e.backtrace.first(5).join("\n")}"
    
    # Bei Fehler: Lösche Timestamp damit Retry möglich ist
    clear_upload_marker(game) if game
    log_cc_upload_error(tournament, game, error_msg) if tournament && game
    { success: false, error: error_msg, skipped: false }
  end

  # Löscht Upload-Marker bei Fehler (damit Retry möglich ist)
  # Fingerabdruck eines Uploads: Ergebnis + Spieler. Gleich = derselbe Upload (Doppelauslösung),
  # verschieden = Korrektur.
  def self.cc_upload_fingerprint(ba_results, game)
    ba = (ba_results || {}).slice("Partie", "SetNo", "Ergebnis1", "Ergebnis2", "Aufnahmen1", "Aufnahmen2",
      "Höchstserie1", "Höchstserie2")
    players = game.game_participations.order(:role).pluck(:role, :player_id)
    Digest::SHA1.hexdigest([ba.sort, players].to_json)
  end

  # Upload-Markierung in game.data setzen/entfernen. Game#data liefert eine dekodierte KOPIE —
  # `game.data[...] = ` oder `game.data.delete` darauf wirkt nicht; nur Neuzuweisung speichert.
  def self.update_cc_upload_marker(game, set = {}, remove: [])
    h = game.data.merge(set)
    remove.each { |k| h.delete(k) }
    game.unprotected = true
    game.data = h
    game.save!
  ensure
    game.unprotected = false if game
  end

  # Liest die Ergebnisliste des Turniers in der CC und liefert die Einträge DIESES Spiels:
  # gleiche Gruppe, gleiche Partie, dieselben beiden Pass-Nummern (Reihenfolge egal — ein
  # seitenverkehrter Erst-Upload soll ja gerade ersetzt werden).
  # Fehler beim Lesen: leere Liste (dann bleibt es beim bisherigen Verhalten: nur anlegen).
  def self.find_cc_result_entries(region_cc, form_data, session_id, group_name:, partie:, pass_ids:)
    list_args = form_data.slice(:fedId, :branchId, :season, :catId, :meisterschaftsId, :teilnehmerId)
      .merge(disciplinId: "*", meisterTypeId: "*")
    # showErgebnisliste ist im PATH_MAP nicht als read-only markiert — armed nur für diesen Abruf
    res, doc = region_cc.post_cc_with_formdata("showErgebnisliste", list_args, {session_id: session_id, armed: true})
    unless res.is_a?(Net::HTTPSuccess) && doc
      Rails.logger.warn "[CC-Upload] Ergebnisliste nicht lesbar (#{res&.code}) — vorhandene Einträge werden nicht ersetzt"
      return []
    end
    cc_result_entries(doc, group_name: group_name, partie: partie, pass_ids: pass_ids)
  rescue => e
    Rails.logger.warn "[CC-Upload] Ergebnisliste nicht lesbar (#{e.message}) — vorhandene Einträge werden nicht ersetzt"
    []
  end

  # Zeilen der CC-Ergebnisliste (showErgebnisliste.php), die zu Gruppe/Partie/Spielern passen.
  # Spalten: Gruppe | Partie | Spieler 1 (Pass-Nr.) | Punkte | Spieler 2 (Pass-Nr.) | …; beide
  # Spielernamen verlinken auf showErgebnis.php?…&partieId=<CC-interne ID>.
  # Liefert [{partie_id:, params:}] — params sind genau die Felder, die der Lösch-Eimer der
  # Detailseite an deleteErgebnis.php schickt.
  def self.cc_result_entries(doc, group_name:, partie:, pass_ids:)
    doc = Nokogiri::HTML(doc) if doc.is_a?(String)
    wanted = pass_ids.map(&:to_s).sort
    doc.css("tr").filter_map do |tr|
      link = tr.css("> td a.cc_bluelink[href*='partieId=']").first
      next unless link

      cells = tr.css("> td")
      next unless cells[0]&.text&.strip == group_name.to_s && cells[1]&.text&.strip == partie.to_s
      next unless tr.text.scan(/Pass-Nr\.:[[:space:]]*(\d+)/).flatten.sort == wanted

      query = link["href"].to_s.split("?", 2)[1].to_s
      params = URI.decode_www_form(query).to_h.reject { |_k, v| v.blank? }
      {partie_id: params["partieId"], params: params}
    end.uniq { |e| e[:partie_id] }
  end

  # Löscht die übergebenen CC-Einträge (deleteErgebnis.php, wie der Eimer auf der Detailseite).
  # Liefert die Zahl der gelöschten Einträge; was nicht gelöscht werden konnte, landet in
  # tournament.data["cc_upload_errors"], damit die Dublette von Hand entfernt werden kann.
  def self.delete_cc_result_entries(region_cc, entries, session_id, game)
    entries.count do |entry|
      res, = region_cc.post_cc_with_formdata("deleteErgebnis",
        entry[:params].symbolize_keys.merge(referer: "/admin/einzel/meisterschaft/showErgebnis.php?"),
        {session_id: session_id, armed: true})
      ok = res.is_a?(Net::HTTPSuccess) || res.is_a?(Net::HTTPRedirection)
      if ok
        Rails.logger.info "[CC-Upload] ✓ alten CC-Eintrag partieId=#{entry[:partie_id]} für game[#{game.id}] gelöscht"
      else
        raise "HTTP #{res&.code}"
      end
      ok
    rescue => e
      msg = "Alter CC-Eintrag partieId=#{entry[:partie_id]} nicht gelöscht (#{e.message}) — Dublette bitte in der CC entfernen"
      Rails.logger.warn "[CC-Upload] #{msg} for game[#{game.id}]"
      log_cc_upload_error(game.tournament, game, msg)
      false
    end
  end

  def self.clear_upload_marker(game)
    return unless game.present?
    
    update_cc_upload_marker(game.reload, remove: %w[cc_uploaded_at cc_upload_fingerprint cc_upload_in_progress])
    Rails.logger.debug "[CC-Upload] Cleared upload marker for game[#{game.id}] (retry possible)"
  rescue StandardError => e
    Rails.logger.error "[CC-Upload] Failed to clear upload marker: #{e.message}"
  end

  # Loggt einen ClubCloud Upload-Fehler im Tournament.data für Admin-Feedback
  def self.log_cc_upload_error(tournament, game, error_message)
    return unless tournament && game
    
    tournament.reload
    tournament.unprotected = true
    
    cc_errors = tournament.data["cc_upload_errors"] || {}
    cc_errors[game.id.to_s] = {
      "timestamp" => Time.current.iso8601,
      "game_gname" => game.gname,
      "error" => error_message
    }
    
    tournament.data["cc_upload_errors"] = cc_errors
    tournament.data_will_change!
    tournament.save!
    tournament.unprotected = false
  rescue StandardError => e
    Rails.logger.error "[CC-Upload] Failed to log error: #{e.message}"
  end

  # Löscht einen ClubCloud Upload-Fehler nach erfolgreichem Upload
  def self.clear_cc_upload_error(tournament, game)
    return unless tournament && game
    
    tournament.reload
    cc_errors = tournament.data["cc_upload_errors"]
    return unless cc_errors.present? && cc_errors[game.id.to_s].present?
    
    tournament.unprotected = true
    cc_errors.delete(game.id.to_s)
    tournament.data["cc_upload_errors"] = cc_errors
    tournament.data_will_change!
    tournament.save!
    tournament.unprotected = false
  rescue StandardError => e
    Rails.logger.error "[CC-Upload] Failed to clear error: #{e.message}"
  end

  def self.key_set_value(k, v)
    return nil unless %w[session_id session_login_time last_version_id scenario_name].include?(k.to_s)
    Setting.transaction do
      inst = instance.reload
      hash = inst.data
      hash[k.to_s] = { v.class.name => v.to_s }
      inst.data_will_change!
      inst.update(data: hash)
    end
  end

  def self.get_keys
    Setting.instance.data.keys
  end

  def self.key_delete(k)
    Setting.transaction do
      inst = Setting.instance
      hash = inst.data
      hash.delete(k.to_s)
      inst.data_will_change!
      inst.update(data: hash)
    rescue StandardError
      return nil
    end
  end

  def self.key_get_value(k)
    return nil unless %w[session_id session_login_time last_version_id scenario_name].include?(k.to_s)
    inst = instance.reload
    hash = inst.data
    return nil unless hash[k.to_s].present?
    _type, val = inst.data[k.to_s].to_a.flatten
    val
  end

  # Plan 21-03 (2026-09-20): `self.get_carambus_api_token` entfernt.
  # Sie holte ein Auth0-Token fuer api.carambus.de und trug client_id und client_secret
  # im KLARTEXT — in einem oeffentlichen Repo. Ihr einziger Aufrufer (version.rb:457) war
  # seit Langem auskommentiert, und die drei Setting-Schluessel (carambus_api_token,
  # carambus_api_token_type, carambus_api_token_expire_at) wurden nirgends sonst gelesen:
  # toter Code mit lebendem Geheimnis.
  # Die Fingerprints beider Werte stehen in lib/credential_denylist.yml — die Baum-Wache
  # verhindert ihre Rueckkehr. Die Rotation bei Auth0 liegt beim Betreiber.
end
