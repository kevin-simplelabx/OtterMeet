# Cockpit vetting queue: the public fields plus who asked and when.
json.partial! "qna_questions/public", question: question
json.avatar question.is_anonymous ? nil : question.participant&.avatar_icon
json.created_at question.created_at
