# frozen_string_literal: true

# Quellen-Links (source_url) einheitlich: Host als Link plus Hinweis, dass der aktuelle Stand nur an der Quelle
# steht — Carambus zeigt eine Kopie. Zusage an den ClubCloud-Betreiber (2026-12-08); gilt für jede externe Quelle.
#
#   source_link(url)                     # Detailseiten/Karten: Link + sichtbarer Hinweis
#   source_link(url, variant: :compact)  # Tabellen: nur Link, Hinweis als Tooltip
#   source_footnote                      # einmal unter einer Tabelle mit Quellen-Spalte
#   source_hint                          # nur der Hinweis, für Quellen-Verweise ohne Host-Link (Buttons, Label-Links)
module SourceLinkHelper
  def source_link(url, variant: :full, link_class: "green_link")
    return "".html_safe if url.blank?

    hint = t("source_link.current_only_at_source")
    host = begin
      URI.parse(url).host
    rescue URI::InvalidURIError
      nil
    end
    return url if host.blank?

    link = link_to(host, url, target: "_blank", rel: "noopener", class: link_class, title: hint)
    return link if variant == :compact

    safe_join([link, source_hint])
  end

  def source_hint
    tag.span(t("source_link.current_only_at_source"), class: "block text-xs text-gray-500 dark:text-gray-400")
  end

  def source_footnote
    tag.p("* #{t("source_link.current_only_at_source")}", class: "mt-2 text-xs text-gray-500 dark:text-gray-400")
  end
end
