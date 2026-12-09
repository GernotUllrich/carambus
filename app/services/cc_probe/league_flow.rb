# frozen_string_literal: true

# CC-Prüftool, Ablauf Liga (tm-Seiten, seit 11/2026): Übersicht → Liga (bzw. ihre Staffeln) → optional Kader.
# Trockenlauf über League.scrape_cc_tm_league_page / scrape_cc_tm_staffeln, genau wie im Nachtlauf, nur ohne
# PDF-Spielberichte (lassen sich nicht als Text einfügen).
#
# Auswahl: league: <cc_id der Liga>, team: <cc_id der Mannschaft> (Kader, nur lesen).
module CcProbe
  class LeagueFlow < Flow
    PARSER = League::ClubCloudTmParser

    private

    def walk
      overview = step("Liga-Übersicht", "In der CC das Menü „Ligen“ öffnen (Liga-Übersicht der Region).") do
        ov = PARSER.parse_overview(client.tm_overview)
        [ov, {"saisons" => ov.seasons, "ligen" => ov.leagues.map { |e| entry_label(e) }}]
      end
      return unless overview

      unless overview.seasons.first == season.name
        @hinweise << "Rollover-Guard: Aktuelle Saison der Übersicht ist #{overview.seasons.first.inspect}, " \
                     "Carambus erwartet #{season.name} – der Nachtlauf würde diese Region überspringen."
        return
      end

      offer(:league, overview.leagues.map { |e| Choice.new(wert: e.cc_id.to_s, label: entry_label(e)) })
      entry = overview.leagues.find { |e| e.cc_id.to_s == @selection[:league].to_s } or return

      page = league_page(overview, entry) or return
      pages = staffel_pages(entry, page) or return
      team_step(pages) if @selection[:team].present?
      dry_run(overview, entry, page)
    end

    # Wie League.scrape_leagues_from_cc_tm: die erste Liga steckt schon in der Übersicht.
    def league_page(overview, entry)
      first = overview.leagues.first
      if first&.cc_id == entry.cc_id && overview.first_league.name == entry.name
        @steps << Step.new(titel: "Liga #{entry.name}", expected: nil, summary: page_summary(overview.first_league), fehler: nil)
        return overview.first_league
      end
      step("Liga #{entry.name}", "In der Übersicht die Liga „#{entry.name}“ (#{entry.branch}) anklicken.") do
        page = PARSER.parse_league(client.tm_post("tmpla.php", entry.p))
        [page, page_summary(page)]
      end
    end

    # Weitere Staffel-Reiter in derselben Reihenfolge wie League.scrape_cc_tm_staffeln.
    def staffel_pages(entry, page)
      return [page] unless entry.staffeln > 1

      unless page.staffeln.size == entry.staffeln
        @hinweise << "#{page.staffeln.size} Staffel-Reiter statt #{entry.staffeln} laut Übersicht – der Nachtlauf " \
                     "würde die ganze Liga überspringen."
        return nil
      end
      page.staffeln.map do |staffel|
        next page if staffel.active

        step("Staffel #{staffel.name}", "In der Liga „#{entry.name}“ den Reiter „#{staffel.name}“ anklicken.") do
          sp = PARSER.parse_league(client.tm_post("tmpla.php", staffel.p))
          [sp, page_summary(sp)]
        end or return nil
      end
    end

    def team_step(pages)
      team = pages.flat_map(&:teams).find { |t| t.cc_id.to_s == @selection[:team].to_s } or return
      step("Kader #{team.name}", "In der Tabelle die Mannschaft „#{team.name}“ anklicken.") do
        tp = PARSER.parse_team(client.tm_post("tmtea.php", team.p))
        [tp, {"verein_cc_id" => tp.club_cc_id, "spieler" => tp.members.map { |m| "#{m.name} [#{m.dbu_nr}]" }}]
      end
    end

    def dry_run(overview, entry, page)
      branch = Branch.find_by_name(entry.branch)
      # Wie im Nachtlauf: gleichnamige Ligen derselben Sparte werden über die Wettbewerbsgruppe zur Staffel.
      ambiguous = overview.leagues.count { |e| [e.name, e.branch] == [entry.name, entry.branch] } > 1
      opts = {league_details: true}
      counts = Hash.new(0)
      budget = {left: League::TM_DEFAULT_POST_BUDGET, deferred: 0}
      dry do
        if entry.staffeln > 1
          League.scrape_cc_tm_staffeln(region, season, entry, branch, page, client, PARSER, budget, counts, opts)
          counts.presence || :ohne_ergebnis
        else
          League.scrape_cc_tm_league_page(region, season, entry, branch, page, client.url_for("tmpla.php", p: entry.p),
            opts, staffel: (entry.group if ambiguous)) || :ohne_ergebnis
        end
      end
    end

    def entry_label(e) = "#{e.name} (#{e.branch}#{", #{e.group}" if e.group.present?}) [#{e.cc_id}]#{" · #{e.staffeln} Staffeln" if e.staffeln > 1}"

    def page_summary(page)
      {
        "name" => page.name, "wettbewerb" => page.competition, "sparte" => page.branch, "quelle" => page.source,
        "staffeln" => page.staffeln.map(&:name),
        "teams" => page.teams.map { |t| "#{t.name} [#{t.cc_id}]" },
        "tabelle" => page.standings.map { |s| "#{s.rank}. #{s.team_name} #{s.played} Sp. #{s.points} Pkt." },
        "partien" => page.parties.map { |r| "#{r.day_seqno}. #{r.date} #{r.team_a_name} – #{r.team_b_name} #{r.result}".squish }
      }
    end
  end
end
