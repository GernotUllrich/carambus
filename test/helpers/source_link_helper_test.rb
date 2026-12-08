# frozen_string_literal: true

require "test_helper"

# 57-01: Quellen-Links mit Hinweis „aktueller Stand nur an der Quelle“ (Zusage an den ClubCloud-Betreiber).
class SourceLinkHelperTest < ActionView::TestCase
  include SourceLinkHelper
  include ScaffoldHelper

  HINT = "Aktueller Stand nur dort – Carambus zeigt eine Kopie"
  URL = "https://ndbv.de/sb_einzelergebnisse.php?p=20--2025/2026-1234"

  setup { I18n.locale = :de }
  teardown { I18n.locale = I18n.default_locale }

  test "full: Host-Link in neuem Tab plus sichtbarer Hinweis" do
    html = source_link(URL)
    assert_includes html, ">ndbv.de</a>"
    assert_includes html, 'target="_blank"'
    assert_includes html, 'rel="noopener"'
    assert_includes html, "<span class=\"block text-xs text-gray-500 dark:text-gray-400\">#{HINT}</span>"
  end

  test "compact: nur Link, Hinweis als Tooltip" do
    html = source_link(URL, variant: :compact)
    assert_includes html, "title=\"#{HINT}\""
    refute_includes html, "<span"
  end

  test "ohne Quelle weder Link noch Hinweis; kaputte URL als Text" do
    assert_equal "", source_link(nil)
    assert_equal "", source_link("")
    assert_equal "kein link", source_link("kein link")
  end

  test "Englisch" do
    I18n.with_locale(:en) { assert_includes source_link(URL), "Current data only at the source" }
  end

  test "Fußnote" do
    assert_includes source_footnote, "* #{HINT}"
  end

  test "generische Karte (scaffold_attribute_value) trägt den Hinweis" do
    party = Party.new(source_url: URL)
    html = scaffold_attribute_value(party, :source_url)
    assert_includes html, ">ndbv.de</a>"
    assert_includes html, "#{HINT}</span>", "Hinweis sichtbar, nicht nur als Tooltip"
  end
end
