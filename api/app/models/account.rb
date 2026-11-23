class Account < ApplicationRecord
  # Host login (WIP A4). Only the password check: sign-up, login and logout are our own JSON endpoints
  # (AuthController), and the session cookie is config/initializers/session_store.rb.
  devise :database_authenticatable

  has_many :live_sessions, dependent: :destroy

  normalizes :email, with: ->(email) { email.strip.downcase }
  normalizes :name, with: ->(name) { name.strip }

  validates :name, presence: true, length: { maximum: 80 }
  validates :email, presence: true, length: { maximum: 255 }, format: { with: URI::MailTo::EMAIL_REGEXP },
                    uniqueness: { message: "already has an account. Try logging in instead." }
  validates :password, presence: true, on: :create
  validates :password, length: { minimum: 8, maximum: 200 }, allow_nil: true
end
