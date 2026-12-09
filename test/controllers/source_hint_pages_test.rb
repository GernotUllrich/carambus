# frozen_string_literal: true

require "test_helper"

# 57-01-Nachtrag: Turnier- und Vereinsseite zeigen den Quellen-Hinweis neben dem Verweis auf die Quelle
# (Zusage an den ClubCloud-Betreiber). Beide Stellen waren beim ersten Durchgang übersehen worden.
class SourceHintPagesTest < ActionDispatch::IntegrationTest
  HINT = "Aktueller Stand nur dort – Carambus zeigt eine Kopie"

  test "Turnierseite zeigt den Hinweis unter dem Quellen-Link" do
    tournament = tournaments(:local)
    tournament.update_columns(source_url: "https://ndbv.de/sb_meisterschaft.php?p=20--2025/2026-1234")

    get tournament_url(tournament)
    assert_response :success
    assert_select "a[href=?]", tournament.source_url
    assert_select "span", text: HINT
  end

  test "Vereinsseite zeigt den Hinweis neben dem CC-Button" do
    sign_in users(:club_admin)
    club = clubs(:club_bochum)
    club.region.update_columns(public_cc_url_base: "https://ndbv.de/", cc_id: 20)
    club.update_columns(cc_id: 1010)

    get club_url(club)
    assert_response :success
    assert_select "span", text: HINT
  end
end
