# Per-attendee limits on channel actions, counted in Redis (LiveStore, sliding window). Separate from rack-attack,
# which limits HTTP requests by IP. Declare a limit on the channel, then guard the action after checking who's
# calling, so hosts and strangers never use up an attendee's allowance:
#   rate_limit :reaction, limit: 6, per: :second
#   return unless within_rate_limit?(:reaction, participant)
module ApplicationCable
  module RateLimiting
    extend ActiveSupport::Concern

    included do
      class_attribute :rate_limits, instance_writer: false, default: {}
    end

    class_methods do
      def rate_limit(name, limit:, per:)
        raise ArgumentError, "per must be :second or :minute" unless %i[second minute].include?(per)
        self.rate_limits = rate_limits.merge(name => { limit:, per: })
      end
    end

    private

    def within_rate_limit?(name, who)
      rule = rate_limits.fetch(name)
      LiveStore.allow?("#{name}:#{who.id}", limit: rule[:limit], per: rule[:per] == :minute ? 1.minute : 1.second)
    end
  end
end
