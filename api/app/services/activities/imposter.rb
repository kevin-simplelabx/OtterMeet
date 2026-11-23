# Imposter (spec module 2): squad social deduction. Each round takes three presses:
#   step 3r     words: hold to reveal your card, then take turns giving one clue out loud
#   step 3r+1   vote:  tap who you think the imposter is
#   step 3r+2   reveal: caught imposters get 15 seconds of Last Breath to guess the word and steal points
# Squads come from the most recent Split Words tribes, or tables of about 6 if there were none. In "blank" mode the
# imposter knows and sees only the category; in "chameleon" mode they get a similar word and don't know.
module Activities
  class Imposter < Base
    self.game = true

    TABLE_SIZE = 6
    LAST_BREATH_MS = 15_000
    CAUGHT_POINTS = 200   # each civilian, when their table catches the imposter
    ESCAPE_POINTS = 300   # the imposter, when nobody catches them
    STEAL_POINTS = 300    # a caught imposter who guesses the word

    def self.defaults = { pack: "pack1", mode: "blank", rounds: 2 }
    def self.current(step) = [ step / 3, %w[words vote reveal][step % 3] ]

    def steps = config[:rounds] * 3

    # Memoized per instance (one call, or one mine_all for the whole room): a tally reads the tables four times.
    # Dealing and seating forget them.
    def squads(round)
      (@squads ||= {})[round] ||= Squad.where(timeline_block: block, round:).includes(squad_memberships: :participant).order(:squad_number).to_a
    end
    def dealt?(round) = Squad.exists?(timeline_block: block, round:)

    def on_enter(step)
      round, phase = self.class.current(step)
      deal!(round) if phase == "words" && !dealt?(round)
      return false unless phase == "reveal" && LiveStore.redis.set(revealed_key(round), now_ms, nx: true, ex: 2.days.to_i)
      score!(round)
      true
    end

    def revealed_at(round) = LiveStore.redis.get(revealed_key(round))&.to_i

    # --- dealing ---

    def deal!(round)
      tables = round.zero? ? first_tables : repeat_tables
      return if tables.empty?
      tribes = Content.pack(config[:pack])[:tribes].shuffle
      last_imposters = round.zero? ? [] : squads(round - 1).flat_map(&:squad_memberships).select { |m| m.assigned_role == "IMPOSTER" }.map(&:participant_id)
      Squad.transaction do
        tables.each_with_index do |(name, members), i|
          tribe = tribes[i % tribes.size]
          real, decoy = tribe[:pairs].sample(2).map { |p| "#{p[:a]} #{p[:b]}" }
          imposter = (members.reject { |m| last_imposters.include?(m.id) }.presence || members).sample
          squad = Squad.create!(timeline_block: block, squad_number: i + 1, master_tribe_name: name, round:, clue: tribe[:name])
          members.shuffle.each_with_index do |person, order|
            is_imposter = person == imposter
            word = is_imposter ? (config[:mode] == "chameleon" ? decoy : nil) : real
            squad.squad_memberships.create!(participant: person, assigned_word: word, assigned_role: is_imposter ? "IMPOSTER" : "CIVILIAN",
                                            speaking_order: order + 1)
          end
        end
      end
      forget_tables!
    end

    # Rescue (cockpit button / S key) while cards are being read: latecomers join the smallest table as
    # civilians with that table's word, speaking last. Returns the people seated.
    def rescue!(step)
      round, phase = self.class.current(step)
      raise ArgumentError, "Latecomers get seated when the next round starts." unless phase == "words"
      unless dealt?(round)
        deal!(round)
        return live_session.participants.where(is_connected: true).to_a
      end
      tables = squads(round).to_a
      seated = tables.flat_map { |s| s.squad_memberships.map(&:participant_id) }
      newcomers = live_session.participants.where(is_connected: true).where.not(id: seated).to_a
      newcomers.each do |person|
        own = live_session.group_named(person.group_code)&.dig("name")
        squad = tables.find { |s| own && s.master_tribe_name == own } || tables.min_by { |s| s.squad_memberships.reload.size }
        word = squad.squad_memberships.find { |m| m.assigned_role == "CIVILIAN" }&.assigned_word
        squad.squad_memberships.create!(participant: person, assigned_word: word, assigned_role: "CIVILIAN",
                                        speaking_order: squad.squad_memberships.maximum(:speaking_order).to_i + 1)
      end
      forget_tables!
      newcomers
    end

    # Someone joined while cards are being read: seat them now. During the vote and reveal they wait for the next round.
    def seat_latecomer!(step)
      round, phase = self.class.current(step)
      rescue!(step) if phase == "words" && dealt?(round)
    end

    # --- results ---

    # Per table: who the imposter was, whether the table caught them, and their Last Breath.
    def table_results(round) = (@table_results ||= {})[round] ||= compute_table_results(round)

    # --- answers ---

    def respond!(step, participant, data)
      round, phase = self.class.current(step)
      me = membership(round, participant)
      raise ArgumentError, "You’re not at a table this round. Enjoy the show." unless me

      if phase == "vote"
        suspect = SquadMembership.where(squad_id: me.squad_id).where.not(participant_id: participant.id).find_by(participant_id: data["suspect_id"])
        raise ArgumentError, "Pick someone at your table (not yourself)." unless suspect
        Response.record!(block, participant, "vote#{round}", suspect.participant_id)
      elsif phase == "reveal" && data.key?("guess")
        result = table_results(round).find { |r| r[:number] == me.squad.squad_number }
        raise ArgumentError, "Only a caught imposter gets a Last Breath." unless result[:caught] && result.dig(:imposter, :id) == participant.id
        raise ArgumentError, "Last Breath is over. So close." if now_ms - revealed_at(round).to_i > LAST_BREATH_MS + 750
        correct = Content.same_words?(data["guess"], result[:word]) || result[:word].to_s.split.any? { |w| Content.same_words?(data["guess"], w) }
        inserted = Response.insert({ timeline_block_id: block.id, participant_id: participant.id, key: "breath#{round}",
                                     value: { guess: data["guess"].to_s.first(60), correct: } },
                                   unique_by: :idx_responses_unique, record_timestamps: true)
        raise ArgumentError, "You’ve already had your Last Breath." if inserted.rows.empty?
        Participant.where(id: participant.id).update_all([ "total_score = total_score + ?", STEAL_POINTS ]) if correct
      else
        raise ArgumentError, "Hold tight, it’s not time for that yet."
      end
      SquadMembership.where(squad_id: me.squad_id).includes(:participant).map(&:participant)
    end

    # --- what screens see ---

    def view(step)
      round, phase = self.class.current(step)
      base = { kind: "IMPOSTER", round:, rounds: config[:rounds], phase:, mode: config[:mode] }
      return base.merge(seating: seating(round)) unless phase == "reveal"
      remaining = [ revealed_at(round).to_i + LAST_BREATH_MS - now_ms, 0 ].max
      base.merge(results: table_results(round), last_breath_ms: remaining)
    end

    def tally(step)
      round, phase = self.class.current(step)
      players = squads(round).sum { |s| s.squad_memberships.size }
      waiting = unseated(round).map { |p| { id: p.id, nickname: p.nickname, avatar: p.avatar_icon } }
      data = { round:, phase:, players:, votes_in: Response.where(timeline_block: block, key: "vote#{round}").count, tables: squads(round).size,
               unseated: waiting, seating: seating(round) }
      phase == "reveal" ? data.merge(results: table_results(round)) : data
    end

    # Tables come from squads(round) (memoized, three queries for the whole round), votes and Last Breaths from one
    # query each for the whole group; the rest is built in memory.
    def mine_all(step, participants)
      round, phase = self.class.current(step)
      ids = participants.map(&:id)
      seats = squads(round).flat_map { |squad| squad.squad_memberships.map { |m| [ m.participant_id, [ squad, m ] ] } }.to_h
      votes = Response.where(timeline_block: block, participant_id: ids, key: "vote#{round}").pluck(:participant_id, :value).to_h
      breaths = phase == "reveal" ? Response.where(timeline_block: block, participant_id: ids, key: "breath#{round}").pluck(:participant_id, :value).to_h : {}
      results = phase == "reveal" ? table_results(round).index_by { |r| r[:number] } : {}
      last_breath_ms = [ revealed_at(round).to_i + LAST_BREATH_MS - now_ms, 0 ].max if phase == "reveal"
      chameleon = config[:mode] == "chameleon"
      participants.to_h do |participant|
        squad, me = seats[participant.id]
        next [ participant.id, { answers: {}, personal: { seated: false } } ] unless me
        imposter = me.assigned_role == "IMPOSTER"
        card = imposter && !chameleon ? { imposter: true, clue: squad.clue } : { imposter: false, word: me.assigned_word, clue: nil }
        personal = {
          seated: true, table: squad.master_tribe_name, order: me.speaking_order, card:,
          players: squad.squad_memberships.sort_by(&:speaking_order).map { |m| { id: m.participant_id, nickname: m.participant.nickname, avatar: m.participant.avatar_icon, order: m.speaking_order } },
          vote: votes[participant.id]
        }
        if phase == "reveal"
          personal[:result] = results[squad.squad_number].merge(you_were_imposter: imposter,
                                                                last_breath_ms:, your_guess: breaths[participant.id])
        end
        [ participant.id, { answers: {}, personal: } ]
      end
    end

    private

    def parse_config(c)
      { pack: Content.pack(c[:pack].to_s)[:id], mode: c[:mode] == "chameleon" ? "chameleon" : "blank",
        rounds: c[:rounds].to_i.zero? ? 2 : c[:rounds].to_i.clamp(1, 5) }
    end

    def forget_tables! = @squads = @table_results = nil

    def compute_table_results(round)
      votes = Response.where(timeline_block: block, key: "vote#{round}").pluck(:participant_id, :value).to_h
      breaths = Response.where(timeline_block: block, key: "breath#{round}").pluck(:participant_id, :value).to_h
      squads(round).map do |s|
        ms = s.squad_memberships
        imposter = ms.find { |m| m.assigned_role == "IMPOSTER" }
        counts = ms.filter_map { |m| votes[m.participant_id] }.tally
        top = counts.values.max
        suspects = counts.select { |_, n| n == top }.keys
        caught = suspects.size == 1 && suspects.first == imposter&.participant_id
        breath = breaths[imposter&.participant_id]
        { number: s.squad_number, name: s.master_tribe_name, clue: s.clue,
          word: ms.find { |m| m.assigned_role == "CIVILIAN" }&.assigned_word,
          imposter: imposter && { id: imposter.participant_id, nickname: imposter.participant.nickname, avatar: imposter.participant.avatar_icon },
          caught:, votes: counts.values.sum, players: ms.size,
          breath: caught ? breath_status(round, breath) : nil }
      end
    end

    def revealed_key(round) = LiveStore.key("imposter", block.id, round, "revealed")

    # The host's own groups when set up, else tribes from the latest Split Words block, else tables of about 6.
    def first_tables
      return group_tables if live_session.groups.any?
      here = live_session.participants.where(is_connected: true).to_a
      split = live_session.timeline_blocks.select { |b| b.block_type == "SPLIT_WORDS" && b.position < block.position }.max_by(&:position)
      if split
        tribes = Squad.where(timeline_block: split, round: 0).includes(squad_memberships: :participant).order(:squad_number).map do |s|
          [ s.master_tribe_name, s.squad_memberships.map(&:participant) & here ]
        end.reject { |_, ms| ms.size < 3 }
        return seat_newcomers(tribes, (here - tribes.flat_map(&:last)).shuffle) if tribes.any?
      end
      return [] if here.size < 3
      numbered_tables(here)
    end

    # Later rounds keep the same tables, minus people who left, plus anyone who arrived since.
    def repeat_tables
      return group_tables if live_session.groups.any?
      tables = squads(0).map { |s| [ s.master_tribe_name, s.squad_memberships.map(&:participant).select(&:is_connected) ] }
      here = live_session.participants.where(is_connected: true).to_a
      seat_newcomers(tables, (here - tables.flat_map(&:last)).shuffle).reject { |_, ms| ms.size < 3 }
    end

    # One table per host group, read fresh each round so table changes count. A group needs 3 people here to
    # play on its own; smaller groups and people without a group fill the other tables.
    def group_tables
      here = live_session.participants.where(is_connected: true).to_a
      by_code = here.group_by(&:group_code)
      tables = live_session.groups.map { |g| [ g["name"], by_code[g["code"]] || [] ] }
      playing = tables.select { |_, ms| ms.size >= 3 }
      return numbered_tables(here) if playing.empty? && here.size >= 3
      seat_newcomers(playing, (here - playing.flat_map(&:last)).shuffle)
    end

    def numbered_tables(here)
      Grouping.split_evenly(here.shuffle, (here.size / TABLE_SIZE.to_f).ceil).each_with_index.map { |ms, i| [ "Table #{i + 1}", ms ] }
    end

    # Newcomers fill the smallest tables; a group of 3+ gets its own table once every table is full.
    def seat_newcomers(tables, newcomers)
      newcomers = newcomers.dup
      while newcomers.size >= 3 && tables.all? { |_, ms| ms.size >= TABLE_SIZE }
        tables << [ "Table #{tables.size + 1}", newcomers.shift(TABLE_SIZE) ]
      end
      newcomers.each { |p| tables.min_by { |_, ms| ms.size }.last << p } if tables.any?
      tables
    end

    def unseated(round)
      seated = SquadMembership.joins(:squad).where(squads: { timeline_block_id: block.id, round: }).select(:participant_id)
      live_session.participants.where(is_connected: true).where.not(id: seated)
    end

    def breath_status(round, breath)
      return breath["correct"] ? "stolen" : "missed" if breath
      now_ms - revealed_at(round).to_i > LAST_BREATH_MS ? "missed" : "pending"
    end

    def score!(round)
      table_results(round).each do |r|
        ms = SquadMembership.joins(:squad).where(squads: { timeline_block_id: block.id, round:, squad_number: r[:number] })
        if r[:caught]
          Participant.where(id: ms.where(assigned_role: "CIVILIAN").select(:participant_id)).update_all([ "total_score = total_score + ?", CAUGHT_POINTS ])
        elsif r[:imposter]
          Participant.where(id: r[:imposter][:id]).update_all([ "total_score = total_score + ?", ESCAPE_POINTS ])
        end
      end
    end

    def membership(round, participant)
      SquadMembership.joins(:squad).includes(:squad).find_by(participant:, squads: { timeline_block_id: block.id, round: })
    end

    # Who sits where, in speaking order. Shown on the stage so every table can find itself.
    def seating(round)
      squads(round).map do |s|
        { number: s.squad_number, name: s.master_tribe_name,
          players: s.squad_memberships.sort_by(&:speaking_order).map { |m| { nickname: m.participant.nickname, avatar: m.participant.avatar_icon, order: m.speaking_order } } }
      end
    end
  end
end
