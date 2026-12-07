# frozen_string_literal: true

require "test_helper"

class ArmedFlagTest < ActiveSupport::TestCase
  test "scharf nur mit 1/true/yes, egal wie geschrieben" do
    %w[1 true TRUE yes Yes].each { |v| assert ArmedFlag.armed?(v), v }
  end

  test "nicht gesetzt und ausdrücklich sicher ⇒ Probelauf ohne Warnung" do
    [nil, "", "0", "false", "no"].each do |v|
      _, err = capture_io { assert_not ArmedFlag.armed?(v), v.inspect }
      assert_empty err
    end
  end

  test "unbekannter Wert ⇒ Probelauf mit Warnung" do
    _, err = capture_io { assert_not ArmedFlag.armed?("ja") }
    assert_match(/nicht erkannt/, err)
  end
end
