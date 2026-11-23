# A live event: one room code and QR code for the whole day, run as a timeline of activity blocks.
class LiveSession < ApplicationRecord
  STATUSES = %w[DRAFT LIVE COMPLETED].freeze
  ROOM_CODE_ALPHABET = %w[A B C D E F G H J K L M N P Q R S T U V W X Y Z 2 3 4 5 6 7 8 9].freeze
  ROOM_CODE_LENGTH = 6

  belongs_to :account
  has_many :timeline_blocks, -> { order(:position) }, dependent: :destroy, inverse_of: :live_session
  has_many :participants, dependent: :destroy
  has_many :qna_questions, dependent: :destroy

  normalizes :title, with: ->(title) { title.strip }

  validates :title, presence: true, length: { maximum: 120 }
  validates :status, inclusion: { in: STATUSES }
  validates :room_code, presence: true, uniqueness: true, length: { in: 4..6 }
  validate :one_live_session_per_account, if: -> { status == "LIVE" && will_save_change_to_status? }

  before_validation :assign_room_code, on: :create
  after_commit :touch_room_version

  scope :live, -> { where(status: "LIVE") }

  # How long attendee credentials keep working after the host finishes, so phones can still see the end screen.
  ATTENDEE_GRACE = 2.hours

  def live? = status == "LIVE"
  def active_block = timeline_blocks[active_block_index]

  # Attendees are only recognised while the room is live, or for ATTENDEE_GRACE after it ended (WIP B3).
  def open_to_attendees?
    live? || (status == "COMPLETED" && ended_at.present? && ended_at > ATTENDEE_GRACE.ago)
  end

  # What a new live session starts with; configs come from the activity defaults.
  DEFAULT_TIMELINE = [
    { block_type: "LOBBY", title: "Lobby & check-in", duration_estimate_sec: 600 },
    { block_type: "THIS_OR_THAT", title: "Crowd debate", duration_estimate_sec: 300 },
    { block_type: "QNA", title: "Town hall Q&A", duration_estimate_sec: 900 },
    { block_type: "FEEDBACK", title: "Survey & wrap", duration_estimate_sec: 300 }
  ].freeze

  def build_default_timeline
    DEFAULT_TIMELINE.each_with_index do |block, position|
      timeline_blocks.build(block.merge(position:, config: Activities.defaults_for(block[:block_type])))
    end
  end

  MAX_GROUPS = 60

  # Tables / groups the host set up (often assigned offline, e.g. project teams): [{ "code" => "3", "name" => "Table 3" }].
  def groups = Array(settings["groups"]).select { |g| g.is_a?(Hash) && g["code"].present? }
  def group_named(code) = groups.find { |g| g["code"] == code.to_s }

  # Cleans what the portal sends: codes are short and unique, names default to "Table <code>".
  def self.clean_groups(raw)
    Array(raw).first(MAX_GROUPS).filter_map do |g|
      g = g.respond_to?(:to_unsafe_h) ? g.to_unsafe_h : g.to_h
      code = g["code"].to_s.strip.first(20)
      next if code.blank?
      { "code" => code, "name" => g["name"].to_s.strip.first(60).presence || "Table #{code}" }
    end.uniq { |g| g["code"].downcase }
  end

  private

  # Tells connected channels to reload this session (status, active block, settings) before the next answer.
  def touch_room_version = LiveStore.touch_room(room_code)

  # Unambiguous codes (no 0/O, 1/I) are easy to read off a projector. Six characters (~890M codes) make guessing a
  # live room impractical; rooms made before that keep their 4-character code (validation allows 4..6).
  def assign_room_code
    self.room_code ||= loop do
      code = Array.new(ROOM_CODE_LENGTH) { ROOM_CODE_ALPHABET.sample }.join
      break code unless LiveSession.exists?(room_code: code)
    end
  end

  def one_live_session_per_account
    if account.live_sessions.live.where.not(id:).exists?
      errors.add(:base, "You’ve already got a session live. End that one before you launch another.")
    end
  end
end
