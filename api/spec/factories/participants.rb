FactoryBot.define do
  factory :participant do
    live_session
    sequence(:nickname) { |n| "Otter #{n}" }
    avatar_icon { Participant::AVATARS.sample }
    # The raw token never reaches the database; pass `token:` to know it, e.g. create(:participant, token: "abc").
    transient { token { SecureRandom.urlsafe_base64(24) } }
    token_digest { Participant.digest(token) }
    is_connected { true }
    last_seen_at { Time.current }

    trait :disconnected do
      is_connected { false }
    end
  end
end
