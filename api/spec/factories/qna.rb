FactoryBot.define do
  factory :qna_question do
    live_session
    participant { association :participant, live_session: }
    sequence(:content) { |n| "Question number #{n}?" }
    status { "APPROVED" }

    trait :pending do
      status { "PENDING" }
    end

    trait :anonymous do
      is_anonymous { true }
    end
  end

  factory :qna_upvote do
    qna_question
    participant { association :participant, live_session: qna_question.live_session }
  end
end
