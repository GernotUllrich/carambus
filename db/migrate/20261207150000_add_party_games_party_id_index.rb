# frozen_string_literal: true

# Plan 56-03c: Index auf party_games.party_id.
#
# Anlass: party_games (~1,56 Mio. Zeilen) hatte keinen Index auf party_id — jedes party.party_games bzw.
# PartyGame.where(party_id:, seqno:) liest die ganze Tabelle. Ein korreliertes EXISTS je Partie lief am
# 2026-12-07 auf Prod ueber 21 Minuten (abgebrochen); der Schreibweg 56-03d fragt genau so je Partie.
#
# CONCURRENTLY wie 56-12 (20261205120000): kein Schreib-Lock im Betrieb, Migration ohne Transaktion. Ein
# invalider Rest aus einem abgebrochenen Lauf wird entfernt und neu gebaut, ein gueltiger Index bleibt stehen.
# Bewusst kein Unique-Index auf (party_id, seqno): Bestandsdubletten sind nicht geprueft.
class AddPartyGamesPartyIdIndex < ActiveRecord::Migration[7.2]
  disable_ddl_transaction!

  NAME = "index_party_games_on_party_id"

  def up
    if index_name_exists?(:party_games, NAME)
      return if index_valid?

      remove_index :party_games, name: NAME, algorithm: :concurrently
    end
    add_index :party_games, :party_id, name: NAME, algorithm: :concurrently
  end

  def down
    remove_index :party_games, name: NAME, algorithm: :concurrently, if_exists: true
  end

  private

  def index_valid?
    select_value(<<~SQL.squish) == true
      SELECT i.indisvalid FROM pg_class c JOIN pg_index i ON i.indexrelid = c.oid
      WHERE c.relname = #{connection.quote(NAME)}
    SQL
  end
end
