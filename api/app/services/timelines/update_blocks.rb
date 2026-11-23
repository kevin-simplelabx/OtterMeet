module Timelines
  # Saves a whole timeline in one go, which is what the drag-and-drop builder sends. Blocks keep their ids
  # (and so their votes and answers); only blocks left out are deleted. All or nothing: one invalid block
  # rolls the lot back and comes back as errors instead of raising.
  #
  # Each entry is a hash with :id (optional), :block_type, :title, :duration_estimate_sec and :config.
  # Ids that belong to another live session are ignored (a fresh block is created instead).
  class UpdateBlocks
    DEFAULT_DURATION_SEC = 300

    Result = Struct.new(:live_session, :errors, keyword_init: true) do
      def success? = errors.empty?
    end

    def self.call(...) = new(...).call

    def initialize(live_session, blocks)
      @live_session = live_session
      @blocks = blocks
    end

    def call
      LiveSession.transaction do
        existing = @live_session.timeline_blocks.index_by(&:id)
        kept = @blocks.each_with_index.map { |attrs, position| save_block(existing[attrs[:id]], attrs, position).id }
        @live_session.timeline_blocks.where.not(id: kept).destroy_all
        @live_session.update!(active_block_index: [ @live_session.active_block_index, @blocks.size - 1 ].min.clamp(0..))
      end
      Result.new(live_session: @live_session.reload, errors: [])
    rescue ActiveRecord::RecordInvalid => e
      Result.new(live_session: @live_session, errors: e.record.errors.full_messages)
    end

    private

    def save_block(block, attrs, position)
      block ||= @live_session.timeline_blocks.new
      block.update!(position:, block_type: attrs[:block_type], title: attrs[:title],
                    duration_estimate_sec: attrs[:duration_estimate_sec] || DEFAULT_DURATION_SEC,
                    config: attrs[:config].presence || Activities.defaults_for(attrs[:block_type]))
      block
    end
  end
end
