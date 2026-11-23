json.block do
  json.partial! "timeline_blocks/timeline_block", block: @block
end
json.results @results
