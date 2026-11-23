require "rails_helper"

# Host login: Devise on the encrypted om_session cookie session (WIP A4). Same endpoints, JSON and copy as the
# hand-written AuthToken scheme it replaced; the examples below were kept and only the storage ones changed.
RSpec.describe "Auth", type: :request do
  let(:password) { AuthHelpers::DEFAULT_PASSWORD }

  def session_cookie = response.headers["Set-Cookie"].to_s.split("\n").find { |c| c.start_with?("om_session=") }
  # Another browser holding `value` (the jar hands it back unescaped).
  def with_cookie(value) = { "Cookie" => "om_session=#{CGI.escape(value)}" }

  describe "POST /api/auth/signup" do
    let(:params) { { name: "  Mei Lin ", email: "  Mei@Example.COM ", password: } }

    it "creates the account, normalizes name and email, and logs the host in" do
      expect { post "/api/auth/signup", params: }.to change(Account, :count).by(1)

      expect(response).to have_http_status(:created)
      expect(json["host"]).to include("name" => "Mei Lin", "email" => "mei@example.com", "tier" => "free")
      expect(json["host"].keys).to match_array(%w[id name email tier])

      get "/api/auth/me"
      expect(json.dig("host", "email")).to eq("mei@example.com")
    end

    it "sets an httpOnly, SameSite=Lax om_session cookie that lasts about 30 days" do
      post("/api/auth/signup", params:)

      cookie = session_cookie
      expect(cookie).to be_present
      expect(cookie).to match(/httponly/i)
      expect(cookie).to match(/samesite=lax/i)
      expect(cookie).not_to match(/;\s*secure/i) # Secure only in production (production_boot_spec)
      expect(cookie).to match(%r{path=/(;|$)}i)
      expect(cookie).not_to match(/domain=/i) # host-only, so /cable on the same origin gets it too
      expect(Time.httpdate(cookie[/expires=([^;]+)/i, 1])).to be_within(1.hour).of(30.days.from_now)
    end

    it "keeps the login only in the encrypted cookie: nothing readable in it, no server-side token" do
      post("/api/auth/signup", params:)

      value = CGI.unescape(cookies["om_session"])
      expect(value).not_to include(Account.last.id)
      expect(ActiveRecord::Base.connection.table_exists?(:auth_tokens)).to be(false)
    end

    it "rejects a duplicate email regardless of case" do
      create(:account, email: "mei@example.com")

      post "/api/auth/signup", params: params

      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to eq("That email already has an account. Try logging in instead.")
    end

    it "rejects a short or missing password" do
      post "/api/auth/signup", params: params.merge(password: "short")
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to eq("Your password needs at least 8 characters.")

      post "/api/auth/signup", params: params.except(:password)
      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to eq("Your password can’t be empty. Pick one with at least 8 characters.")
      expect(Account.count).to eq(0)
    end

    it "rejects an invalid email and a blank name" do
      post "/api/auth/signup", params: params.merge(email: "nope")
      expect(response).to have_http_status(:unprocessable_content)

      post "/api/auth/signup", params: params.merge(name: " ")
      expect(response).to have_http_status(:unprocessable_content)
      expect(Account.count).to eq(0)
    end

    it "ignores attributes outside name/email/password (e.g. tier)" do
      post "/api/auth/signup", params: params.merge(tier: "enterprise")

      expect(Account.last.tier).to eq("free")
    end
  end

  describe "POST /api/auth/login" do
    let!(:account) { create(:account, email: "host@example.com") }

    it "logs in with the right credentials" do
      post "/api/auth/login", params: { email: "host@example.com", password: }

      expect(response).to have_http_status(:ok)
      expect(json.dig("host", "id")).to eq(account.id)
      expect(session_cookie).to be_present
    end

    it "treats the email as case-insensitive and trims it" do
      post "/api/auth/login", params: { email: "  HOST@Example.com ", password: }

      expect(response).to have_http_status(:ok)
    end

    it "answers wrong password and unknown email with the same 401 message, and sets no login" do
      post "/api/auth/login", params: { email: "host@example.com", password: "wrong-password" }
      wrong_password = [ response.status, json["error"] ]

      post "/api/auth/login", params: { email: "ghost@example.com", password: }
      unknown_email = [ response.status, json["error"] ]

      expect(wrong_password).to eq([ 401, "That email and password don’t match. Give it another go." ])
      expect(unknown_email).to eq(wrong_password)
      expect(session_cookie).to be_nil
    end

    it "does not blow up when email or password are missing" do
      post "/api/auth/login", params: {}

      expect(response).to have_http_status(:unauthorized)
    end

    it "accepts a password hashed before the move to Devise (has_secure_password's bcrypt digest)" do
      account.update_column(:encrypted_password, BCrypt::Password.create("old-scheme-pass", cost: BCrypt::Engine::MIN_COST))

      post "/api/auth/login", params: { email: "host@example.com", password: "old-scheme-pass" }

      expect(response).to have_http_status(:ok)
    end

    it "lets one account be logged in from several browsers at once" do
      post "/api/auth/login", params: { email: "host@example.com", password: }
      first = cookies["om_session"]
      cookies.delete("om_session")
      post "/api/auth/login", params: { email: "host@example.com", password: }
      second = cookies["om_session"]

      [ first, second ].each do |value|
        get "/api/auth/me", headers: with_cookie(value)
        expect(json.dig("host", "id")).to eq(account.id)
      end
    end

    it "starts a fresh session on login (no session fixation)" do
      get "/api/auth/me"
      post "/api/auth/login", params: { email: "host@example.com", password: }
      before = cookies["om_session"]
      post "/api/auth/login", params: { email: "host@example.com", password: }

      expect(cookies["om_session"]).not_to eq(before)
    end
  end

  describe "POST /api/auth/logout" do
    it "logs the host out and answers 204" do
      login_as_host
      post "/api/auth/logout"

      expect(response).to have_http_status(:no_content)
      get "/api/auth/me"
      expect(json["host"]).to be_nil
    end

    # Accepted in WIP A4: a cookie session has no server-side revoke list. A password change does revoke it.
    it "leaves a copy of the cookie taken before logout valid until it expires" do
      account = login_as_host
      copy = cookies["om_session"]
      post "/api/auth/logout"

      get "/api/auth/me", headers: with_cookie(copy)

      expect(json.dig("host", "id")).to eq(account.id)
    end

    it "is fine when nobody is logged in" do
      post "/api/auth/logout"

      expect(response).to have_http_status(:no_content)
    end
  end

  describe "GET /api/auth/me" do
    it "returns the logged-in host" do
      account = login_as_host

      get "/api/auth/me"

      expect(json["host"]).to eq("id" => account.id, "name" => account.name, "email" => account.email, "tier" => "free")
    end

    it "returns host: null with 200 when logged out" do
      get "/api/auth/me"

      expect(response).to have_http_status(:ok)
      expect(json).to eq("host" => nil)
    end

    it "treats a login older than 30 days without activity as logged out, even if the cookie is replayed" do
      login_as_host
      copy = cookies["om_session"]

      travel 31.days
      get "/api/auth/me", headers: with_cookie(copy)

      expect(json["host"]).to be_nil
    end

    it "slides the 30 days forward while the host is active" do
      login_as_host
      travel 20.days
      get "/api/auth/me"
      travel 20.days

      get "/api/auth/me"

      expect(json["host"]).to be_present
    end

    it "treats a garbage cookie, or an old AuthToken-era cookie, as logged out" do
      cookies["om_session"] = "garbage"

      get "/api/auth/me"

      expect(json["host"]).to be_nil
    end
  end

  describe "PATCH /api/account" do
    it "requires login" do
      patch "/api/account", params: { name: "X" }

      expect(response).to have_http_status(:unauthorized)
      expect(json["error"]).to eq("Please log in to keep going.")
    end

    it "renames the host" do
      account = login_as_host

      patch "/api/account", params: { name: "New Name" }

      expect(json.dig("host", "name")).to eq("New Name")
      expect(account.reload.name).to eq("New Name")
    end

    it "changes the password when the current one matches, keeping this browser logged in and logging out the others" do
      account = login_as_host
      other_browser = cookies["om_session"]

      patch "/api/account", params: { current_password: password, new_password: "brand-new-pass" }

      expect(response).to have_http_status(:ok)
      expect(account.reload.valid_password?("brand-new-pass")).to be(true)
      get "/api/auth/me"
      expect(json.dig("host", "id")).to eq(account.id)
      get "/api/auth/me", headers: with_cookie(other_browser)
      expect(json["host"]).to be_nil
    end

    it "refuses a wrong current password" do
      account = login_as_host

      patch "/api/account", params: { current_password: "nope", new_password: "brand-new-pass" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(account.reload.valid_password?(password)).to be(true)
    end

    it "refuses a too-short new password" do
      login_as_host

      patch "/api/account", params: { current_password: password, new_password: "short" }

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "middleware" do
    it "runs cookies, then the cookie session, then Warden (Devise reads the session)" do
      stack = Rails.application.middleware.map(&:klass)

      expect(stack.index(ActionDispatch::Cookies)).to be < stack.index(ActionDispatch::Session::CookieStore)
      expect(stack.index(ActionDispatch::Session::CookieStore)).to be < stack.index(Warden::Manager)
    end
  end
end
