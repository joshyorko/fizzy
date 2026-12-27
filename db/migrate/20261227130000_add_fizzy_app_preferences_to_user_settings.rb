class AddFizzyAppPreferencesToUserSettings < ActiveRecord::Migration[8.2]
  def change
    add_column :user_settings, :fizzy_app_preferences, :json
  end
end
