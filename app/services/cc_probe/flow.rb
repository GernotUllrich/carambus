# frozen_string_literal: true

# CC-Prüftool: Gerüst der Abläufe (Liga, Verein). Ein Ablauf spielt die Seitenfolge des echten Scrapers mit den
# eingefügten Seiten durch. Jeder Schritt meldet seine Seite (erwarteter Request) und was der Parser daraus liest.
# Fehlt eine Seite, endet der Lauf mit `need` (NeedPage + Hinweis, wo man in der CC klickt). Sind alle Seiten da,
# läuft der echte Schreibweg als Trockenlauf (DryRun).
module CcProbe
  class Flow
    Step = Data.define(:titel, :expected, :summary, :fehler)
    Choice = Data.define(:wert, :label)
    Result = Data.define(:steps, :need, :choices, :choice_param, :dry_run, :hinweise)

    attr_reader :region, :season

    def initialize(region:, pages:, season: Season.current_season, **selection)
      @region = region
      @season = season
      @selection = selection
      @paste = PasteClient.new(pages)
      @client = @paste.client_for(region)
      @steps = []
      @choices = []
      @choice_param = nil
      @hinweise = []
      @dry_run = nil
    end

    def run
      walk
      result(need: nil)
    rescue NeedPage => e
      result(need: e)
    end

    private

    attr_reader :client

    def result(need:)
      Result.new(steps: @steps, need: need, choices: @choices, choice_param: @choice_param, dry_run: @dry_run,
        hinweise: @hinweise)
    end

    # Holt eine Seite über den echten Client (Block) und liest sie. Fehlt sie: NeedPage mit Hinweis.
    # Parser-/HTTP-Fehler ⇒ Schritt mit Fehler, Rückgabe nil (der Ablauf hört an dieser Stelle auf).
    def step(titel, hint)
      served_before = @paste.served.size
      value, summary = yield
      @steps << Step.new(titel: titel, expected: @paste.served[served_before], summary: summary, fehler: nil)
      value
    rescue NeedPage => e
      e.hint ||= hint
      raise
    rescue League::ClubCloudTmParser::UnexpectedPage, ClubCloudPublicClient::Error, ParseError => e
      fehler = "#{e.class.name.demodulize}: #{e.message}"
      fehler = "Ladehülle statt Seite eingefügt (Dokument-GET) – #{fehler}" if ResponseCheck.shell?(@paste.last_body)
      @steps << Step.new(titel: titel, expected: @paste.served[served_before], summary: nil, fehler: fehler)
      nil
    end

    def offer(param, choices)
      @choice_param = param
      @choices = choices
    end

    def dry(&) = (@dry_run = DryRun.call(&))

    class ParseError < StandardError; end
  end
end
