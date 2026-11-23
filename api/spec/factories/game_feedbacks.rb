FactoryBot.define do
  factory :game_feedback do
    timeline_block { association :timeline_block, :speed_quiz }
    participant { association :participant, live_session: timeline_block.live_session }
    rating { "UP" }
    tag { nil }
  end
end
