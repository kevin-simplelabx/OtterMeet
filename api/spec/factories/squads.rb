FactoryBot.define do
  factory :squad do
    timeline_block
    sequence(:squad_number)
    master_tribe_name { "Kopitiam Breakfast" }
    round { 0 }
  end

  factory :squad_membership do
    squad
    participant { association :participant, live_session: squad.timeline_block.live_session }
    assigned_word { "Kaya" }
    assigned_role { "CIVILIAN" }
    pair_number { 0 }
  end
end
