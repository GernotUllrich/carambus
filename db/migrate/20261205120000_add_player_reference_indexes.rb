# frozen_string_literal: true

# Plan 56-12: Indizes auf die Spalten, ueber die ein Spieler referenziert wird.
#
# Anlass: Die Zusammenfuehrung der Spieler-Dubletten (56-11) lief auf der Authority 2:55 h statt
# 11 min auf Dev. Jeder geloeschte Spieler loest `dependent: :nullify` auf seedings und
# game_participations aus, merge_players fragt zusaetzlich party_games (a/b) und player_rankings
# ab — und keine dieser Spalten hatte einen eigenen Index. Der Unique-Index auf
# game_participations (game_id, player_id, role) fuehrt mit game_id und wird fuer eine Suche nach
# player_id nur vollstaendig durchgelesen.
#
# CONCURRENTLY, weil party_games (~1,5 Mio. Zeilen) und seedings im Betrieb beschrieben werden:
# kein Schreib-Lock waehrend des Aufbaus. Dafuer laeuft die Migration ohne Transaktion — bricht sie
# ab, bleibt ein INVALIDER Index zurueck (pg_index.indisvalid = false), der jeden Folgeversuch mit
# "relation already exists" blockiert. Deshalb wird ein invalider Index hier erst entfernt und neu
# gebaut, ein gueltiger bleibt stehen: die Migration ist nach jedem Abbruch einfach erneut
# auszufuehren.
class AddPlayerReferenceIndexes < ActiveRecord::Migration[7.2]
  disable_ddl_transaction!

  COLUMNS = [
    %i[seedings player_id],
    %i[game_participations player_id],
    %i[party_games player_a_id],
    %i[party_games player_b_id],
    %i[player_rankings player_id]
  ].freeze

  def up
    COLUMNS.each do |table, column|
      name = index_name(table, column)
      if index_name_exists?(table, name)
        next if index_valid?(name)

        remove_index table, name: name, algorithm: :concurrently
      end
      add_index table, column, name: name, algorithm: :concurrently
    end
  end

  def down
    COLUMNS.each do |table, column|
      remove_index table, name: index_name(table, column), algorithm: :concurrently, if_exists: true
    end
  end

  private

  def index_name(table, column) = "index_#{table}_on_#{column}"

  def index_valid?(name)
    select_value(<<~SQL.squish) == true
      SELECT i.indisvalid FROM pg_class c JOIN pg_index i ON i.indexrelid = c.oid
      WHERE c.relname = #{connection.quote(name)}
    SQL
  end
end
