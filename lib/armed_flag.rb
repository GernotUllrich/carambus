# frozen_string_literal: true

# Einheitliche Auswertung von ARMED=… für schreibende Rake-Tasks.
#
# Scharf sind nur 1/true/yes (Groß-/Kleinschreibung egal). Alles andere — auch ARMED=0/false — ist ein Probelauf.
# Ein gesetzter, aber unbekannter Wert wird laut gemeldet, statt still als Probelauf durchzulaufen.
# (Vorher gab es drei Varianten: == "1", == "true" und .present?; ARMED=1 lief so bei manchen Tasks nur als Probe,
# ARMED=false bei anderen scharf.)
module ArmedFlag
  ARMED_VALUES = %w[1 true yes].freeze
  SAFE_VALUES = %w[0 false no].freeze

  def self.armed?(value = ENV["ARMED"])
    normalized = value.to_s.strip.downcase
    return true if ARMED_VALUES.include?(normalized)

    unless normalized.empty? || SAFE_VALUES.include?(normalized)
      warn "ARMED=#{value.inspect} nicht erkannt — Probelauf (scharf nur mit ARMED=1 oder ARMED=true)"
    end
    false
  end
end
