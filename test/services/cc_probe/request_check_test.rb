# frozen_string_literal: true

require "test_helper"

class CcProbe::RequestCheckTest < ActiveSupport::TestCase
  EXPECTED = CcProbe::ExpectedRequest.new(method: "POST", url: "https://ndbv.de/tmpla.php", form: {"p" => "20|0|2026/2027|362"})

  CHROME = <<~CURL
    curl 'https://ndbv.de/tmpla.php' \\
      -H 'accept: text/html,application/xhtml+xml' \\
      -H 'content-type: application/x-www-form-urlencoded' \\
      -b 'PHPSESSID=geheim123; other=x' \\
      -H 'Cookie: noch=geheimer' \\
      -H 'origin: https://ndbv.de' \\
      --data-raw 'p=20%7C0%7C2026%2F2027%7C362'
  CURL

  test "liest Chrome-cURL: Methode aus --data-raw, Formular dekodiert, Cookies verworfen" do
    parsed = CcProbe::RequestCheck.parse_curl(CHROME)

    assert_equal "POST", parsed.method
    assert_equal "https://ndbv.de/tmpla.php", parsed.url
    assert_equal({"p" => "20|0|2026/2027|362"}, parsed.form)
    assert_equal "application/x-www-form-urlencoded", parsed.headers["content-type"]
    assert_not parsed.headers.key?("cookie")
    refute_match(/geheim/, parsed.to_h.to_s)
  end

  test "Firefox-Variante mit -X POST und --data" do
    parsed = CcProbe::RequestCheck.parse_curl("curl 'https://ndbv.de/cbdet.php' -X POST -H 'Content-Type: application/x-www-form-urlencoded' --data 'f=20&a=1010'")

    assert_equal "POST", parsed.method
    assert_equal({"f" => "20", "a" => "1010"}, parsed.form)
  end

  test "Vergleich: gleiche Anfrage ⇒ kein ✗" do
    findings = CcProbe::RequestCheck.compare(EXPECTED, CcProbe::RequestCheck.parse_curl(CHROME))

    assert(findings.none? { |f| f.status == :fehler }, findings.inspect)
  end

  test "Vergleich: abweichender Wert, fehlendes und zusätzliches Feld, GET statt POST" do
    parsed = CcProbe::RequestCheck.parse_curl("curl 'https://ndbv.de/tmpla.php?x=1' -X GET --data 'q=1'")
    by = CcProbe::RequestCheck.compare(EXPECTED, parsed).index_by(&:merkmal)

    assert_equal :fehler, by["Methode"].status
    assert_equal :fehler, by["Content-Type"].status
    assert_equal "fehlt", by["Feld p"].gefunden
    assert_equal :fehler, by["Feld p"].status
    assert_equal :info, by["Feld q"].status
    assert_equal :info, by["URL-Parameter"].status
  end

  test "kein curl ⇒ ArgumentError" do
    assert_raises(ArgumentError) { CcProbe::RequestCheck.parse_curl("fetch('https://ndbv.de')") }
  end
end

class CcProbe::RequestCheckViewTokenTest < ActiveSupport::TestCase
  EXPECTED = CcProbe::ExpectedRequest.new(method: "POST", url: "https://billard-union.net/tmpla.php", form: {"p" => "10|0|2026/2027|216"})

  test "render-POST der CC: X-CC-View als Info, Felder geprüft" do
    parsed = CcProbe::RequestCheck.parse_curl("curl 'https://billard-union.net/tmpla.php' -H 'content-type: application/x-www-form-urlencoded;charset=UTF-8' -H 'x-cc-view: render' --data-raw 'p=10%7C0%7C2026%2F2027%7C216'")
    by = CcProbe::RequestCheck.compare(EXPECTED, parsed).index_by(&:merkmal)

    assert_equal "render", by["X-CC-View"].gefunden
    assert_equal :ok, by["Feld p"].status
  end

  test "restore-POST: fehlendes p ist Info (steckt im Token), Token geschwärzt" do
    parsed = CcProbe::RequestCheck.parse_curl("curl 'https://billard-union.net/tmpla.php' -H 'content-type: application/x-www-form-urlencoded;charset=UTF-8' -H 'x-cc-view: restore' --data-raw '_cc_view=FDLlmYHmbvnjgsIs4z8xZdW2IO1hNcBagmEn1wq0VQWxsA'")
    by = CcProbe::RequestCheck.compare(EXPECTED, parsed).index_by(&:merkmal)

    assert_equal :info, by["Feld p"].status
    assert_match(/View-Token/, by["Feld p"].gefunden)
    assert_equal CcProbe::RequestCheck::REDACTED, parsed.form["_cc_view"]
    refute_match(/FDLlmYH/, parsed.to_h.to_s)
  end

  test "Dokument-GET ohne X-CC-View: Hinweis statt stiller Lücke" do
    parsed = CcProbe::RequestCheck.parse_curl("curl 'https://billard-union.net/tmpla.php' -H 'referer: https://billard-union.net/tmpla.php'")
    by = CcProbe::RequestCheck.compare(EXPECTED, parsed).index_by(&:merkmal)

    assert_match(/Dokument-GET/, by["X-CC-View"].gefunden)
    assert_equal :fehler, by["Feld p"].status
  end
end
