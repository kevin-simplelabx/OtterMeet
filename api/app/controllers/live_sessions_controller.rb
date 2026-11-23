# Host-side CRUD for live sessions (events) and their timelines. Everything is scoped to the signed-in account.
class LiveSessionsController < ApplicationController
  # A blocks payload that isn't a list of objects (the builder always sends one): a 400, not a 500.
  class InvalidBlocks < StandardError; end

  rescue_from InvalidBlocks do
    render json: { error: "That timeline didn’t come through right. Refresh the page and try again." }, status: :bad_request
  end

  before_action :require_account!
  before_action :load_live_session, except: %i[index create question_bank word_packs]

  def index
    @live_sessions = current_account.live_sessions.includes(:timeline_blocks).order(updated_at: :desc)
  end

  def create
    @live_session = current_account.live_sessions.new(title: params[:title])
    @live_session.build_default_timeline
    @live_session.save!
    render :show, status: :created
  end

  def show; end

  def update
    @live_session.title = params[:title] if params.key?(:title)
    if params.key?(:settings)
      settings = params.require(:settings)
      @live_session.settings = @live_session.settings.merge(settings.permit(:allow_emoji_shower, :collect_game_feedback, :max_participants).to_h)
      @live_session.settings = @live_session.settings.merge("groups" => LiveSession.clean_groups(settings[:groups])) if settings.key?(:groups)
    end
    @live_session.save!
    LiveBroadcast.state(@live_session) if @live_session.live? && params.dig(:settings, :groups)
    render :show
  end

  # Saves the whole timeline in one go (see Timelines::UpdateBlocks). An empty list clears the timeline.
  def update_blocks
    raise ActionController::ParameterMissing, :blocks unless params.key?(:blocks)

    result = Timelines::UpdateBlocks.call(@live_session, block_attributes(params[:blocks]))
    return render json: { error: result.errors.first }, status: :unprocessable_content unless result.success?

    LiveBroadcast.state(@live_session) if @live_session.live?
    render :show
  end

  # Results for one block: the cockpit's private view (feedback answers stay off the projector).
  def block_results
    block = @live_session.timeline_blocks.find(params[:block_id])
    @block = block
    @results = Activities.results(block)
  end

  def question_bank
    render json: { questions: Activities::Content.question_bank }
  end

  def word_packs
    render json: { packs: Activities::Content.word_packs.map { |pk| { id: pk[:id], name: pk[:name], tribes: pk[:tribes].size, sample: pk[:tribes].first(3).map { |t| t[:name] } } } }
  end

  # A live room has people in it: the host ends it first.
  def destroy
    return render json: { error: "This session is live. End it before you delete it." }, status: :conflict if @live_session.live?

    @live_session.destroy!
    head :no_content
  end

  # Going live again on a live session (a double click, a second tab) leaves the running room where it is.
  def go_live
    return render :show if @live_session.live?

    @live_session.update!(status: "LIVE", active_block_index: 0, ended_at: nil)
    LiveClicker.new(@live_session).start!
    LiveBroadcast.state(@live_session)
    render :show
  end

  def finish
    @live_session.update!(status: "COMPLETED", ended_at: Time.current)
    LiveBroadcast.state(@live_session)
    render :show
  end

  private

  def load_live_session
    @live_session = current_account.live_sessions.includes(:timeline_blocks).find(params[:id])
  end

  # Each entry: { id?, block_type, title, duration_estimate_sec?, config? }. Scalars only for the plain fields (an
  # object there becomes nil and fails validation, 422); config is any object, else the activity defaults.
  def block_attributes(blocks)
    raise InvalidBlocks unless blocks.is_a?(Array) && blocks.all?(ActionController::Parameters)

    blocks.map do |b|
      attrs = b.slice(:id, :block_type, :title, :duration_estimate_sec).permit(:id, :block_type, :title, :duration_estimate_sec)
      config = b[:config].respond_to?(:permit!) ? b[:config].permit!.to_h : {}
      { id: attrs[:id], block_type: attrs[:block_type], title: attrs[:title], duration_estimate_sec: attrs[:duration_estimate_sec], config: }
    end
  end
end
