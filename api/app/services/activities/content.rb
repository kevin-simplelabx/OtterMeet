# Built-in content the activities draw from: the This or That dilemmas and the word packs.
module Activities
  module Content
    module_function

    def word_packs
      @word_packs ||= YAML.load_file(Rails.root.join("config/content/word_packs.yml"), symbolize_names: true).freeze
    end

    def pack(id) = word_packs.find { |p| p[:id] == id } || word_packs.first

    def question_bank
      @question_bank ||= YAML.load_file(Rails.root.join("config/content/this_or_that.yml"), symbolize_names: true).freeze
    end

    # Lenient compare for typed guesses: case, spaces and punctuation don't matter.
    def same_words?(a, b) = squash(a) == squash(b)
    def squash(text) = text.to_s.downcase.gsub(/[^\p{L}\p{N}]/, "")
  end
end
