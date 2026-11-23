require "rails_helper"

# Q&A rules. The channel spec covers the same actions end to end (QNA_ASKED/QNA_UPVOTED/QNA_FEED/QNA_QUEUE).
RSpec.describe LiveQna do
  let(:live_session) { create(:live_session, :live).tap { |ls| create(:timeline_block, :qna, live_session: ls, position: 0) } }
  let(:me) { create(:participant, live_session:) }
  let(:qna) { described_class.new(live_session) }
  let(:dirty) { LiveStore.redis.smembers(LiveStore.key("dirty")) }

  def question(status = "APPROVED", **attrs) = create(:qna_question, live_session:, status:, **attrs)

  describe "#ask!" do
    it "stores a pending question, anonymous only when asked, and marks the feed dirty" do
      qna.ask!(me, content: "Why otters?", anonymous: "true")
      qna.ask!(me, content: "And seals?", anonymous: nil)

      expect(live_session.qna_questions.order(:created_at).pluck(:content, :is_anonymous, :status))
        .to eq([ [ "Why otters?", true, "PENDING" ], [ "And seals?", false, "PENDING" ] ])
      expect(dirty).to eq([ "#{live_session.id}:qna" ])
    end

    it "raises RecordInvalid for an empty question" do
      expect { qna.ask!(me, content: "", anonymous: false) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(dirty).to be_empty
    end
  end

  describe "#asking_open? / #upvoting_open?" do
    it "asks in Q&A and holding blocks, upvotes only in Q&A" do
      block = live_session.active_block
      open = %w[QNA HOLDING SPEED_QUIZ LOBBY].map do |type|
        block.update_columns(block_type: type)
        [ type, qna.asking_open?, qna.upvoting_open? ]
      end

      expect(open).to eq([ [ "QNA", true, true ], [ "HOLDING", true, false ], [ "SPEED_QUIZ", false, false ], [ "LOBBY", false, false ] ])
    end

    it "is closed when the timeline is empty" do
      live_session.timeline_blocks.destroy_all
      live_session.timeline_blocks.reset

      expect([ qna.asking_open?, qna.upvoting_open? ]).to eq([ false, false ])
    end
  end

  describe "#toggle_upvote! / #upvoted_ids" do
    it "upvotes, then takes the upvote back" do
      q = question

      expect(qna.toggle_upvote!(me, q.id)).to be(true)
      expect(qna.upvoted_ids(me)).to eq([ q.id ])
      expect(qna.toggle_upvote!(me, q.id)).to be(true)
      expect(qna.upvoted_ids(me)).to eq([])
    end

    it "is false for a question that isn't approved, or belongs to another room" do
      other_room = create(:qna_question, status: "APPROVED")

      expect([ question("PENDING").id, question("REJECTED").id, other_room.id, "nope" ].map { |id| qna.toggle_upvote!(me, id) }).to all(be(false))
      expect(dirty).to be_empty
    end

    it "is false when a double tap loses the race" do
      q = question
      allow_any_instance_of(QnaUpvote).to receive(:save!).and_raise(ActiveRecord::RecordNotUnique)

      expect(qna.toggle_upvote!(me, q.id)).to be(false)
      expect(dirty).to be_empty
    end
  end

  describe "#moderate!" do
    it "approves, rejects and marks answered, then pushes the feed and queue" do
      q = question("PENDING")

      %w[approve answered reject].each do |decision|
        qna.moderate!(q.id, decision)
        expect(q.reload.status).to eq({ "approve" => "APPROVED", "answered" => "ANSWERED", "reject" => "REJECTED" }[decision])
      end
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session)).map { |b| b[:event] }).to eq(%w[QNA_FEED] * 3)
      expect(broadcasts_to(LiveBroadcast.host_stream(live_session)).map { |b| b[:event] }).to eq(%w[QNA_QUEUE] * 3)
    end

    it "toggles the spotlight, and takes it down when the spotlit question is answered or rejected" do
      q = question

      qna.moderate!(q.id, "spotlight")
      expect(LiveStore.spotlight(live_session)).to eq(q.id)
      qna.moderate!(q.id, "spotlight")
      expect(LiveStore.spotlight(live_session)).to be_nil

      qna.moderate!(q.id, "spotlight")
      qna.moderate!(q.id, "answered")
      expect(LiveStore.spotlight(live_session)).to be_nil
    end

    it "is false for an unknown question and sends nothing" do
      expect(qna.moderate!("nope", "approve")).to be(false)
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session))).to be_empty
    end
  end
end
