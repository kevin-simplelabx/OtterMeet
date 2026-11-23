FactoryBot.define do
  factory :response do
    timeline_block
    participant { association :participant, live_session: timeline_block.live_session }
    key { "q0" }
    value { "A" }
  end
end
