# Demo room for local development, staging and load testing. Called from db/seeds.rb.
module DemoSeed
  ROOM_CODE = "RAFT"
  PARTICIPANTS = 150
  TABLES = 20
  RNG_SEED = 20_261_029

  ADJECTIVES = %w[Sleepy Bouncy Salty Fluffy Speedy Sneaky Jolly Mellow Brave Cheeky Dizzy Gentle Plucky Quirky Sunny Wobbly].freeze
  WORDS = %w[teamwork coffee growth ideas energy lunch curious tired excited focus laksa fun collaboration sunshine progress
             snacks inspired ready kopi stretch momentum].freeze
  QUESTIONS = [ "What's our biggest priority next quarter?", "Will the offsite become a yearly thing?", "How do we hear about promotions?",
               "Can we get more flexible hours?", "What's the plan for the new office?", "Who picks the next team lunch?",
               "Are we hiring this year?", "How will AI change our roles?", "Can we have a quiet room?",
               "What was the best decision last year?", "When do we get the Q4 numbers?", "Is there a budget for learning?" ].freeze

  module_function

  def run
    rng = Random.new(RNG_SEED)
    host = seed_host
    room = seed_room(host)
    blocks = room.timeline_blocks.index_by(&:block_type)
    people = seed_participants(room)
    seed_this_or_that(blocks["THIS_OR_THAT"], people, rng)
    seed_word_cloud(blocks["WORD_CLOUD"], people, rng)
    seed_speed_quiz(blocks["SPEED_QUIZ"], people, rng)
    seed_squads(room, blocks["SPLIT_WORDS"], blocks["IMPOSTER"], rng)
    seed_qna(room, people, rng)
    seed_feedback(blocks["FEEDBACK"], people, rng)
    seed_game_feedback(blocks.values_at("SPLIT_WORDS", "IMPOSTER", "THIS_OR_THAT", "WORD_CLOUD", "SPEED_QUIZ"), people, rng)
    puts "Seeded demo room #{ROOM_CODE} for #{host.email}: #{room.participants.count} attendees, #{Response.count} responses."
  end

  def seed_host
    password = ENV["SEED_HOST_PASSWORD"] || (Rails.env.production? ? abort("SEED_HOST_PASSWORD is required to seed demo data in production") : "ottermeet-demo")
    Account.find_or_create_by!(email: ENV.fetch("SEED_HOST_EMAIL", "host@ottermeet.test")) do |a|
      a.name = "Demo Host"
      a.password = password
    end
  end

  # One block per activity (all 7) plus the lobby, each with its default config.
  def seed_room(host)
    room = LiveSession.find_by(room_code: ROOM_CODE)
    return room if room
    groups = (1..TABLES).map { |n| { "code" => n.to_s, "name" => "Table #{n}" } }
    room = LiveSession.new(account: host, room_code: ROOM_CODE, title: "Demo Offsite", status: "LIVE")
    room.settings = room.settings.merge("max_participants" => PARTICIPANTS, "groups" => groups)
    plan = [ [ "LOBBY", "Lobby & check-in", 600 ], [ "SPLIT_WORDS", "Find your tribe", 600 ], [ "IMPOSTER", "Spot the imposter", 900 ],
            [ "THIS_OR_THAT", "Crowd debate", 300 ], [ "WORD_CLOUD", "One word check-in", 300 ], [ "SPEED_QUIZ", "Otter quiz", 600 ],
            [ "QNA", "Town hall Q&A", 900 ], [ "FEEDBACK", "Survey & wrap", 300 ] ]
    plan.each_with_index do |(type, title, seconds), position|
      room.timeline_blocks.build(position:, block_type: type, title:, duration_estimate_sec: seconds,
                                 config: Activities.defaults_for(type).deep_stringify_keys)
    end
    room.save!
    room
  end

  # Deterministic tokens (seed-participant-001...) so load tests and manual testing can act as any attendee.
  def seed_participants(room)
    now = Time.current
    rows = (1..PARTICIPANTS).map do |n|
      { live_session_id: room.id, nickname: "#{ADJECTIVES[n % ADJECTIVES.size]} Otter #{n}", avatar_icon: Participant::AVATARS[n % Participant::AVATARS.size],
        token_digest: Participant.digest(format("seed-participant-%03d", n)), group_code: ((n - 1) % TABLES + 1).to_s,
        is_connected: n % 10 != 0, last_seen_at: now, created_at: now, updated_at: now }
    end
    Participant.insert_all(rows, unique_by: :unique_nickname_per_live_session)
    room.participants.order(:nickname).to_a
  end

  # Inserts answers for the share of attendees that "replied"; skips blocks that already have answers.
  # The block returns { key => value } for one attendee.
  def answer(block, people, rng, share: 0.9)
    return if block.nil? || Response.exists?(timeline_block_id: block.id)
    rows = people.select { rng.rand < share }.flat_map do |p|
      yield(p).map { |key, value| { timeline_block_id: block.id, participant_id: p.id, key:, value: } }
    end
    Response.insert_all(rows, unique_by: :idx_responses_unique) if rows.any?
  end

  def seed_this_or_that(block, people, rng)
    questions = Activities::ThisOrThat.new(block).config[:questions].size
    answer(block, people, rng) { |_| (0...questions).to_h { |i| [ "q#{i}", rng.rand < 0.6 ? "A" : "B" ] } }
  end

  def seed_word_cloud(block, people, rng)
    answer(block, people, rng, share: 0.8) { |_| (0...rng.rand(1..3)).to_h { |i| [ "word#{i}", WORDS.sample(random: rng) ] } }
  end

  # Points follow the live formula (1000 for instant, 500 at the buzzer); totals are written to the leaderboard.
  def seed_speed_quiz(block, people, rng)
    return if block.nil? || Response.exists?(timeline_block_id: block.id)
    questions = Activities::SpeedQuiz.new(block).config[:questions]
    totals = Hash.new(0)
    answer(block, people, rng, share: 0.95) do |p|
      questions.each_with_index.to_h do |q, i|
        choice = rng.rand < 0.55 ? q[:correct] : rng.rand(4)
        ms = rng.rand(1500..(q[:seconds] * 1000))
        points = choice == q[:correct] ? (1000 - 500.0 * ms / (q[:seconds] * 1000)).round : 0
        totals[p.id] += points
        [ "q#{i}", { choice:, ms:, points: } ]
      end
    end
    totals.each { |id, score| Participant.where(id:).update_all(total_score: score) }
  end

  # Deals tribes/tables with the real activity code, then adds PIN confirmations and Imposter votes.
  def seed_squads(room, split_words, imposter, rng)
    if split_words && !Squad.exists?(timeline_block_id: split_words.id)
      Activities::SplitWords.new(split_words, live_session: room).deal!
      SquadMembership.joins(:squad).where(squads: { timeline_block_id: split_words.id }).update_all(confirmed: true)
    end
    return unless imposter && !Squad.exists?(timeline_block_id: imposter.id)
    Activities::Imposter.new(imposter, live_session: room).deal!(0)
    tables = SquadMembership.joins(:squad).where(squads: { timeline_block_id: imposter.id, round: 0 }).to_a.group_by(&:squad_id)
    rows = tables.values.flat_map do |table|
      table.map { |m| { timeline_block_id: imposter.id, participant_id: m.participant_id, key: "vote0", value: (table - [ m ]).sample(random: rng).participant_id } }
    end
    Response.insert_all(rows, unique_by: :idx_responses_unique) if rows.any?
  end

  def seed_qna(room, people, rng)
    return if room.qna_questions.exists?
    questions = QUESTIONS.each_with_index.map do |text, i|
      room.qna_questions.create!(content: text, participant: people.sample(random: rng), is_anonymous: i % 4 == 0,
                                 status: %w[APPROVED APPROVED APPROVED ANSWERED PENDING REJECTED][i % 6])
    end
    questions.each do |q|
      people.sample(rng.rand(0..40), random: rng).each { |p| QnaUpvote.create!(qna_question: q, participant: p) }
    end
  end

  def seed_feedback(block, people, rng)
    chips = Activities::Feedback.new(block).config[:questions].find { |q| q[:kind] == "chips" }[:options]
    comments = [ "More time on the games", "Longer lunch", "Loved the quiz", "Louder mics please", "All good!" ]
    answer(block, people, rng, share: 0.6) do |_|
      { "survey" => { "overall" => rng.rand(3..5), "best" => chips.sample(rng.rand(1..2), random: rng), "improve" => comments.sample(random: rng) } }
    end
  end

  def seed_game_feedback(blocks, people, rng)
    blocks.compact.each do |block|
      next if GameFeedback.exists?(timeline_block_id: block.id)
      now = Time.current
      rows = people.sample(people.size / 3, random: rng).map do |p|
        { timeline_block_id: block.id, participant_id: p.id, rating: rng.rand < 0.8 ? "UP" : "DOWN",
          tag: rng.rand < 0.5 ? GameFeedback::TAGS.sample(random: rng) : nil, created_at: now, updated_at: now }
      end
      GameFeedback.insert_all(rows)
    end
  end
end
