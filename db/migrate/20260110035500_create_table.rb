class CreateTable < ActiveRecord::Migration[7.1]
  def change
    # usersテーブル
    create_table :users do |t|
      t.string :email, null: false
      t.string :password, null: false
      t.timestamps
    end

    add_index :users, :email, unique: true

    # papersテーブル
    create_table :papers do |t|
      t.references :user, null: false, foreign_key: true
      t.jsonb :meta, null: false, default: {}
      t.jsonb :original, null: false, default: {}
      t.jsonb :summary, null: false, default: {}
      t.timestamps
    end

    add_index :papers, :meta, using: :gin
    add_index :papers, :original, using: :gin
    add_index :papers, :summary, using: :gin

    # qaテーブル
    create_table :qas do |t|
      t.references :paper, null: false, foreign_key: true
      t.string :question, null: false
      t.jsonb :context, null: false, default: {}
      t.jsonb :answer, null: false, default: {}
      t.timestamps
    end

    add_index :qas, :context, using: :gin
    add_index :qas, :answer, using: :gin
  end
end