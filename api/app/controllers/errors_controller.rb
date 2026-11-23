# Target of the catch-all route under /api, so unknown paths answer with the same JSON error as a missing record.
class ErrorsController < ApplicationController
  def not_found
    render json: { error: NOT_FOUND_MESSAGE }, status: :not_found
  end
end
