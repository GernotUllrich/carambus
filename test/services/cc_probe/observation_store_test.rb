# frozen_string_literal: true

require "test_helper"

class CcProbe::ObservationStoreTest < ActiveSupport::TestCase
  EXPECTED = CcProbe::ExpectedRequest.new(method: "POST", url: "https://ndbv.de/tmpla.php", form: {"p" => "1"})

  setup do
    @dir = Dir.mktmpdir
    @store = CcProbe::ObservationStore.new(root: @dir)
  end

  teardown { FileUtils.remove_entry(@dir) }

  test "Lauf-Seiten: speichern und wieder als Schlüssel → Seite lesen" do
    @store.add_run_page("lauf-1", EXPECTED, status: 200, body: "<html>x</html>")

    assert_equal "<html>x</html>", @store.run_pages("lauf-1")[EXPECTED.key]["body"]
    assert_equal({}, @store.run_pages("anderer"))
  end

  test "Beobachtung: erste ohne Vorgänger, zweite liefert Diff (Header, Status, Mengen, Skalare)" do
    first = {"x-ws-ratelimit-remaining" => "999", "content-type" => "text/html", "server" => "a"}
    assert_nil @store.save_observation(EXPECTED, status: 200, response_headers: first,
      summary: {"ligen" => ["A", "B"], "saison" => "2026/2027"}, body: "<html>1</html>")

    second = {"x-ws-ratelimit-remaining" => "12", "content-type" => "text/html", "server" => "b"}
    current = {"status" => 403, "response_headers" => second, "summary" => {"ligen" => ["B", "C"], "saison" => "2027/2028"}}
    previous = @store.save_observation(EXPECTED, status: 403, response_headers: second, summary: current["summary"], body: "")
    diff = @store.diff(previous, current).map { |d| [d.feld, d.art, d.alt, d.neu] }

    assert_includes diff, ["Status", :geaendert, 200, 403]
    assert_includes diff, ["Header server", :geaendert, "a", "b"]
    assert_includes diff, ["ligen", :neu, nil, "C"]
    assert_includes diff, ["ligen", :weg, "A", nil]
    assert_includes diff, ["saison", :geaendert, "2026/2027", "2027/2028"]
    assert(diff.none? { |d| d[0].include?("ratelimit") }, "wechselnde Drossel-Zähler sind kein Befund")
  end

  test "keine Cookies in der Ablage" do
    @store.save_observation(EXPECTED, status: 200, response_headers: {"content-type" => "text/html"},
      summary: {}, body: "", request: CcProbe::RequestCheck.parse_curl("curl 'https://ndbv.de/tmpla.php' -b 'PHPSESSID=geheim' -H 'Cookie: a=geheim' --data 'p=1'").to_h)

    content = Dir.glob("#{@dir}/**/*").select { |f| File.file?(f) }.map { |f| File.read(f) }.join
    refute_match(/geheim/, content)
  end
end
