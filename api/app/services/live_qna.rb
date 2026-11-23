# Town Hall Q&A for a live session. Attendees ask during the Q&A block and holding blocks, and upvote only in the
# Q&A block (the phone shows the same: web/src/app/join/[code]/page.tsx); the host vets the queue and spotlights
# one question on the big screen at any time. Attendee changes reach screens through the ticker (batched); host
# decisions are pushed straight away.
class LiveQna
  ASK_BLOCKS = %w[QNA HOLDING].freeze
  UPVOTE_BLOCKS = %w[QNA].freeze

  attr_reader :live_session

  def initialize(live_session)
    @live_session = live_session
  end

  def asking_open? = ASK_BLOCKS.include?(live_session.active_block&.block_type)
  def upvoting_open? = UPVOTE_BLOCKS.include?(live_session.active_block&.block_type)

  # Raises ActiveRecord::RecordInvalid with a message for the phone. The caller checks asking_open?.
  def ask!(participant, content:, anonymous:)
    live_session.qna_questions.create!(participant:, content:, is_anonymous: ActiveModel::Type::Boolean.new.cast(anonymous) || false)
    LiveBroadcast.mark_qna_dirty(live_session)
  end

  # Upvotes an approved question, or takes the upvote back. False outside the Q&A block, when there's no such
  # approved question, or when a double tap lost the race.
  def toggle_upvote!(participant, question_id)
    return false unless upvoting_open?
    question = live_session.qna_questions.where(status: "APPROVED").find_by(id: question_id)
    return false unless question
    existing = question.qna_upvotes.find_by(participant:)
    existing ? existing.destroy! : question.qna_upvotes.create!(participant:)
    LiveBroadcast.mark_qna_dirty(live_session)
    true
  rescue ActiveRecord::RecordNotUnique
    false
  end

  def upvoted_ids(participant)
    QnaUpvote.joins(:qna_question).where(participant:, qna_questions: { live_session_id: live_session.id }).pluck(:qna_question_id)
  end

  # Approve, reject or mark answered; spotlight toggles the question on the big screen. Rejecting or answering
  # the spotlit question takes it down. An unknown decision changes nothing but still re-sends the feed.
  def moderate!(question_id, decision)
    question = live_session.qna_questions.find_by(id: question_id)
    return false unless question
    case decision
    when "approve" then question.update!(status: "APPROVED")
    when "reject" then question.update!(status: "REJECTED")
    when "answered" then question.update!(status: "ANSWERED")
    when "spotlight" then LiveStore.set_spotlight(live_session, LiveStore.spotlight(live_session) == question.id ? nil : question.id)
    end
    LiveStore.set_spotlight(live_session, nil) if %w[reject answered].include?(decision) && LiveStore.spotlight(live_session) == question.id
    LiveBroadcast.qna(live_session)
    true
  end
end
