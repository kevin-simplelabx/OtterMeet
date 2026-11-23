class AccountsController < ApplicationController
  before_action :require_account!

  def update
    if params[:new_password].present?
      unless current_account.valid_password?(params[:current_password].to_s)
        return render json: { error: "That current password doesn’t match. Give it another go." }, status: :unprocessable_content
      end
      current_account.update!(password: params[:new_password])
      # A new password logs out every other browser (Devise checks the hash in the session); keep this one in.
      bypass_sign_in(current_account)
    end
    current_account.update!(name: params[:name]) if params.key?(:name)
    @account = current_account
    render "accounts/show"
  end
end
