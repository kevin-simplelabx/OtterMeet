# Stage and phones: what everyone may see.
json.(question, :id, :content)
json.author question.author_name
json.upvotes question.upvotes_count
json.status question.status
