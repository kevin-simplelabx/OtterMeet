# `me` answers { host: null } with 200 when nobody is logged in; the web client relies on it.
if @account
  json.host do
    json.partial! "accounts/account", account: @account
  end
else
  json.host nil
end
