FactoryBot.define do
  factory :account do
    sequence(:email) { |n| "host#{n}@example.com" }
    name { "Ocean Host" }
    password { AuthHelpers::DEFAULT_PASSWORD }
    tier { "free" }
  end
end
