# frozen_string_literal: true

require "test_helper"

class CcProbe::DryRunTest < ActiveSupport::TestCase
  test "Änderungen werden erfasst, danach ist die DB unverändert" do
    club = clubs(:club_bochum)
    old_name = club.name

    dry = CcProbe::DryRun.call do
      club.update!(name: "Probe-Name")
      Club.create!(name: "Probeverein", shortname: "PV", region: club.region)
      :fertig
    end

    assert_equal :fertig, dry[:result]
    events = dry[:changes].map { |c| [c.model, c.event] }
    assert_includes events, ["Club", "update"]
    assert_includes events, ["Club", "create"]
    update = dry[:changes].find { |c| c.event == "update" }
    assert_equal [old_name, "Probe-Name"], update.fields["name"]
    assert_not update.fields.key?("updated_at")
    assert_equal({"Club" => [dry[:counts_before]["Club"], dry[:counts_before]["Club"] + 1]},
      CcProbe::DryRun.count_deltas(dry).slice("Club"))
    assert CcProbe::DryRun.unchanged?(dry), dry.except(:changes).inspect
    assert_equal old_name, club.reload.name
  end

  test "NeedPage im Lauf wird weitergereicht, nichts bleibt zurück" do
    before = Club.count
    expected = CcProbe::ExpectedRequest.new(method: "POST", url: "https://ndbv.de/x.php", form: {})

    assert_raises(CcProbe::NeedPage) do
      CcProbe::DryRun.call do
        Club.create!(name: "Halbfertig", shortname: "HF", region: clubs(:club_bochum).region)
        raise CcProbe::NeedPage.new(expected)
      end
    end
    assert_equal before, Club.count
  end
end

class CcProbe::DryRunArtifactTest < ActiveSupport::TestCase
  Change = CcProbe::DryRun::Change

  test "nur CRLF↔LF ⇒ Kopierartefakt; echte Textänderung nicht" do
    crlf = Change.new(model: "Party", record_id: 1, event: "update", fields: {"remarks" => ["a\r\nb", "a\nb"]})
    real = Change.new(model: "Party", record_id: 1, event: "update", fields: {"remarks" => ["a\r\nb", "a\nc"]})
    mixed = Change.new(model: "Party", record_id: 1, event: "update",
      fields: {"remarks" => ["a\r\nb", "a\nb"], "date" => ["2026-12-01", "2026-12-02"]})
    hash_field = Change.new(model: "Party", record_id: 1, event: "update",
      fields: {"remarks" => [{"remarks" => "x\r\ny"}, {"remarks" => "x\ny"}]})

    assert CcProbe::DryRun.line_ending_artifact?(crlf)
    assert CcProbe::DryRun.line_ending_artifact?(hash_field)
    assert_not CcProbe::DryRun.line_ending_artifact?(real)
    assert_not CcProbe::DryRun.line_ending_artifact?(mixed)
  end
end
