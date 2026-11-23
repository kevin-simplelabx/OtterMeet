class ApplicationController < ActionController::API
  include ActionController::Cookies # attendee room cookies (JoinController)

  NOT_FOUND_MESSAGE = "We couldn’t find that one. It may have drifted off.".freeze
  BAD_REQUEST_MESSAGE = "That request came through garbled. Refresh the page and try again.".freeze

  before_action { request.format = :json } # every endpoint is JSON; lets Jbuilder views resolve whatever Accept says

  rescue_from ActiveRecord::RecordInvalid do |e|
    render json: { error: e.record.errors.full_messages.first }, status: :unprocessable_content
  end
  rescue_from ActiveRecord::RecordNotFound do
    render json: { error: NOT_FOUND_MESSAGE }, status: :not_found
  end
  rescue_from ActionController::ParameterMissing do |e|
    render json: { error: "Something’s missing from that request (#{e.param})." }, status: :bad_request
  end
  rescue_from ActionDispatch::Http::Parameters::ParseError do
    render json: { error: BAD_REQUEST_MESSAGE }, status: :bad_request
  end

  private

  # current_account, sign_in and sign_out come from Devise (session cookie: config/initializers/session_store.rb).
  # Our own 401 instead of authenticate_account!, so the copy and JSON shape stay the web app's.
  def require_account!
    render json: { error: "Please log in to keep going." }, status: :unauthorized unless current_account
  end
end
