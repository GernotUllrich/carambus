# frozen_string_literal: true

# CC-Prüftool, Ablauf Verein (cb*-Seiten, seit 11/2026): Vereinsliste → Vereinsdetails → optional Mitglieder
# (und deren Detailseiten). Trockenlauf über Club#scrape_club mit dem eingefügten Netz – nur für Vereine, die
# Carambus schon kennt (die Neuanlage läuft über Region#scrape_clubs, der seinen Client selbst baut).
#
# Auswahl: club: <cc_id des Vereins>, members: "1" (Mitglieder einbeziehen).
module CcProbe
  class ClubFlow < Flow
    DETAIL_KEYS = ["Verein", "DBU-Nr.", "Gründungsjahr", "DBU Eintritt", "DBU-Eintritt"].freeze

    private

    def walk
      clubs = step("Vereinsliste", "In der CC das Menü „Vereine“ öffnen (alle Vereine der Region).") do
        list = client.clubs
        raise ParseError, "keine Vereinslinks gefunden" if list.empty?

        [list, {"vereine" => list.map { |cc_id, name| "#{name} [#{cc_id}]" }}]
      end
      return unless clubs

      if paged?(@steps.last, clubs.size)
        @hinweise << "Vereinsliste abgeschnitten: Der Browser zeigt #{clubs.size} Vereine je Seite (Scraper: alle, " \
                     "eps=100000); Carambus kennt #{Club.where(region_id: region.id).where.not(cc_id: nil).count}. " \
                     "Auswahl und Vergleich gelten nur für diese Seite."
      end
      offer(:club, clubs.map { |cc_id, name| Choice.new(wert: cc_id.to_s, label: "#{name} [#{cc_id}]") })
      cc_id, name = clubs.find { |id, _| id.to_s == @selection[:club].to_s }
      return unless cc_id

      details = step("Verein #{name}", "In der Vereinsliste „#{name}“ anklicken.") do
        table = client.club_doc(cc_id).css("aside table.silver")[0] or raise ParseError, "Detailtabelle fehlt"
        info = ClubCloudPublicClient.details(table)
        [info, DETAIL_KEYS.filter_map { |k| [k, info[k].text.squish] if info[k] }.to_h]
      end
      return unless details

      members = members_step(cc_id, name) if @selection[:members].present?
      return if @selection[:members].present? && members.nil?

      if members && paged?(@steps.last, members.size)
        @hinweise << "Mitgliederliste abgeschnitten: #{members.size} Einträge = eine Browser-Seite (Scraper: alle, " \
                     "eps=100000). Kein Probelauf – der Scraper würde alle übrigen Mitglieder als ausgetreten werten " \
                     "(Saison-Teilnahmen gelöscht). Ohne „mit Mitgliedern“ prüfen oder in der CC alle Einträge anzeigen."
        return
      end

      dry_run(cc_id, members)
    end

    def members_step(cc_id, name)
      step("Mitglieder #{name}", "Beim Verein „#{name}“ die Mitgliederliste öffnen.") do
        list = ClubCloudPublicClient.members(client.members_doc(cc_id))
        @member_names = list.to_h { |m| [m.pass_nr.to_s, m.name] }
        [list, {"mitglieder" => list.map { |m| "#{m.name} [#{m.pass_nr}]" }}]
      end
    end

    # Der Browser zeigt Listen seitenweise (gemessen 09.12.: eps=10, die erste Ansicht schickt gar keine Felder und
    # bekommt ebenfalls 10). Eine Liste mit so vielen Einträgen wie eine Seite ist vermutlich abgeschnitten.
    BROWSER_PAGE_SIZE = 10

    def paged?(step, count)
      return false unless step&.expected

      wanted = step.expected.form["eps"].to_i
      seen = @paste.observed_form(step.expected)
      page = (seen && seen["eps"].present?) ? seen["eps"].to_i : BROWSER_PAGE_SIZE
      page < wanted && count >= page
    end

    def dry_run(cc_id, members)
      club = Club.find_by(region_id: region.id, cc_id: cc_id)
      unless club
        @hinweise << "Verein #{cc_id} ist in Carambus unbekannt – kein Trockenlauf (Neuanlage nur über Region#scrape_clubs)."
        return
      end
      dry do
        club.scrape_club(season, cc_id, region.public_cc_url_base, client: client, player_details: members.present?)
        :fertig
      end
    rescue NeedPage => e
      # Mitglieder-Detailseiten fragt scrape_club einzeln an (nur wenn die Liste sich seit dem letzten Scrape änderte).
      pass = e.expected.form["m"]
      e.hint ||= "In der Mitgliederliste „#{@member_names&.dig(pass) || pass}“ anklicken (Spielerdetails)."
      raise
    end
  end
end
