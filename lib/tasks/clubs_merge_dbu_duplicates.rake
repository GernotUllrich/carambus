# frozen_string_literal: true

# Plan 56-14: Vereins-Dubletten mit gleicher DBU-Vereinsnummer zusammenführen — Liste und Regeln in
# Club::DbuDuplicateMerger.
#
# Usage (Authority):
#   bundle exec rake clubs:merge_dbu_duplicates             # Probelauf: Verweise je Kopie
#   bundle exec rake clubs:merge_dbu_duplicates ARMED=true  # schreibt (Versionen → Sync an die Regional-Server)
# Usage (Regional-Server, lesend): Verweise, die nach dem Sync noch auf eine Kopie zeigen
#   bundle exec rake clubs:merge_dbu_duplicates_check
namespace :clubs do
  desc "Vereins-Dubletten gleicher DBU-Nr. zusammenführen (Plan 56-14; ARMED=true schreibt)"
  task merge_dbu_duplicates: :environment do
    armed = ENV["ARMED"] == "true"
    puts armed ? "ARMED — schreibe" : "Probelauf (ARMED=true zum Schreiben)"
    version_start = PaperTrail::Version.maximum(:id).to_i

    merger = Club::DbuDuplicateMerger.new(armed: armed).call
    merger.lines.each { |line| puts line }
    puts "Gruppen zusammengeführt: #{merger.merged}, DBU-Nr. geleert: #{merger.cleared}, übersprungen: #{merger.skipped}"
    puts "Waisen (club_id ohne Verein): #{Club::DbuDuplicateMerger.orphans.map { |k, n| "#{k} #{n}" }.join(", ")}"
    if armed
      versions = PaperTrail::Version.where("id > ?", version_start)
      puts "Versionen erzeugt: #{versions.count} (ohne region_id: #{versions.where(region_id: nil).count})"
    end
  end

  desc "Regional-Server lesend: Verweise auf Vereins-Kopien aus Plan 56-14"
  task merge_dbu_duplicates_check: :environment do
    copy_ids = Club::DbuDuplicateMerger::GROUPS.flat_map { |g| g[:copies] }
    puts "Kopien noch vorhanden: #{Club.where(id: copy_ids).pluck(:id).presence || "keine"}"
    Club::DbuDuplicateMerger::CLEARS.each do |c|
      puts "DBU #{c[:dbu_nr]} an #{c[:club]}: #{Club.find_by(id: c[:club])&.dbu_nr.inspect} (erwartet nil)"
    end
    Club::DbuDuplicateMerger.references(copy_ids).each { |k, n| puts "#{k}: #{n}" }
  end
end
