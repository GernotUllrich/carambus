# frozen_string_literal: true

require "test_helper"

# Regression: doppelt ausgeloestes "Spieler B stoesst an" tauscht die Spieler hin und zurueck.
#
# Befund (NordCup Cadre 52/2, bc-wedel 2026-12-06, Tisch 8 / TM 50000021, Game 50017884):
# Der traege Raspi stellte switch_players_and_start_game zweimal zu (12:36:17,40 und ,49).
# Der erste Aufruf tauschte die Rollen und startete die Partie. Der zweite tauschte die
# GameParticipation-Rollen SOFORT gespeichert wieder zurueck und scheiterte erst danach an
# finish_shootout! ("cannot transition from 'playing'"). Ergebnis: Anstoss bei playera, aber
# playera war wieder der Verlierer des Ausstossens — gespielt wurde mit vertauschten Namen,
# und die ClubCloud bekam das Ergebnis zunaechst seitenverkehrt.
#
# Beide Shootout-Tasten sind ein einmaliger Uebergang match_shootout -> playing: jeder weitere
# Druck muss wirkungslos sein (idempotent), nicht zurueckschalten und nicht fehlschlagen.
class TableMonitorShootoutIdempotenceTest < ActiveSupport::TestCase
  setup do
    @a = players(:jaspers)
    @b = players(:cho)
    @game = Game.create!(gname: "shootout-idempotenz")
    @gp_a = GameParticipation.create!(game: @game, player: @a, role: "playera")
    @gp_b = GameParticipation.create!(game: @game, player: @b, role: "playerb")
    @tm = TableMonitor.create!(state: "match_shootout", game: @game, data: {
      "free_game_form" => "karambol",
      "current_kickoff_player" => "playera",
      "current_left_player" => "playera",
      "current_inning" => {"active_player" => "playera", "balls" => 0},
      "playera" => {"result" => 0, "innings" => 0},
      "playerb" => {"result" => 0, "innings" => 0}
    })
    @reflex = TableMonitorReflex.allocate
    @reflex.define_singleton_method(:morph) { |_target| nil }
    @reflex.define_singleton_method(:element) { OpenStruct.new(dataset: {id: 1}) }
  end

  # Ein Tastendruck mit frischem find je Event — wie im Live-Reflex.
  def press(action)
    tm_id = @tm.id
    TableMonitor.stub(:find, ->(_id) { TableMonitor.where(id: tm_id).first }) do
      @reflex.public_send(action)
    end
    @tm.reload
  end

  def player_with(role)
    @game.game_participations.find_by(role: role).player
  end

  test "einmal 'Spieler B stoesst an': B wird playera, die Partie laeuft (Vorbedingung)" do
    press(:switch_players_and_start_game)

    assert_equal "playing", @tm.state
    assert_equal @b, player_with("playera")
    assert_equal @a, player_with("playerb")
  end

  test "zweites 'Spieler B stoesst an' tauscht nicht zurueck und wirft nicht" do
    press(:switch_players_and_start_game)
    assert_nothing_raised { press(:switch_players_and_start_game) }

    assert_equal "playing", @tm.state
    assert_equal @b, player_with("playera"), "der Gewinner des Ausstossens muss playera bleiben"
    assert_equal @a, player_with("playerb")
  end

  test "'Spieler B stoesst an' nach 'Spieler A stoesst an' aendert nichts mehr" do
    press(:start_game)
    assert_nothing_raised { press(:switch_players_and_start_game) }

    assert_equal "playing", @tm.state
    assert_equal @a, player_with("playera")
    assert_equal @b, player_with("playerb")
  end

  test "zweites 'Spieler A stoesst an' ist ebenfalls wirkungslos" do
    press(:start_game)
    assert_nothing_raised { press(:start_game) }

    assert_equal "playing", @tm.state
    assert_equal @a, player_with("playera")
  end
end
