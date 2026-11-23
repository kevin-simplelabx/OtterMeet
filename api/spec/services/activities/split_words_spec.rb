require "rails_helper"

RSpec.describe Activities::SplitWords do
  let(:live_session) { create(:live_session, :live) }
  let(:block) { create(:timeline_block, :split_words, live_session: live_session, position: 0) }

  def activity = described_class.new(block)
  def people(n, **attrs) = create_list(:participant, n, live_session: live_session, **attrs)
  def memberships = SquadMembership.joins(:squad).where(squads: { timeline_block_id: block.id, round: 0 })
  def membership_of(p) = memberships.find_by(participant: p)
  def pairs_of(squad) = squad.squad_memberships.group_by(&:pair_number).values

  describe ".config" do
    it "defaults the pack and fills missing prompts from the defaults, trimming to 160" do
      block.update!(config: { "pack" => "nope", "prompts" => [ "Mine", "", "p" * 200 ] })

      c = activity.config
      expect(c[:pack]).to eq("pack1")
      expect(c[:prompts][0]).to eq("Mine")
      expect(c[:prompts][1]).to eq(described_class.defaults[:prompts][1])
      expect(c[:prompts][2].size).to eq(160)
    end
  end

  describe ".steps / .phase" do
    it "is 3 steps: pairs, quads, squads (clamped)" do
      expect(activity.steps).to eq(3)
      expect([ -1, 0, 1, 2, 7 ].map { |s| described_class.phase(s) }).to eq(%w[pairs pairs quads squads squads])
    end
  end

  describe ".split_evenly" do
    it "makes groups as equal as possible" do
      expect(Activities::Grouping.split_evenly((1..20).to_a, 3).map(&:size)).to eq([ 7, 7, 6 ])
      expect(Activities::Grouping.split_evenly((1..8).to_a, 1).map(&:size)).to eq([ 8 ])
      expect(Activities::Grouping.split_evenly((1..9).to_a, 2).map(&:size)).to eq([ 5, 4 ])
    end
  end

  describe ".pairs_for" do
    it "pairs up, and folds a leftover single into the previous pair as a trio" do
      expect(described_class.pairs_for(%w[a b c d]).map(&:size)).to eq([ 2, 2 ])
      expect(described_class.pairs_for(%w[a b c d e]).map(&:size)).to eq([ 2, 3 ])
      expect(described_class.pairs_for(%w[a b c]).map(&:size)).to eq([ 3 ])
    end

    it "leaves a lone person alone (nothing to fold into)" do
      expect(described_class.pairs_for(%w[a]).map(&:size)).to eq([ 1 ])
    end
  end

  describe ".deal!" do
    it "does nothing for fewer than 2 connected people" do
      people(1)
      people(5, is_connected: false)

      activity.deal!

      expect(Squad.count).to eq(0)
    end

    it "seats 8 people in one tribe of 4 pairs, each pair holding the two halves of one pack pair" do
      people(8)

      activity.deal!

      squad = Squad.find_by!(timeline_block: block, round: 0)
      expect(squad).to have_attributes(squad_number: 1, round: 0)
      pairs = pairs_of(squad)
      expect(pairs.size).to eq(4)
      tribe = Activities::Content.pack("pack1")[:tribes].find { |t| t[:name] == squad.master_tribe_name }
      halves = tribe[:pairs].map { |pp| [ pp[:a], pp[:b] ].sort }
      pairs.each do |pair|
        expect(pair.size).to eq(2)
        expect(halves).to include(pair.map(&:assigned_word).sort)
      end
      expect(pairs.map { |pair| pair.map(&:assigned_word).sort }).to match_array(halves) # every pack pair used once
    end

    it "gives everyone a distinct 4-digit PIN, unique within the block" do
      people(40)

      activity.deal!

      pins = memberships.pluck(:verification_pin)
      expect(pins.size).to eq(40)
      expect(pins.uniq.size).to eq(40)
      expect(pins).to all(match(/\A\d{4}\z/))
    end

    it "makes a trio from the bracket word when a tribe has an odd number of people" do
      people(7)

      activity.deal!

      squad = Squad.find_by!(timeline_block: block)
      expect(pairs_of(squad).map(&:size).sort).to eq([ 2, 2, 3 ])
      trio = pairs_of(squad).find { |p| p.size == 3 }
      tribe = Activities::Content.pack("pack1")[:tribes].find { |t| t[:name] == squad.master_tribe_name }
      expect(tribe[:pairs].map { |pp| [ pp[:a], pp[:b], pp[:trio] ].sort }).to include(trio.map(&:assigned_word).sort)
    end

    it "splits a crowd into tribes of about 8 (20 people -> 3 squads of 7, 7, 6)" do
      people(20)

      activity.deal!

      squads = Squad.where(timeline_block: block).order(:squad_number)
      expect(squads.map { |s| s.squad_memberships.count }).to eq([ 7, 7, 6 ])
      expect(squads.map(&:squad_number)).to eq([ 1, 2, 3 ])
      expect(squads.map(&:master_tribe_name).uniq.size).to eq(3)
    end

    it "only deals people who are connected" do
      here = people(4)
      gone = people(2, is_connected: false)

      activity.deal!

      expect(memberships.pluck(:participant_id)).to match_array(here.map(&:id))
      expect(gone.map { |p| membership_of(p) }).to all(be_nil)
    end

    it "is triggered by on_enter at step 0 only once" do
      people(4)

      activity.on_enter(0)
      first = memberships.pluck(:id)
      people(2)
      activity.on_enter(0)

      expect(memberships.pluck(:id)).to eq(first)
    end

    it "does not deal on later steps" do
      people(4)

      activity.on_enter(1)

      expect(Squad.count).to eq(0)
    end
  end

  describe ".respond! (PIN match)" do
    let(:a) { people(1).first }
    let(:b) { people(1).first }
    let(:stranger) { people(1).first }

    before do
      squad = create(:squad, timeline_block: block)
      create(:squad_membership, squad:, participant: a, verification_pin: "1111", pair_number: 0, assigned_word: "Kaya")
      create(:squad_membership, squad:, participant: b, verification_pin: "2222", pair_number: 0, assigned_word: "Toast")
      other_pair = create(:participant, live_session: live_session)
      create(:squad_membership, squad:, participant: other_pair, verification_pin: "3333", pair_number: 1, assigned_word: "Boiled")
    end

    it "confirms both people when one types the other's PIN, and returns the partners to refresh" do
      result = activity.respond!(0, a, { "pin" => "2222" })

      expect([ membership_of(a), membership_of(b) ].map(&:confirmed)).to eq([ true, true ])
      expect(result).to eq([ b ])
    end

    it "ignores spaces and punctuation in the typed PIN" do
      activity.respond!(0, a, { "pin" => " 22-22 " })

      expect(membership_of(a).confirmed).to be(true)
    end

    it "rejects your own PIN, someone else's pair's PIN and junk" do
      [ "1111", "3333", "9999", "", nil ].each do |pin|
        expect { activity.respond!(0, a, { "pin" => pin }) }.to raise_error(ArgumentError, "That PIN isn’t your other half. Keep looking.")
      end
      expect(memberships.pluck(:confirmed)).to all(be(false))
    end

    it "refuses after the pairing round" do
      expect { activity.respond!(1, a, { "pin" => "2222" }) }
        .to raise_error(ArgumentError, "The pairing round is over. Follow your phone to find your tribe.")
    end

    it "tells someone with no word to ask the host" do
      expect { activity.respond!(0, stranger, { "pin" => "2222" }) }
        .to raise_error(ArgumentError, "You don’t have a word yet. Your host can slot you in.")
    end

    it "allows 5 PIN tries a minute (1 in 10,000 guess, so about 1 in 2,000 per minute), then asks you to take a breather" do
      freeze_time
      5.times { expect { activity.respond!(0, a, { "pin" => "0000" }) }.to raise_error(/isn’t your other half/) }

      expect { activity.respond!(0, a, { "pin" => "2222" }) }
        .to raise_error(ArgumentError, "That’s a lot of guesses. Take a breather and find your other half in person.")
      expect(membership_of(a).confirmed).to be(false)

      travel 1.minute
      expect { activity.respond!(0, a, { "pin" => "2222" }) }.not_to raise_error
    end

    it "does not let the throttle of one person block another" do
      freeze_time
      5.times { activity.respond!(0, a, { "pin" => "0000" }) rescue nil }

      expect { activity.respond!(0, b, { "pin" => "1111" }) }.not_to raise_error
    end

    context "with a trio" do
      let(:c) { create(:participant, live_session: live_session) }

      before { create(:squad_membership, squad: Squad.first, participant: c, verification_pin: "4444", pair_number: 0, assigned_word: "Butter") }

      it "confirms only the two involved; the pair counts as matched when all three have confirmed" do
        activity.respond!(0, a, { "pin" => "2222" })
        expect(membership_of(c).confirmed).to be(false)

        activity.respond!(0, c, { "pin" => "1111" })

        expect(memberships.where(pair_number: 0).pluck(:confirmed)).to all(be(true))
      end

      it "returns both other members as affected" do
        expect(activity.respond!(0, a, { "pin" => "2222" })).to match_array([ b, c ])
      end
    end
  end

  describe ".tally" do
    it "is empty before dealing, with dealt: false" do
      people(3)

      expect(activity.tally(0)).to include(matched_count: 0, total_count: 0, dealt: false)
      expect(activity.tally(0)[:stragglers].size).to eq(3) # connected but not dealt
    end

    it "counts people in fully confirmed pairs, and lists unconfirmed and undealt people as stragglers" do
      people(4)
      activity.deal!
      a = memberships.first
      partner = memberships.where(squad_id: a.squad_id, pair_number: a.pair_number).where.not(id: a.id).first
      activity.respond!(0, a.participant, { "pin" => partner.verification_pin })
      late = people(1).first

      t = activity.tally(0)

      expect(t).to include(matched_count: 2, total_count: 4, dealt: true)
      expect(t[:stragglers].map { |s| s[:id] }).to include(late.id)
      expect(t[:stragglers].map { |s| s[:id] }).not_to include(a.participant_id, partner.participant_id)
      expect(t[:stragglers].find { |s| s[:id] == late.id }).to include(word: nil, connected: true)
    end

    it "caps stragglers at 40" do
      people(45)

      expect(activity.tally(0)[:stragglers].size).to eq(40)
    end
  end

  describe ".mine" do
    it "is dealt: false before the deal" do
      expect(activity.mine(0, people(1).first)).to eq(answers: {}, personal: { dealt: false })
    end

    context "after dealing 4 people" do
      before do
        people(4)
        activity.deal!
      end

      let(:me) { memberships.first.participant }
      let(:mate) { memberships.where(squad_id: membership_of(me).squad_id, pair_number: membership_of(me).pair_number).where.not(participant_id: me.id).first }

      it "gives the word, own PIN, tribe and no partner details until matched" do
        personal = activity.mine(0, me)[:personal]

        expect(personal).to include(dealt: true, word: membership_of(me).assigned_word, pin: membership_of(me).verification_pin,
                                    trio: false, matched: false, confirmed: false, partners: [], tribe: membership_of(me).squad.master_tribe_name)
        expect(personal[:pair_phrase]).to be_present
        expect(personal[:tribe_phrases].size).to eq(2)
      end

      it "reveals the partner once confirmed, to both sides" do
        activity.respond!(0, me, { "pin" => mate.verification_pin })

        mine = activity.mine(0, me)[:personal]
        theirs = activity.mine(0, mate.participant)[:personal]

        expect(mine).to include(matched: true, confirmed: true, partners: [ { nickname: mate.participant.nickname, avatar: mate.participant.avatar_icon } ])
        expect(theirs[:partners].first[:nickname]).to eq(me.nickname)
      end

      it "gives a quad phrase pairing this pair with its neighbour pair (0 with 1, 2 with 3)" do
        personal = activity.mine(0, me)[:personal]

        expect(personal[:quad_phrase]).to be_present
        expect(personal[:quad_phrase]).not_to eq(personal[:pair_phrase])
      end
    end
  end

  describe ".order_words" do
    let(:pairs) { [ { a: "Kaya", b: "Toast", trio: "Butter" } ] }

    it "reads in pack order with the trio word first" do
      expect(described_class.order_words(pairs, %w[Toast Butter Kaya])).to eq("Butter Kaya Toast")
      expect(described_class.order_words(pairs, %w[Toast Kaya])).to eq("Kaya Toast")
    end

    it "falls back to the held order for words not in the pack" do
      expect(described_class.order_words(pairs, %w[Zed Yan])).to eq("Zed Yan")
    end
  end

  describe ".view" do
    it "shows the prompt for the step and hides tribes during pairing" do
      view = activity.view(0)

      expect(view).to eq(kind: "SPLIT_WORDS", phase: "pairs", prompt: described_class.defaults[:prompts][0], tribes: nil)
    end

    it "lists tribes with member avatars in quads and squads" do
      people(8)
      activity.deal!

      view = activity.view(2)

      expect(view[:phase]).to eq("squads")
      expect(view[:tribes].size).to eq(1)
      expect(view[:tribes].first).to include(number: 1, name: be_present)
      expect(view[:tribes].first[:avatars].size).to eq(8)
    end
  end

  describe ".rescue!" do
    it "deals the room if nobody has been dealt yet" do
      people(4)

      result = activity.rescue!(0)

      expect(memberships.count).to eq(4)
      expect(result.size).to eq(4)
    end

    it "does nothing when everyone connected is already placed" do
      people(4)
      activity.deal!

      expect(activity.rescue!(0)).to eq([])
    end

    it "pairs two strays into a new pair in the emptiest tribe, with PINs unused so far" do
      people(8)
      activity.deal!
      used = memberships.pluck(:verification_pin)
      late = people(2)

      result = activity.rescue!(0)

      expect(result).to match_array(late)
      expect(late.map { |p| membership_of(p).pair_number }.uniq.size).to eq(1)
      expect(late.map { |p| membership_of(p).verification_pin }).not_to include(*used)
      expect(memberships.pluck(:verification_pin).uniq.size).to eq(10)
    end

    it "slots a single stray into an existing pair as a trio, preferring a pair still searching" do
      people(8)
      activity.deal!
      matched = memberships.where(pair_number: 0)
      matched.update_all(confirmed: true)
      late = people(1).first

      activity.rescue!(0)

      mine = membership_of(late)
      expect(mine.pair_number).not_to eq(0)
      expect(memberships.where(squad_id: mine.squad_id, pair_number: mine.pair_number).count).to eq(3)
    end

    it "re-seats people whose whole pair has left, if they had not matched yet" do
      people(8)
      activity.deal!
      lonely = memberships.first
      partner = memberships.where(squad_id: lonely.squad_id, pair_number: lonely.pair_number).where.not(id: lonely.id).first
      partner.participant.update!(is_connected: false)

      result = activity.rescue!(0)

      expect(result).to eq([ lonely.participant ])
      expect(SquadMembership.exists?(lonely.id)).to be(false) # old seat removed, then re-placed as a stray alone
      expect(membership_of(lonely.participant)).to be_present
    end

    it "leaves a confirmed pair alone even if their partner dropped" do
      people(8)
      activity.deal!
      m = memberships.first
      mate = memberships.where(squad_id: m.squad_id, pair_number: m.pair_number).where.not(id: m.id).first
      activity.respond!(0, m.participant, { "pin" => mate.verification_pin })
      mate.participant.update!(is_connected: false)

      expect(activity.rescue!(0)).to eq([])
      expect(SquadMembership.exists?(m.id)).to be(true)
    end
  end

  describe "#mine_all (WIP C2)" do
    let!(:crowd) { people(11) }

    before { activity.deal! }

    it "gives everyone the same personal view as asking about them alone, matched pairs included" do
      # 11 people deal one trio, which needs both partners' PINs: take someone from a plain pair of two.
      me, mate = SquadMembership.where(participant: crowd).group_by { |m| [ m.squad_id, m.pair_number ] }.values.find { |ms| ms.size == 2 }
      activity.respond!(0, me.participant, { "pin" => mate.verification_pin })

      together = activity.mine_all(0, crowd)

      expect(crowd.map { |p| together[p.id] }).to eq(crowd.map { |p| activity.mine(0, p) })
      expect(together.values.map { |v| v[:personal][:dealt] }).to all(be(true))
      expect(together[me.participant_id][:personal]).to include(matched: true)
    end

    it "marks people without a seat as not dealt" do
      late = people(1).first

      expect(activity.mine_all(0, [ crowd.first, late ])[late.id]).to eq(answers: {}, personal: { dealt: false })
    end

    it "costs a handful of queries, however many phones" do
      three = activity.mine_all(0, crowd.first(3))
      expect(three.size).to eq(3)

      small = sql_queries { activity.mine_all(0, crowd.first(2)) }.size
      all = sql_queries { activity.mine_all(0, crowd) }.size

      expect(all).to eq(small)
      expect(all).to be <= 4
    end
  end
end
