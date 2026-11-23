# What every block's game logic looks like to the rest of the app. One instance per block, built per call by
# Activities.for(block), so config is parsed once per call and never outlives a timeline edit.
#   config                          the block's settings with defaults filled in
#   steps                           how many clicker presses it takes to get through it (step_count: at least 1)
#   view(step)                      what every screen sees right now (rides along in STATE)
#   tally(step)                     live results for the stage and cockpit (TALLY, throttled)
#   respond!(step, participant, data)   records one attendee answer; may return other participants whose phones
#                                   need a refresh; raises ArgumentError with a message for the phone
#   on_enter(step) / on_leave(step) the room arrives at a step / moves on to another block (start a timer, deal
#                                   words, score a reveal); true when they changed anyone's points
#   mine_all(step, participants)    what only each of these phones sees, as { participant.id => payload } built in as
#                                   few queries as possible, so a room of 150 costs about what one phone does
#                                   (override it and the activity is personal?). mine(step, participant) is the
#                                   one-person case of the same code.
#   rescue!(step)                   host's S key: seat latecomers; nil when the activity has no seats
#   seat_latecomer!(step)           someone joined mid-game: deal them in if it's under way; nil when not applicable
#   results                         the cockpit's private results for the block
module Activities
  class Base
    class_attribute :game, default: false, instance_writer: false

    def self.defaults = {}
    def self.game? = game
    def self.personal? = instance_method(:mine_all).owner != Base

    attr_reader :block, :live_session

    def initialize(block, live_session: block.live_session)
      @block = block
      @live_session = live_session
    end

    def config = @config ||= parse_config(block.config.deep_symbolize_keys)
    def steps = 1
    def step_count = [ steps, 1 ].max
    def view(_step) = nil
    def tally(_step) = nil
    def respond!(_step, _participant, _data) = raise(ArgumentError, "Nothing to answer here. Just enjoy the ride.")
    def on_enter(_step) = false
    def on_leave(_step) = false
    def mine(step, participant) = mine_all(step, [ participant ]).fetch(participant.id)

    def mine_all(_step, participants)
      answers = Hash.new { |hash, id| hash[id] = {} }
      Response.where(timeline_block: block, participant_id: participants.map(&:id)).pluck(:participant_id, :key, :value)
              .each { |id, key, value| answers[id][key] = value }
      participants.to_h { |participant| [ participant.id, { answers: answers[participant.id] } ] }
    end
    def rescue!(_step) = nil
    def seat_latecomer!(_step) = nil
    def results = tally(0)

    private

    def parse_config(_config) = block.config
    def now_ms = (Time.now.to_f * 1000).to_i
  end
end
