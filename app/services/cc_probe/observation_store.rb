# frozen_string_literal: true

require "digest"

# CC-Prüftool: Ablage unter .paul/cc-beobachtung/proben (gitignored – die Seiten enthalten Personendaten).
#
#   laeufe/<lauf>/<seite>.json         eingefügte Seiten eines Laufs (Status, Body, Request) – vom PasteClient bedient
#   seiten/<seite>/<zeit>.json + .html  jede Beobachtung einer Seite (ohne Cookies) – für den Vergleich mit der letzten
#
# <seite> ist ein Hash über Methode + URL + Formularfelder; die lesbare URL steht in der JSON-Datei.
module CcProbe
  class ObservationStore
    DIFF_IGNORED_HEADERS = %w[date age expires set-cookie cf-ray report-to nel x-ws-ratelimit-remaining
      x-ws-ratelimit-reset x-ratelimit-remaining x-ratelimit-reset].freeze

    Diff = Data.define(:feld, :art, :alt, :neu) # art: :neu / :weg / :geaendert

    attr_reader :root

    def initialize(root: Rails.root.join(".paul/cc-beobachtung/proben"))
      @root = Pathname(root)
    end

    def self.slug(key) = Digest::SHA256.hexdigest(key)[0, 16]

    def new_run_id = "#{Time.current.strftime("%Y%m%d-%H%M%S")}-#{SecureRandom.hex(3)}"

    # --- Läufe --------------------------------------------------------------------------------------------------

    def run_pages(run_id)
      dir = run_dir(run_id)
      return {} unless dir.directory?

      dir.glob("*.json").to_h do |file|
        data = JSON.parse(file.read)
        [data["key"], data]
      end
    end

    # extra: Prüfbefunde, Diff zur letzten Beobachtung u. a. (werden mit der Seite angezeigt)
    def add_run_page(run_id, expected, status:, body:, request: nil, response_headers: {}, **extra)
      dir = run_dir(run_id)
      dir.mkpath
      data = {"key" => expected.key, "expected" => expected.to_h, "status" => status.to_i, "body" => body.to_s,
              "request" => request, "response_headers" => response_headers}.merge(extra.deep_stringify_keys)
      (dir / "#{self.class.slug(expected.key)}.json").write(JSON.pretty_generate(data))
      data
    end

    def update_run_page(run_id, key, **extra)
      file = run_dir(run_id) / "#{self.class.slug(key)}.json"
      data = JSON.parse(file.read).merge(extra.deep_stringify_keys)
      file.write(JSON.pretty_generate(data))
    end

    def run_meta(run_id) = read_json(run_dir(run_id) / "lauf.meta") || {}

    def write_run_meta(run_id, meta)
      run_dir(run_id).mkpath
      (run_dir(run_id) / "lauf.meta").write(JSON.pretty_generate(meta))
    end

    # --- Beobachtungen ------------------------------------------------------------------------------------------

    # Speichert eine Beobachtung und gibt die vorherige (oder nil) zurück.
    def save_observation(expected, status:, response_headers:, summary:, body:, request: nil)
      dir = page_dir(expected.key)
      previous = latest(expected.key)
      dir.mkpath
      stamp = Time.current.strftime("%Y%m%d-%H%M%S-%L")
      data = {"key" => expected.key, "expected" => expected.to_h, "saved_at" => Time.current.iso8601,
              "status" => status.to_i, "response_headers" => response_headers, "summary" => summary,
              "request" => request}
      (dir / "#{stamp}.json").write(JSON.pretty_generate(data))
      (dir / "#{stamp}.html").write(body.to_s)
      previous
    end

    def latest(key)
      file = page_dir(key).glob("*.json").max
      file && JSON.parse(file.read)
    end

    def diff(previous, current)
      return [] if previous.nil?

      out = []
      out << Diff.new(feld: "Status", art: :geaendert, alt: previous["status"], neu: current["status"]) if previous["status"] != current["status"]
      out.concat(hash_diff("Header", relevant_headers(previous["response_headers"]), relevant_headers(current["response_headers"])))
      out.concat(hash_diff(nil, previous["summary"] || {}, current["summary"] || {}))
      out
    end

    private

    def run_dir(run_id) = root / "laeufe" / run_id.to_s.gsub(/[^\w-]/, "")

    def page_dir(key) = root / "seiten" / self.class.slug(key)

    def read_json(path) = path.file? ? JSON.parse(path.read) : nil

    def relevant_headers(headers) = (headers || {}).except(*DIFF_IGNORED_HEADERS)

    # Arrays als Mengen (neu/weg je Eintrag), Skalare alt → neu.
    def hash_diff(prefix, old_h, new_h)
      (old_h.keys | new_h.keys).flat_map do |name|
        feld = [prefix, name].compact.join(" ")
        old_v = old_h[name]
        new_v = new_h[name]
        if old_v.is_a?(Array) || new_v.is_a?(Array)
          (Array(new_v) - Array(old_v)).map { |e| Diff.new(feld: feld, art: :neu, alt: nil, neu: e) } +
            (Array(old_v) - Array(new_v)).map { |e| Diff.new(feld: feld, art: :weg, alt: e, neu: nil) }
        elsif old_v != new_v
          [Diff.new(feld: feld, art: :geaendert, alt: old_v, neu: new_v)]
        else
          []
        end
      end
    end
  end
end
