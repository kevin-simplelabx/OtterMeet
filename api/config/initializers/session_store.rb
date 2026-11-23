# Host login (WIP A4): Devise/Warden keep the signed-in account in Rails' encrypted cookie session. API-only apps
# ship without session middleware, so it is added here, in front of Warden, which reads the session.
#
# HttpOnly, SameSite=Lax, Path "/" and no Domain: sent to /api and to the /cable handshake on the same origin. Secure
# follows config.x.secure_cookies (on in production.rb), which is why this lives in an initializer: environment
# files have run by now. expire_after makes the cookie last 30 days and slide forward while the host is active.
Rails.application.config.session_store :cookie_store,
  key: "om_session", httponly: true, same_site: :lax, path: "/",
  secure: Rails.configuration.x.secure_cookies, expire_after: 30.days

Rails.application.config.middleware.insert_before Warden::Manager, ActionDispatch::Cookies
Rails.application.config.middleware.insert_before Warden::Manager, Rails.application.config.session_store,
                                                  Rails.application.config.session_options
