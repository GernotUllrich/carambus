# frozen_string_literal: true

require "test_helper"

class CcProbe::ResponseCheckTest < ActiveSupport::TestCase
  test "Statuszeile, Header klein, Set-Cookie verworfen, Drossel-Header als Info" do
    parsed = CcProbe::ResponseCheck.parse_headers(<<~H)
      HTTP/1.1 200 OK
      Content-Type: text/html; charset=UTF-8
      Set-Cookie: PHPSESSID=geheim
      X-WS-RateLimit-Remaining: 997
    H

    assert_equal 200, parsed.status
    assert_not parsed.headers.key?("set-cookie")
    by = CcProbe::ResponseCheck.check(parsed).index_by(&:merkmal)
    assert_equal :ok, by["Status"].status
    assert_equal :ok, by["Content-Type"].status
    assert_equal :info, by["x-ws-ratelimit-remaining"].status
  end

  test "HTTP/2-Pseudoheader und Status-Feld; 410 ⇒ ✗ mit Klartext" do
    assert_equal 403, CcProbe::ResponseCheck.parse_headers(":status: 403\ncontent-type: text/html").status
    parsed = CcProbe::ResponseCheck.parse_headers("content-type: text/html", status_override: "410")
    by = CcProbe::ResponseCheck.check(parsed).index_by(&:merkmal)

    assert_equal :fehler, by["Status"].status
    assert_match(/entfernt/, by["Bedeutung"].gefunden)
  end

  test "ohne Statusangabe gilt 200" do
    assert_equal 200, CcProbe::ResponseCheck.parse_headers("").status
  end
end

class CcProbe::ResponseCheckShellTest < ActiveSupport::TestCase
  SHELL = "<!doctype html><html><head><script>(function (config) {var prefix = 'cc-dbu-view-handoff:';" \
          "})({\"mode\":\"restore\",\"page\":\"tmpla.php\",\"initial\":true});</script></head>" \
          "<body><noscript>Für diese Ansicht muss JavaScript aktiviert sein.</noscript></body></html>"
  # Echte Seite: dasselbe Skript im Modus "navigate" (Fehlalarm am 09.12., Lauf 20261209-203814).
  PAGE = "<html><head><script>(function (config) {var prefix = 'cc-dbu-view-handoff:';" \
         "})({\"mode\":\"navigate\"});</script></head><body><h1>SPIELPLAN</h1></body></html>"

  test "Ladehülle wird erkannt und erklärt; View-Token geschwärzt, als Info sichtbar" do
    parsed = CcProbe::ResponseCheck.parse_headers("HTTP/1.1 200 OK\nContent-Type: text/html\nX-CC-View-Token: FDLlmYHmbvnjgsIs4z8x")
    by = CcProbe::ResponseCheck.check(parsed, body: SHELL).index_by(&:merkmal)

    assert_equal :fehler, by["Body"].status
    assert_match(/X-CC-View/, by["Body"].gefunden)
    assert_equal CcProbe::RequestCheck::REDACTED, by["x-cc-view-token"].gefunden
    refute_match(/FDLlmYH/, parsed.headers.to_s)
  end

  test "echte Seite ⇒ kein Body-Befund" do
    parsed = CcProbe::ResponseCheck.parse_headers("Content-Type: text/html")
    assert_nil CcProbe::ResponseCheck.check(parsed, body: PAGE).index_by(&:merkmal)["Body"]
  end
end
