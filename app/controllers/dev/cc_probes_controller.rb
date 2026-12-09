# frozen_string_literal: true

# Phase 58: CC-Prüftool (nur development/test). Der Betreiber holt CC-Seiten im eigenen Browser und fügt sie aus den
# DevTools ein; der echte Scraper verarbeitet sie ohne Netz (CcProbe::*). Diese Seite löst selbst NIE einen Request an
# die CC aus – kein Link, kein Formular, kein Skript dorthin; die erwartete URL steht nur als Text zum Kopieren da.
class Dev::CcProbesController < ApplicationController
  FLOWS = {"league" => CcProbe::LeagueFlow, "club" => CcProbe::ClubFlow, "tournament" => CcProbe::TournamentFlow}.freeze
  SELECTION_KEYS = %w[league team club members tournament].freeze

  before_action :ensure_local
  before_action :load_run

  def show
    @regions = Region.where.not(public_cc_url_base: [nil, ""]).order(:shortname)
    return unless @meta.present?

    @region = Region.find(@meta["region_id"])
    @result = run_flow
    @run_pages = store.run_pages(@run_id)
  end

  def create
    case params[:do]
    when "start"
      run_id = store.new_run_id
      store.write_run_meta(run_id, {"flow" => params.require(:flow), "region_id" => params.require(:region_id).to_i,
                                    "selection" => {}})
      redirect_to dev_cc_probe_path(run: run_id)
    when "select"
      selection = @meta["selection"].merge(params.permit(*SELECTION_KEYS).to_h)
      selection["members"] = params[:members].to_s if params.key?(:club) # Haken abwählen = leer
      store.write_run_meta(@run_id, @meta.merge("selection" => selection))
      redirect_to dev_cc_probe_path(run: @run_id)
    when "paste"
      paste
      redirect_to dev_cc_probe_path(run: @run_id)
    else
      head :bad_request
    end
  end

  private

  def ensure_local
    head :not_found unless Rails.env.local?
  end

  def load_run
    @run_id = params[:run].to_s.presence
    @meta = @run_id ? store.run_meta(@run_id) : {}
  end

  def store = @store ||= CcProbe::ObservationStore.new

  def run_flow(region = @region || Region.find(@meta["region_id"]))
    selection = @meta["selection"].to_h.symbolize_keys
    FLOWS.fetch(@meta["flow"]).new(region: region, pages: store.run_pages(@run_id), **selection).run
  end

  # Eingefügte Seite = Antwort auf die Seite, die der Scraper gerade braucht. Request und Response werden geprüft,
  # die Seite wird dem Lauf hinzugefügt; danach liest der Ablauf sie, und die Beobachtung geht mit Diff in die Ablage.
  def paste
    need = run_flow.need or return
    expected = need.expected
    request_findings = begin
      parsed_request = CcProbe::RequestCheck.parse_curl(params[:curl]) if params[:curl].present?
      parsed_request ? CcProbe::RequestCheck.compare(expected, parsed_request).map(&:to_h) : []
    rescue ArgumentError => e
      [{merkmal: "cURL", status: :fehler, erwartet: "curl '…'", gefunden: e.message}]
    end
    response = CcProbe::ResponseCheck.parse_headers(params[:response_headers], status_override: params[:status])
    store.add_run_page(@run_id, expected, status: response.status, body: params[:body].to_s,
      request: parsed_request&.to_h, response_headers: response.headers,
      request_findings: request_findings, response_findings: CcProbe::ResponseCheck.check(response, body: params[:body]).map(&:to_h))

    step = run_flow.steps.find { |s| s.expected&.key == expected.key }
    current = {"status" => response.status, "response_headers" => response.headers,
               "summary" => step&.summary.to_h.deep_stringify_keys}
    previous = store.save_observation(expected, status: response.status, response_headers: response.headers,
      summary: current["summary"], body: params[:body].to_s, request: parsed_request&.to_h)
    store.update_run_page(@run_id, expected.key, diff: store.diff(previous, current).map(&:to_h),
      previous_at: previous&.dig("saved_at"))
  end
end
