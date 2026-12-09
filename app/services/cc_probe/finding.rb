# frozen_string_literal: true

# CC-Prüftool: eine Prüfzeile (✓ :ok, ✗ :fehler, ℹ︎ :info).
module CcProbe
  Finding = Data.define(:merkmal, :status, :erwartet, :gefunden)
end
