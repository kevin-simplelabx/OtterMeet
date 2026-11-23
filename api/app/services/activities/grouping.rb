# Splitting a room into groups, shared by Split Words (tribes) and Imposter (tables).
module Activities
  module Grouping
    module_function

    # Sizes as equal as possible, e.g. 20 people into 3 tribes = 7, 7, 6.
    def split_evenly(people, n)
      base, extra = people.size.divmod(n)
      sizes = Array.new(n) { |i| base + (i < extra ? 1 : 0) }
      rest = people.dup
      sizes.map { |s| rest.shift(s) }
    end
  end
end
