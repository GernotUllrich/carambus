# frozen_string_literal: true

# CC-Prüftool: führt den echten Schreibweg des Scrapers in einer Transaktion aus, die IMMER zurückgerollt wird.
# Vorher werden die dabei entstandenen PaperTrail-Versionen gelesen (was hätte sich geändert?) und die Zeilenzahlen
# auch nicht versionierter Tabellen (ScrapeFingerprint, ClubCcEntry) festgehalten. CableReady sendet erst in
# after_commit — bei Rollback geht also kein Broadcast hinaus.
# requires_new: true erzwingt einen Savepoint, damit der Rollback auch innerhalb einer äußeren Transaktion greift
# (Tests); ohne Savepoint wäre `raise ActiveRecord::Rollback` dort wirkungslos.
module CcProbe
  module DryRun
    COUNTED = %w[Version League LeagueTeam Party PartyGame Club Player SeasonParticipation ClubLocation Location
      ScrapeFingerprint ClubCcEntry Tournament TournamentCc Seeding Game GameParticipation Discipline].freeze
    IGNORED_FIELDS = %w[updated_at created_at sync_date].freeze

    Change = Data.define(:model, :record_id, :event, :fields) # fields: {"name" => [alt, neu]}

    module_function

    def call
      before = counts
      out = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        max_id = Version.maximum(:id) || 0
        result = yield
        out = {result: result, changes: changes_since(max_id), counts_during: counts}
        raise ActiveRecord::Rollback
      end
      out.merge(counts_before: before, counts_after: counts)
    end

    def changes_since(max_id)
      Version.where("id > ?", max_id).order(:id).map do |version|
        fields = (version.changeset || {}).to_h.except(*IGNORED_FIELDS)
        Change.new(model: version.item_type, record_id: version.item_id, event: version.event, fields: fields)
      end
    end

    def counts
      COUNTED.to_h { |name| [name, name.constantize.count] }
    end

    # Tabellen, deren Zeilenzahl sich im Lauf geändert hätte (auch ohne Version), als {name => [vorher, im Lauf]}.
    def count_deltas(dry)
      dry[:counts_during].filter_map { |name, n| [name, [dry[:counts_before][name], n]] if n != dry[:counts_before][name] }.to_h
    end

    def unchanged?(dry) = dry[:counts_before] == dry[:counts_after]

    # Kopierartefakt: Die Zwischenablage macht aus CRLF ein LF (Body aus dem DevTools-Reiter „Antwort“), der Scraper
    # bekam über Net::HTTP die Originalbytes. Eine Änderung, die nur darin besteht, ist kein Unterschied der CC
    # (gemessen 09.12.: Party#360866 remarks, Protestvermerk). Derselbe Unterschied ändert auch den Gate-Fingerabdruck.
    def line_ending_artifact?(change)
      change.event == "update" && change.fields.present? &&
        change.fields.all? { |_, (old, new)| old != new && normalize(old) == normalize(new) }
    end

    def normalize(value) = value.is_a?(String) ? value.gsub("\r\n", "\n") : value.inspect.gsub("\\r\\n", "\\n")
  end
end
