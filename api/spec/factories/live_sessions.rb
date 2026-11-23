FactoryBot.define do
  factory :live_session do
    account
    sequence(:title) { |n| "Offsite #{n}" }
    status { "DRAFT" }

    trait :live do
      status { "LIVE" }
    end

    trait :completed do
      status { "COMPLETED" }
      ended_at { Time.current }
    end

    # One block per activity, in a sensible running order, configured with each activity's defaults.
    trait :with_full_timeline do
      after(:create) do |live_session|
        %w[LOBBY SPLIT_WORDS IMPOSTER THIS_OR_THAT WORD_CLOUD SPEED_QUIZ QNA FEEDBACK].each_with_index do |type, position|
          create(:timeline_block, type.downcase.to_sym, live_session:, position:)
        end
        live_session.timeline_blocks.reset
      end
    end

    trait :with_groups do
      settings { { "max_participants" => 150, "groups" => [ { "code" => "1", "name" => "Table 1" }, { "code" => "2", "name" => "Table 2" } ] } }
    end
  end
end
