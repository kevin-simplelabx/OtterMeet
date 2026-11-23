# An attendee who joined from their phone. No account: the phone keeps a random token in an HttpOnly cookie
# (one per room, om_pt_<CODE>) to rejoin. The token never travels in a URL (WIP B3).
class Participant < ApplicationRecord
  AVATARS = %w[🦦 🦊 🐻 🐼 🐨 🐯 🦁 🐸 🐵 🐧 🦉 🐙 🦄 🐳 🦋 🐢].freeze
  COOKIE_TTL = 7.days

  belongs_to :live_session

  normalizes :nickname, with: ->(name) { name.squish }

  validates :nickname, presence: true, length: { maximum: 24 },
                       uniqueness: { scope: :live_session_id, case_sensitive: false, message: "is already swimming in this room. Try another." }
  validates :avatar_icon, inclusion: { in: AVATARS }

  def self.issue!(attrs)
    raw = SecureRandom.urlsafe_base64(24)
    participant = create!(attrs.merge(token_digest: digest(raw), last_seen_at: Time.current))
    [ participant, raw ]
  end

  # Only the SHA-256 of the room token is stored; the phone keeps the raw one in its HttpOnly room cookie.
  def self.digest(raw) = Digest::SHA256.hexdigest(raw)

  def self.find_by_token(raw)
    find_by(token_digest: digest(raw)) if raw.present?
  end

  # Per room, so a phone that joined two rooms keeps both identities.
  def self.cookie_name(room_code) = "om_pt_#{room_code.to_s.upcase}"

  # The attendee `raw` belongs to, if they're in `live_session` and the room still lets attendees in.
  def self.authenticate(live_session, raw)
    live_session.participants.find_by_token(raw) if live_session&.open_to_attendees?
  end

  validate :group_is_one_of_the_hosts, if: -> { group_code.present? && will_save_change_to_group_code? }

  private

  def group_is_one_of_the_hosts
    errors.add(:group_code, "isn’t one of this room’s tables. Pick one from the list.") unless live_session.group_named(group_code)
  end
end
