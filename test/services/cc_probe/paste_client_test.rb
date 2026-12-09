# frozen_string_literal: true

require "test_helper"

class CcProbe::PasteClientTest < ActiveSupport::TestCase
  REGION = Struct.new(:public_cc_url_base, :cc_id).new("https://ndbv.de/", 20)

  test "fehlende Seite ⇒ NeedPage mit genau dem Request des echten Clients" do
    client = CcProbe::PasteClient.new({}).client_for(REGION)

    error = assert_raises(CcProbe::NeedPage) { client.tm_post("tmpla.php", "20|0|2026/2027|362") }
    assert_equal "POST", error.expected.method
    assert_equal "https://ndbv.de/tmpla.php", error.expected.url
    assert_equal({"p" => "20|0|2026/2027|362"}, error.expected.form)
  end

  test "eingefügte Seite wird bedient, Formular des Vereins-POST inkl. Defaults" do
    expected = CcProbe::PasteClient.expected(URI("https://ndbv.de/cbdet.php"),
      ClubCloudPublicClient.form_fields(20, a: 1010))
    paste = CcProbe::PasteClient.new({expected.key => {"status" => 200, "body" => "<aside><table class='silver'></table></aside>"}})

    doc = paste.client_for(REGION).club_doc(1010)
    assert_equal 1, doc.css("aside table.silver").size
    assert_equal [expected], paste.served
    assert_equal "0", expected.form["b"]
  end

  test "eingefügter 410 ⇒ ClubCloudPublicClient::Error (wie im echten Lauf)" do
    expected = CcProbe::PasteClient.expected(URI("https://ndbv.de/tmpla.php"), {})
    client = CcProbe::PasteClient.new({expected.key => {"status" => 410, "body" => "Gone"}}).client_for(REGION)

    assert_raises(ClubCloudPublicClient::Error) { client.tm_overview }
  end
end
