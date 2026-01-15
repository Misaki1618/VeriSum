# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.1].define(version: 2026_01_10_035500) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "plpgsql"

  create_table "papers", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.jsonb "meta", default: {}, null: false
    t.jsonb "original", default: {}, null: false
    t.jsonb "summary", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["meta"], name: "index_papers_on_meta", using: :gin
    t.index ["original"], name: "index_papers_on_original", using: :gin
    t.index ["summary"], name: "index_papers_on_summary", using: :gin
    t.index ["user_id"], name: "index_papers_on_user_id"
  end

  create_table "qas", force: :cascade do |t|
    t.bigint "paper_id", null: false
    t.string "question", null: false
    t.jsonb "context", default: {}, null: false
    t.jsonb "answer", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["answer"], name: "index_qas_on_answer", using: :gin
    t.index ["context"], name: "index_qas_on_context", using: :gin
    t.index ["paper_id"], name: "index_qas_on_paper_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", null: false
    t.string "password", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
  end

  add_foreign_key "papers", "users"
  add_foreign_key "qas", "papers"
end
