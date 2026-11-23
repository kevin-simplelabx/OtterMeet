FactoryBot.define do
  factory :timeline_block do
    live_session
    sequence(:position)
    block_type { "LOBBY" }
    title { "Lobby & check-in" }
    duration_estimate_sec { 300 }
    config { {} }

    # One trait per block type: `create(:timeline_block, :speed_quiz)`. Config starts from the activity's defaults.
    TimelineBlock::TYPES.each do |type|
      trait type.downcase.to_sym do
        block_type { type }
        title { type.titleize }
        config { Activities.defaults_for(type).deep_stringify_keys }
      end
    end
  end
end
