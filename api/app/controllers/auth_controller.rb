class AuthController < ApplicationController
  def signup
    account = Account.create!(params.permit(:name, :email, :password))
    sign_in(account)
    @account = account
    render "accounts/show", status: :created
  end

  def login
    account = Account.find_by(email: params[:email].to_s.strip.downcase)
    if account&.valid_password?(params[:password].to_s)
      sign_in(account)
      @account = account
      render "accounts/show"
    else
      render json: { error: "That email and password don’t match. Give it another go." }, status: :unauthorized
    end
  end

  def logout
    sign_out(:account)
    head :no_content
  end

  def me
    @account = current_account
    render "accounts/show"
  end
end
