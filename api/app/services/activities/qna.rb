# Town Hall Q&A block (spec module 6): puts the feed on every screen. Asking, upvoting and vetting work during
# any block and live in LiveQna, not here.
module Activities
  class Qna < Base
    def view(_step) = { kind: "QNA" }
  end
end
