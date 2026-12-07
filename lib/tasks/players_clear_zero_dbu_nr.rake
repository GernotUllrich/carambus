# frozen_string_literal: true

# players.dbu_nr = 0 → nil (Altlast)
#
# Die CC zeigt bei Mitgliedern ohne DBU-Nummer ein leeres Feld „DBU-Nr.“. Der Mitglieder-Scrape machte daraus per
# "".to_i eine 0 (Prod 2026-12-07: 850 Spieler, laufend neue). 0 ist keine Nummer, verhält sich aber wie eine:
# where(dbu_nr: 0) trifft alle 850 auf einmal (Kader-Auflösung 56-03d ⇒ unresolved), Dubletten-Suchen gruppieren
# sie als „gleiche DBU-Nr.“. Seit dem Fix setzt Player#before_save 0 → nil; dieser Task holt den Bestand nach.
#
# Mit Versionen (save, nicht update_column): die Regional-Server tragen dieselben 0-Werte und sollen sie per Sync
# verlieren. Ohne Validierung gespeichert — eine fremde Ungültigkeit soll die Korrektur nicht blockieren.
# Idempotent: der Folgelauf findet 0 Kandidaten.
#
#   bundle exec rake players:clear_zero_dbu_nr              # Probelauf
#   bundle exec rake players:clear_zero_dbu_nr ARMED=true   # schreibt
namespace :players do
  desc "players.dbu_nr = 0 auf nil setzen (ARMED=true schreibt, sonst Probelauf)"
  task clear_zero_dbu_nr: :environment do
    armed = ArmedFlag.armed?
    scope = Player.where(dbu_nr: 0)
    ids = scope.pluck(:id)
    without_club = ids.empty? ? 0 : ids.size - SeasonParticipation.where(player_id: ids).distinct.count(:player_id)

    puts "Modus: #{armed ? "ARMED (schreibt)" : "Probelauf"}"
    puts "Spieler mit dbu_nr 0: #{ids.size} (davon ohne Vereinszugehörigkeit ⇒ Version ohne region_id: #{without_club})"

    if armed && ids.any?
      changed = 0
      Player.skip_cable_ready_updates do
        scope.find_each do |player|
          player.dbu_nr = nil
          changed += 1 if player.save(validate: false)
        end
      end
      puts "auf nil gesetzt: #{changed}, verbleibend mit 0: #{Player.where(dbu_nr: 0).count}"
    end
  end
end
