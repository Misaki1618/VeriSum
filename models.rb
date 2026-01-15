require 'bundler/setup'
Bundler.require



  ActiveRecord::Base.establish_connection


# User モデル
class User < ActiveRecord::Base
  self.table_name = 'users'
  
  has_many :papers, dependent: :destroy
  
  validates :email, presence: true, uniqueness: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :password, presence: true, length: { minimum: 8 }
  
  # パスワードの暗号化処理はapp.rbで行う
end

# Paper モデル
class Paper < ActiveRecord::Base
  self.table_name = 'papers'
  
  belongs_to :user
  has_many :qas, dependent: :destroy
  
  validates :user_id, presence: true
  
  # JSONBカラムのデフォルト値設定（バリデーションエラーを回避）
  after_initialize do |paper|
    paper.meta ||= {}
    paper.original ||= { status: "empty" }
    paper.summary ||= { status: "empty" }
  end
end

# QA モデル
class Qa < ActiveRecord::Base
  self.table_name = 'qas'
  
  belongs_to :paper
  
  validates :paper_id, presence: true
  validates :question, presence: true
  
  # JSONBカラムのデフォルト値設定
  after_initialize do |qa|
    qa.context ||= {}
    qa.answer ||= {}
  end
end
