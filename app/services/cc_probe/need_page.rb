# frozen_string_literal: true

# CC-Prüftool: der Scraper braucht eine Seite, die noch nicht eingefügt ist. Trägt den erwarteten Request und
# (vom Ablauf ergänzt) einen Klartext-Hinweis, wo man in der CC dafür klickt.
module CcProbe
  class NeedPage < StandardError
    attr_reader :expected
    attr_accessor :hint

    def initialize(expected, hint: nil)
      @expected = expected
      @hint = hint
      super("Seite fehlt: #{expected.method} #{expected.url} #{expected.form.inspect}")
    end
  end
end
