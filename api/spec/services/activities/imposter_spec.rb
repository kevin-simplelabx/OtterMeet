require "rails_helper"

RSpec.describe Activities::Imposter do
  let(:live_session) { create(:live_session, :live) }
  let(:config) { { "pack" => "pack1", "mode" => "blank", "rounds" => 2 } }
  let(:block) { create(:timeline_block, :imposter, live_session: live_session, position: 0, config:) }

  def activity = described_class.new(block)
  def people(n, **attrs) = create_list(:participant, n, live_session: live_session, **attrs)
  def squads(round = 0) = Squad.where(timeline_block: block, round:).includes(squad_memberships: :participant).order(:squad_number)
  def role_of(p, round = 0) = SquadMembership.joins(:squad).find_by(participant: p, squads: { timeline_block_id: block.id, round: })
  def imposter_of(squad) = squad.squad_memberships.find { |m| m.assigned_role == "IMPOSTER" }
  def civilians_of(squad) = squad.squad_memberships.select { |m| m.assigned_role == "CIVILIAN" }
  def deal(round = 0) = activity.deal!(round)
  def vote(voter, suspect, round = 0) = activity.respond!(round * 3 + 1, voter, { "suspect_id" => suspect.id })

  describe ".config" do
    it "clamps rounds to 1..5; only chameleon switches mode" do
      block.update!(config: { "mode" => "chameleon", "rounds" => 99 })
      expect(activity.config).to include(mode: "chameleon", rounds: 5)

      block.update!(config: { "mode" => "x", "rounds" => 3 })
      expect(activity.config).to include(mode: "blank", rounds: 3)
      expect(described_class.defaults).to eq(pack: "pack1", mode: "blank", rounds: 2)
    end

    it "falls back to the default 2 rounds when rounds is missing or 0" do
      block.update!(config: {})
      expect(activity.config).to eq(pack: "pack1", mode: "blank", rounds: 2)

      block.update!(config: { "rounds" => 0 })
      expect(activity.config[:rounds]).to eq(2)
    end
  end

  describe ".steps / .current" do
    it "takes three presses a round: words, vote, reveal" do
      expect(activity.steps).to eq(6)
      expect((0..5).map { |s| described_class.current(s) }).to eq([ [ 0, "words" ], [ 0, "vote" ], [ 0, "reveal" ], [ 1, "words" ], [ 1, "vote" ], [ 1, "reveal" ] ])
    end
  end

  describe ".deal! round 0" do
    it "does nothing for fewer than 3 people" do
      people(2)

      deal

      expect(Squad.count).to eq(0)
    end

    it "makes tables of about 6 when there are no groups or Split Words tribes" do
      people(14)

      deal

      expect(squads.map { |s| s.squad_memberships.size }).to eq([ 5, 5, 4 ])
      expect(squads.map(&:master_tribe_name)).to eq([ "Table 1", "Table 2", "Table 3" ])
    end

    it "gives each table exactly one imposter, civilians sharing one word, and speaking order 1..n" do
      people(6)

      deal

      squad = squads.first
      expect(squad.squad_memberships.count { |m| m.assigned_role == "IMPOSTER" }).to eq(1)
      expect(civilians_of(squad).map(&:assigned_word).uniq.size).to eq(1)
      expect(squad.squad_memberships.map(&:speaking_order).sort).to eq((1..6).to_a)
      expect(squad.clue).to be_present
    end

    it "in blank mode the imposter has no word, only the category clue" do
      people(6)
      deal

      expect(imposter_of(squads.first).assigned_word).to be_nil
    end

    it "in chameleon mode the imposter gets a different word" do
      block.update!(config: config.merge("mode" => "chameleon"))
      people(6)
      deal

      squad = squads.first
      expect(imposter_of(squad).assigned_word).to be_present
      expect(imposter_of(squad).assigned_word).not_to eq(civilians_of(squad).first.assigned_word)
    end

    it "only seats connected people" do
      here = people(6)
      people(3, is_connected: false)

      deal

      expect(SquadMembership.pluck(:participant_id)).to match_array(here.map(&:id))
    end

    it "uses the host's groups when set, one table per group with 3 or more people, others fill in" do
      live_session.update!(settings: { "groups" => [ { "code" => "1", "name" => "Alpha" }, { "code" => "2", "name" => "Beta" }, { "code" => "3", "name" => "Tiny" } ] })
      alpha = people(4, group_code: "1")
      beta = people(3, group_code: "2")
      tiny = people(2, group_code: "3")
      loose = people(1)

      deal

      expect(squads.map(&:master_tribe_name)).to eq(%w[Alpha Beta])
      sat = squads.flat_map { |s| s.squad_memberships.map(&:participant) }
      expect(sat).to match_array(alpha + beta + tiny + loose) # small group and loose person are seated at the smallest tables
      expect(squads.find { |s| s.master_tribe_name == "Alpha" }.squad_memberships.size).to be >= 4
    end

    it "falls back to ordinary tables when groups exist but nobody is in a group of 3" do
      live_session.update!(settings: { "groups" => [ { "code" => "1", "name" => "Alpha" } ] })
      people(6)

      deal

      expect(squads.map(&:master_tribe_name)).to eq([ "Table 1" ])
    end

    it "reuses the tribes from the latest Split Words block before it" do
      split = create(:timeline_block, :split_words, live_session: live_session, position: 0)
      block.update!(position: 1)
      live_session.timeline_blocks.reset
      people(8)
      Activities::SplitWords.new(split).deal!
      tribe_name = Squad.find_by(timeline_block: split).master_tribe_name

      deal

      expect(squads.map(&:master_tribe_name)).to eq([ tribe_name ])
      expect(squads.first.squad_memberships.size).to eq(8)
    end
  end

  describe ".deal! round 1" do
    it "keeps the round-0 tables, minus leavers, plus arrivals, and picks a different imposter" do
      here = people(8)
      deal
      first_imposter = imposter_of(squads.first).participant_id
      here.last.update!(is_connected: false)
      newcomer = people(1).first

      deal(1)

      round1 = squads(1)
      seated = round1.flat_map { |s| s.squad_memberships.map(&:participant_id) }
      expect(seated).not_to include(here.last.id)
      expect(seated).to include(newcomer.id)
      expect(imposter_of(round1.first).participant_id).not_to eq(first_imposter)
    end
  end

  describe ".on_enter" do
    it "deals at the words step of each round, once" do
      people(6)

      activity.on_enter(0)
      ids = squads.pluck(:id)
      activity.on_enter(0)

      expect(squads.pluck(:id)).to eq(ids)
      expect(squads(1)).to be_empty
      activity.on_enter(3)
      expect(squads(1).size).to eq(1)
    end

    it "does not deal at vote or reveal steps" do
      people(6)

      activity.on_enter(1)

      expect(Squad.count).to eq(0)
    end
  end

  describe ".respond! voting" do
    let!(:crowd) { people(6) }
    let(:squad) { squads.first }
    let(:bad) { imposter_of(squad).participant }
    let(:good) { civilians_of(squad).map(&:participant) }

    before { deal }

    it "records a vote for a tablemate and returns the whole table to refresh" do
      result = vote(good[0], bad)

      expect(Response.find_by(participant: good[0], key: "vote0").value).to eq(bad.id)
      expect(result).to match_array(crowd)
    end

    it "lets people change their vote" do
      vote(good[0], bad)
      vote(good[0], good[1])

      expect(Response.where(participant: good[0], key: "vote0").pluck(:value)).to eq([ good[1].id ])
    end

    it "refuses voting for yourself, for someone at another table or for nobody" do
      [ good[0].id, SecureRandom.uuid, nil ].each do |id|
        expect { activity.respond!(1, good[0], { "suspect_id" => id }) }
          .to raise_error(ArgumentError, "Pick someone at your table (not yourself).")
      end
    end

    it "refuses people who are not at a table this round" do
      late = people(1).first

      expect { activity.respond!(1, late, { "suspect_id" => bad.id }) }
        .to raise_error(ArgumentError, "You’re not at a table this round. Enjoy the show.")
    end

    it "refuses anything at the words step, and a plain vote at the reveal step" do
      expect { activity.respond!(0, good[0], { "suspect_id" => bad.id }) }.to raise_error(ArgumentError, "Hold tight, it’s not time for that yet.")
      expect { activity.respond!(2, good[0], { "suspect_id" => bad.id }) }.to raise_error(ArgumentError, "Hold tight, it’s not time for that yet.")
    end
  end

  describe "results and scoring" do
    let!(:crowd) { people(6) }
    let(:squad) { squads.first }
    let(:bad) { imposter_of(squad).participant }
    let(:good) { civilians_of(squad).map(&:participant) }

    before { deal }

    def reveal! = activity.on_enter(2)

    it "catches the imposter when they alone get the most votes" do
      good.first(3).each { |g| vote(g, bad) }
      vote(good[3], good[4])

      result = activity.table_results(0).first

      expect(result).to include(caught: true, votes: 4, players: 6, imposter: include(id: bad.id), word: civilians_of(squad).first.assigned_word)
    end

    it "does not catch them on a tie at the top, or when someone else gets the most votes" do
      vote(good[0], bad)
      vote(good[1], good[2])
      expect(activity.table_results(0).first[:caught]).to be(false)

      vote(good[3], good[2])
      expect(activity.table_results(0).first[:caught]).to be(false)
    end

    it "is not caught when nobody voted" do
      expect(activity.table_results(0).first).to include(caught: false, votes: 0, breath: nil)
    end

    it "gives +200 to every civilian when the table catches the imposter" do
      good.each { |g| vote(g, bad) }

      reveal!
      expect(good.map { |g| g.reload.total_score }).to all(eq(200))
      expect(bad.reload.total_score).to eq(0)
    end

    it "gives the imposter +300 for escaping" do
      reveal!

      expect(bad.reload.total_score).to eq(300)
      expect(good.map { |g| g.reload.total_score }).to all(eq(0))
    end

    it "scores a round only once however often the reveal is entered" do
      3.times { reveal! }

      expect(bad.reload.total_score).to eq(300)
    end

    it "scores each round separately" do
      reveal!
      deal(1)
      activity.on_enter(5)

      expect(Participant.sum(:total_score)).to eq(600) # nobody voted: the imposter escaped twice, +300 each
    end

    it "reports points changed (true) on the first reveal only, through Activities.on_enter too" do
      expect(Activities.on_enter(live_session, block, 2)).to be(true)
      expect(Activities.on_enter(live_session, block, 2)).to be(false)
      expect(Activities.on_enter(live_session, block, 0)).to be(false)
    end

    context "Last Breath" do
      before do
        freeze_time
        good.each { |g| vote(g, bad) }
        reveal!
      end

      def breathe(word, who = bad) = activity.respond!(2, who, { "guess" => word })

      it "shows a caught imposter's breath as pending, with 15 seconds on the clock" do
        view = activity.view(2)

        expect(view[:last_breath_ms]).to eq(15_000)
        expect(view[:results].first[:breath]).to eq("pending")
      end

      it "gives +300 and marks 'stolen' when the imposter guesses the word (any word of it, case and punctuation ignored)" do
        word = civilians_of(squad).first.assigned_word.split.first.upcase

        breathe("#{word}!!")

        expect(bad.reload.total_score).to eq(300)
        expect(activity.table_results(0).first[:breath]).to eq("stolen")
      end

      it "marks 'missed' on a wrong guess and gives nothing" do
        breathe("zzz")

        expect(bad.reload.total_score).to eq(0)
        expect(activity.table_results(0).first[:breath]).to eq("missed")
        expect(Response.find_by(participant: bad, key: "breath0").value).to include("guess" => "zzz", "correct" => false)
      end

      it "allows one guess only" do
        breathe("zzz")

        expect { breathe("again") }.to raise_error(ArgumentError, "You’ve already had your Last Breath.")
      end

      it "is for the caught imposter only" do
        expect { breathe("x", good[0]) }.to raise_error(ArgumentError, "Only a caught imposter gets a Last Breath.")
      end

      it "closes after 15 seconds plus 750ms of grace" do
        travel_to(Time.now + 15.8, with_usec: true)

        expect { breathe("x") }.to raise_error(ArgumentError, "Last Breath is over. So close.")
      end

      it "marks 'missed' once the 15 seconds pass with no guess" do
        travel 16.seconds

        expect(activity.table_results(0).first[:breath]).to eq("missed")
      end

      it "truncates a stored guess to 60 characters" do
        breathe("g" * 100)

        expect(Response.find_by(participant: bad, key: "breath0").value["guess"].size).to eq(60)
      end
    end

    it "refuses a guess from an imposter who was not caught" do
      reveal!

      expect { activity.respond!(2, bad, { "guess" => "x" }) }.to raise_error(ArgumentError, "Only a caught imposter gets a Last Breath.")
    end
  end

  describe ".mine" do
    let!(:crowd) { people(6) }
    let(:squad) { squads.first }
    let(:bad) { imposter_of(squad).participant }
    let(:good) { civilians_of(squad).first.participant }

    before { deal }

    it "is seated: false for someone without a table" do
      expect(activity.mine(0, people(1).first)).to eq(answers: {}, personal: { seated: false })
    end

    it "gives civilians the secret word and the imposter only the category (blank mode)" do
      expect(activity.mine(0, good)[:personal][:card]).to eq(imposter: false, word: civilians_of(squad).first.assigned_word, clue: nil)
      expect(activity.mine(0, bad)[:personal][:card]).to eq(imposter: true, clue: squad.clue)
    end

    it "in chameleon mode the imposter sees a word like everyone else and is not told" do
      block.update!(config: config.merge("mode" => "chameleon"))

      card = activity.mine(0, bad)[:personal][:card]

      expect(card).to eq(imposter: false, word: imposter_of(squad).assigned_word, clue: nil)
    end

    it "lists the table in speaking order, and the viewer's own vote" do
      vote(good, bad)

      personal = activity.mine(1, good)[:personal]

      expect(personal).to include(seated: true, table: squad.master_tribe_name, vote: bad.id)
      expect(personal[:players].map { |p| p[:order] }).to eq((1..6).to_a)
    end

    it "adds the table's result and own breath on the reveal step" do
      freeze_time
      activity.on_enter(2)

      personal = activity.mine(2, bad)[:personal]

      expect(personal[:result]).to include(caught: false, you_were_imposter: true, your_guess: nil)
      expect(activity.mine(2, good)[:personal][:result][:you_were_imposter]).to be(false)
    end
  end

  describe ".view / .tally" do
    before { people(6) }

    it "words and vote steps show who sits where (speaking order), no results" do
      deal

      view = activity.view(0)

      expect(view).to include(kind: "IMPOSTER", round: 0, rounds: 2, phase: "words", mode: "blank")
      expect(view[:seating].first[:players].map { |p| p[:order] }).to eq((1..6).to_a)
      expect(view).not_to have_key(:results)
    end

    it "the reveal step shows results and the Last Breath time left, not the seating" do
      deal
      freeze_time
      activity.on_enter(2)

      view = activity.view(2)

      expect(view).to include(phase: "reveal", last_breath_ms: 15_000, results: have_attributes(size: 1))
      expect(view).not_to have_key(:seating)
    end

    it "tally counts players, tables, votes in and people still waiting for a seat" do
      deal
      waiting = people(1).first

      t = activity.tally(0)

      expect(t).to include(round: 0, phase: "words", players: 6, votes_in: 0, tables: 1)
      expect(t[:unseated]).to eq([ { id: waiting.id, nickname: waiting.nickname, avatar: waiting.avatar_icon } ])
      expect(t).not_to have_key(:results)
    end

    it "tally adds results on the reveal step" do
      deal
      freeze_time
      activity.on_enter(2)

      expect(activity.tally(2)).to include(results: be_an(Array))
    end

    it "loads the round's tables once per call, however often tally reads them" do
      deal
      freeze_time
      activity.on_enter(2)
      queries = []
      count = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(count, "sql.active_record") { activity.tally(2) }

      expect(queries.grep(/\ASELECT "squads"\.\* FROM "squads"/).size).to eq(1) # was 4: players, tables, seating, results
    end

    it "one instance shared across phones (mine_all) computes the results once" do
      deal
      freeze_time
      activity.on_enter(2)
      shared = activity
      queries = []
      count = ->(*, payload) { queries << payload[:sql] }

      ActiveSupport::Notifications.subscribed(count, "sql.active_record") { Participant.find_each { |p| shared.mine(2, p) } }

      expect(queries.grep(/\ASELECT "squads"\.\* FROM "squads"/).size).to eq(1)
    end
  end

  describe ".rescue!" do
    it "refuses outside the words phase" do
      expect { activity.rescue!(1) }.to raise_error(ArgumentError, "Latecomers get seated when the next round starts.")
    end

    it "deals the room if nobody has been dealt yet" do
      people(6)

      result = activity.rescue!(0)

      expect(result.size).to eq(6)
      expect(squads.size).to eq(1)
    end

    it "seats a latecomer as a civilian with the table's word, speaking last, at the smallest table" do
      people(9)
      deal # tables of 5 and 4
      late = people(1).first

      result = activity.rescue!(0)

      expect(result).to eq([ late ])
      seat = role_of(late)
      expect(seat).to have_attributes(assigned_role: "CIVILIAN", speaking_order: 5)
      expect(seat.squad.squad_memberships.size).to eq(5)
      expect(seat.assigned_word).to eq(civilians_of(seat.squad).first.assigned_word)
    end

    it "seats a latecomer at their own group's table when they have one" do
      live_session.update!(settings: { "groups" => [ { "code" => "1", "name" => "Alpha" }, { "code" => "2", "name" => "Beta" } ] })
      people(3, group_code: "1")
      people(5, group_code: "2")
      deal
      late = create(:participant, live_session: live_session, group_code: "2")

      activity.rescue!(0)

      expect(role_of(late).squad.master_tribe_name).to eq("Beta")
    end

    it "forgets the tables it read before seating, so the same instance sees the newcomer" do
      people(6)
      deal
      same = activity
      expect(same.tally(0)[:players]).to eq(6)
      people(1)

      same.rescue!(0)

      expect(same.tally(0)).to include(players: 7, unseated: [])
    end

    it "does nothing when nobody is unseated" do
      people(6)
      deal

      expect(activity.rescue!(0)).to eq([])
    end
  end

  describe "#mine_all (WIP C2)" do
    let!(:crowd) { people(13) }

    before do
      freeze_time
      deal
      squads.each { |squad| vote(squad.squad_memberships.first.participant, imposter_of(squad).participant) if squad.squad_memberships.first.assigned_role != "IMPOSTER" }
      activity.on_enter(2)
    end

    it "gives everyone the same personal view as asking about them alone, in every phase" do
      (0..2).each do |step|
        together = activity.mine_all(step, crowd)

        expect(crowd.map { |p| together[p.id] }).to eq(crowd.map { |p| activity.mine(step, p) })
      end
    end

    it "includes each person's vote and, on the reveal, their table's result" do
      voter = squads.flat_map(&:squad_memberships).find { |m| m.assigned_role == "CIVILIAN" && Response.exists?(participant: m.participant, key: "vote0") }.participant

      expect(activity.mine_all(1, crowd)[voter.id][:personal][:vote]).to be_present
      expect(activity.mine_all(2, crowd)[voter.id][:personal][:result]).to include(you_were_imposter: false, your_guess: nil)
    end

    it "marks people without a table as not seated" do
      late = people(1).first

      expect(activity.mine_all(0, [ late ])[late.id]).to eq(answers: {}, personal: { seated: false })
    end

    it "costs a handful of queries, however many phones" do
      [ 0, 1, 2 ].each do |step|
        small = sql_queries { activity.mine_all(step, crowd.first(2)) }.size
        all = sql_queries { activity.mine_all(step, crowd) }.size

        expect(all).to eq(small)
        expect(all).to be <= 9
      end
    end
  end
end
