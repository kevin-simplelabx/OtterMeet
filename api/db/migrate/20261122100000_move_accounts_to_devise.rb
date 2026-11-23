# WIP A4: host login moves to Devise. has_secure_password stored bcrypt hashes, which is what Devise keeps in
# encrypted_password, so existing passwords keep working. Logins now live in the encrypted session cookie, so the
# auth_tokens table goes (everyone logs in once more).
class MoveAccountsToDevise < ActiveRecord::Migration[8.1]
  def change
    rename_column :accounts, :password_digest, :encrypted_password

    drop_table :auth_tokens, id: :uuid do |t|
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.string :token_digest, null: false, index: { unique: true }
      t.datetime :expires_at, null: false
      t.timestamps
    end
  end
end
