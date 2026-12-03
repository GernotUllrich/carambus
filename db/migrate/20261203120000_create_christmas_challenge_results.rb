# frozen_string_literal: true

# Weihnachts-Challenge (public/christmas_carom.html): Ergebnisse vereinsweit auf dem lokalen
# Server statt im localStorage eines einzelnen Scoreboards. Je Saison darf jeder Spieler jede
# der 6 Challenges (Disziplin × Tischgröße) genau einmal spielen — der Eintrag entsteht beim
# Anstoß. Der Spieler wird aus der Spielerliste gewählt (wie auf der Scoreboard-Detailseite),
# deshalb hängt die Eindeutigkeit an player_id statt an einem frei getippten Namen.
class CreateChristmasChallengeResults < ActiveRecord::Migration[7.2]
  def up
    create_table :christmas_challenge_results do |t|
      t.integer :season, null: false
      # bewusst ohne Fremdschlüssel: der Versions-Sync darf Spieler zusammenführen/löschen,
      # ein Constraint hier würde ihn blockieren
      t.references :player, null: false, foreign_key: false, index: false
      t.string :discipline, null: false
      t.string :table_size, null: false
      t.integer :score, null: false, default: 0
      t.integer :hs, null: false, default: 0
      t.integer :innings, null: false, default: 0
      t.boolean :finished, null: false, default: false

      t.timestamps
    end
    add_index :christmas_challenge_results, [:season, :player_id, :discipline, :table_size],
      unique: true, name: "index_christmas_challenge_results_unique"
    # Lokale Records: IDs ab MIN_ID (wie Version.sequence_reset es für alle Tabellen setzt).
    safety_assured { execute "SELECT setval(pg_get_serial_sequence('christmas_challenge_results', 'id'), 50000000, false)" }
  end

  def down
    drop_table :christmas_challenge_results
  end
end
