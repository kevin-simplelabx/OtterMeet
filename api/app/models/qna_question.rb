class QnaQuestion < ApplicationRecord
  STATUSES = %w[PENDING APPROVED REJECTED ANSWERED].freeze

  belongs_to :live_session
  belongs_to :participant, optional: true
  has_many :qna_upvotes, dependent: :delete_all

  normalizes :content, with: ->(text) { text.squish }

  validates :content, presence: true, length: { maximum: 280 }
  validates :status, inclusion: { in: STATUSES }

  scope :feed, -> { where(status: %w[APPROVED ANSWERED]).order(Arel.sql("CASE status WHEN 'APPROVED' THEN 0 ELSE 1 END"), upvotes_count: :desc, created_at: :asc) }

  def author_name = is_anonymous ? "Anonymous" : (participant&.nickname || "Anonymous")
end
