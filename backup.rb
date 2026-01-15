require 'sinatra'
require 'bundler/setup'
Bundler.require
require 'net/http'
require 'uri'
require 'json'
require 'logger'
require './models.rb'
require 'thread'
require 'active_support/all'
require 'dotenv'
require 'webrick'
require 'fileutils'
require 'digest'
Dotenv.load

enable :sessions
set :port, 4567

# ログレベルを設定
set :logging, true

# サーバー起動時のデバッグ情報
puts "=== VeriSum Server Starting ==="
puts "Environment: #{settings.environment}"
puts "Port: #{settings.port}"
puts "Session enabled: #{settings.sessions}"

# データベース接続確認
begin
  puts "Testing database connection..."
  User.connection.execute("SELECT 1")
  puts "Database connection: OK"
  puts "Users count: #{User.count}"
  puts "Papers count: #{Paper.count}"
rescue => e
  puts "Database connection ERROR: #{e.message}"
  puts "Please check your database configuration in models.rb"
end

# ログインページ表示
get '/login' do
  # 新規登録成功時のメッセージ表示
  if session[:registration_success]
    @success = 'アカウントが正常に作成されました。ログインしてください。'
    session.delete(:registration_success)
  end
  
  erb :login
end

# ログイン処理
post '/login' do
    email    = params[:email]
    password = params[:password]
  
    # 入力チェック
    if email.to_s.strip.empty? || password.to_s.strip.empty?
      @error = 'メールアドレスとパスワードを入力してください。'
      return erb :login
    end
  
    user = User.find_by(email: email)
  
    # ユーザー存在 & パスワード検証
    if user && BCrypt::Password.new(user.password) == password
        session[:user_id] = user.id
        session[:user_email] = user.email
      redirect '/workspace'
    else
      @error = 'メールアドレスまたはパスワードが正しくありません。'
      erb :login
    end
end

# 新規登録ページ表示
get '/register' do
  erb :register
end

# 新規登録処理
post '/register' do
  email = params[:email]
  password = params[:password]
  password_confirm = params[:password_confirm]
  terms = params[:terms]

  # 入力チェック
  if email.to_s.strip.empty? || password.to_s.strip.empty? || password_confirm.to_s.strip.empty?
    @error = 'すべての項目を入力してください。'
    return erb :register
  end

  # パスワード長チェック
  if password.length < 8
    @error = 'パスワードは8文字以上で入力してください。'
    return erb :register
  end

  # パスワード一致チェック
  if password != password_confirm
    @error = 'パスワードが一致しません。'
    return erb :register
  end

  # 利用規約チェック
  unless terms
    @error = '利用規約に同意してください。'
    return erb :register
  end

  # メールアドレス重複チェック
  existing_user = User.find_by(email: email)
  if existing_user
    @error = 'このメールアドレスは既に登録されています。'
    return erb :register
  end

  # ユーザー作成
  begin
    encrypted_password = BCrypt::Password.create(password)
    user = User.create!(
      email: email,
      password: encrypted_password
    )
    session[:user_id] = user.id
    session[:user_email] = user.email
    # 成功メッセージを設定してリダイレクト
    session[:registration_success] = true
    redirect '/'
  rescue => e
    @error = 'アカウントの作成に失敗しました。もう一度お試しください。'
    erb :register
  end
end

# ダッシュボード（ログイン後のページ）
get '/workspace' do
  # ログインチェック
  unless session[:user_id]
    redirect '/login'
  end
  
  @user_email = session[:user_email]
  @papers = Paper.where(user_id: session[:user_id]).order(created_at: :desc)
  erb :workspace
end

# 新しい論文作成
post '/papers' do
  unless session[:user_id]
    halt 401, 'Unauthorized'
  end
  
  # PDF ファイルのアップロード処理
  unless params[:pdf_file] && params[:pdf_file][:tempfile]
    halt 400, { error: 'PDF file is required' }.to_json
  end
  
  begin
    file = params[:pdf_file][:tempfile]
    filename = params[:pdf_file][:filename]
    
    # ファイル名の検証
    unless filename.downcase.end_with?('.pdf')
      halt 400, { error: 'Only PDF files are allowed' }.to_json
    end
    
    # アップロードディレクトリの作成
    FileUtils.mkdir_p('public/uploads')
    
    # ユニークなファイル名を生成
    file_hash = Digest::MD5.hexdigest(Time.now.to_s + filename)
    saved_filename = "#{file_hash}_#{filename}"
    file_path = File.join('public/uploads', saved_filename)
    
    # ファイルを保存
    File.open(file_path, 'wb') do |f|
      f.write(file.read)
    end
    
    # データベースに論文レコードを作成
    paper = Paper.create!(
      user_id: session[:user_id],
      meta: {
        name: "/uploads/#{saved_filename}",  # PDFのURL
        count: 10,  # モックページ数（実際はPDF解析で取得）
        title: ""   # 初期は空、PDF解析後に更新
      },
      original: {},
      summary: {}
    )
    
    content_type :json
    {
      success: true,
      paper_id: paper.id,
      paper_url: "/uploads/#{saved_filename}",
      count: 10  # モックページ数
    }.to_json
    
  rescue => e
    logger.error "PDF upload failed: #{e.message}"
    halt 500, { error: 'Failed to upload PDF' }.to_json
  end
end

# 特定の論文を表示
get '/papers/:id' do
  unless session[:user_id]
    redirect '/login'
  end
  
  @paper = Paper.find_by(id: params[:id], user_id: session[:user_id])
  unless @paper
    halt 404, 'Paper not found'
  end
  
  @user_email = session[:user_email]
  @papers = Paper.where(user_id: session[:user_id]).order(created_at: :desc)
  erb :workspace
end

# タイトル更新エンドポイント
post '/papers/:id/update_title' do
  unless session[:user_id]
    halt 401, { error: 'Unauthorized' }.to_json
  end
  
  paper = Paper.find_by(id: params[:id], user_id: session[:user_id])
  unless paper
    halt 404, { error: 'Paper not found' }.to_json
  end
  
  begin
    logger.info "=== タイトル更新開始 ==="
    logger.info "Paper ID: #{params[:id]}"
    logger.info "User ID: #{session[:user_id]}"
    
    # より安全なリクエストボディの読み取り方法
    body_content = ""
    begin
      if request.body.respond_to?(:rewind) && request.body.respond_to?(:read)
        request.body.rewind
        body_content = request.body.read
      else
        # 代替方法：envから直接読み取り
        input = env['rack.input']
        input.rewind if input.respond_to?(:rewind)
        body_content = input.read
      end
    rescue => body_error
      logger.error "Body reading error: #{body_error.message}"
      # さらなる代替方法
      body_content = env['rack.input'].read rescue ""
    end
    
    logger.info "Request body: #{body_content}"
    
    if body_content.empty?
      halt 400, { error: 'Empty request body' }.to_json
    end
    
    data = JSON.parse(body_content)
    logger.info "Parsed data: #{data}"
    
    title = data['title']
    logger.info "Title to update: #{title}"
    
    # metaカラムのtitleを更新
    current_meta = paper.meta
    logger.info "Current meta: #{current_meta}"
    
    current_meta['title'] = title
    logger.info "Updated meta: #{current_meta}"
    
    paper.update!(meta: current_meta)
    logger.info "Title updated successfully"
    
    content_type :json
    { success: true }.to_json
    
  rescue JSON::ParserError => e
    logger.error "JSON Parse Error in title update: #{e.message}"
    logger.error "Body content: #{body_content}"
    halt 400, { error: "Invalid JSON format: #{e.message}" }.to_json
  rescue ActiveRecord::RecordInvalid => e
    logger.error "ActiveRecord Invalid in title update: #{e.message}"
    logger.error "Record errors: #{e.record.errors.full_messages}"
    halt 422, { error: "Database validation failed: #{e.message}" }.to_json
  rescue StandardError => e
    logger.error "=== タイトル更新エラー詳細 ==="
    logger.error "Error class: #{e.class}"
    logger.error "Error message: #{e.message}"
    logger.error "Error backtrace: #{e.backtrace.join("\n")}"
    halt 500, { error: 'Title update failed' }.to_json
  end
end

# 要約生成エンドポイント
post '/papers/:id/summarize' do
  unless session[:user_id]
    halt 401, { error: 'Unauthorized' }.to_json
  end
  
  paper = Paper.find_by(id: params[:id], user_id: session[:user_id])
  unless paper
    halt 404, { error: 'Paper not found' }.to_json
  end
  
  begin
    logger.info "=== 要約生成開始 ==="
    logger.info "Paper ID: #{params[:id]}"
    logger.info "User ID: #{session[:user_id]}"
    
    # 最も安全なリクエストボディの読み取り方法
    body_content = ""
    
    # 方法1: paramsから直接取得（フォールバック用）
    if params[:sentences]
      logger.info "Using params method"
      body_content = { sentences: params[:sentences] }.to_json
    else
      # 方法2: rack.inputから読み取り
      begin
        input = env['rack.input']
        if input.respond_to?(:rewind)
          input.rewind
        end
        body_content = input.read
        
        # 空の場合は再度試行
        if body_content.empty?
          input.rewind if input.respond_to?(:rewind)
          body_content = input.gets(nil) || ""
        end
      rescue => body_error
        logger.error "Body reading error: #{body_error.message}"
        # 最後の手段
        body_content = env['QUERY_STRING'] || ""
      end
    end
    
    logger.info "Request body length: #{body_content.length}"
    logger.info "Request body sample: #{body_content[0, 200]}..."
    
    if body_content.empty?
      logger.error "Request body is empty, checking alternate sources..."
      # デバッグ用: envの内容を確認
      logger.info "ENV keys: #{env.keys.grep(/CONTENT|BODY|INPUT/)}"
      logger.info "Content Length: #{env['CONTENT_LENGTH']}"
      logger.info "Content Type: #{env['CONTENT_TYPE']}"
      halt 400, { error: 'Empty request body' }.to_json
    end
    
    data = JSON.parse(body_content)
    logger.info "Parsed data keys: #{data.keys}"
    
    sentences = data['sentences']
    logger.info "Sentences type: #{sentences.class}"
    logger.info "Sentences count: #{sentences.is_a?(Hash) ? sentences.keys.length : 'not a hash'}"
    logger.info "Sentences sample: #{sentences.is_a?(Hash) ? sentences.to_a[0, 3] : 'not accessible'}"
    
    # 原文データを保存
    logger.info "Updating paper with original data..."
    paper.update!(original: sentences)
    logger.info "Original data saved successfully"
    
    # OpenAI API呼び出し（要約生成）- モック
    logger.info "Calling mock OpenAI API..."
    openai_response = call_openai_api(sentences, 'summarize')
    logger.info "OpenAI API response: #{openai_response}"
    
    # 要約データを保存
    logger.info "Updating paper with summary data..."
    paper.update!(summary: openai_response)
    logger.info "Summary data saved successfully"
    
    content_type :json
    logger.info "Returning response to client"
    openai_response.to_json
    
  rescue JSON::ParserError => e
    logger.error "JSON Parse Error: #{e.message}"
    logger.error "Body content: #{body_content}"
    halt 400, { error: "Invalid JSON format: #{e.message}" }.to_json
  rescue ActiveRecord::RecordInvalid => e
    logger.error "ActiveRecord Invalid: #{e.message}"
    logger.error "Record errors: #{e.record.errors.full_messages}"
    halt 422, { error: "Database validation failed: #{e.message}" }.to_json
  rescue StandardError => e
    logger.error "=== 要約生成エラー詳細 ==="
    logger.error "Error class: #{e.class}"
    logger.error "Error message: #{e.message}"
    logger.error "Error backtrace: #{e.backtrace.join("\n")}"
    logger.error "ENV content length: #{env['CONTENT_LENGTH']}"
    logger.error "ENV content type: #{env['CONTENT_TYPE']}"
    halt 500, { error: 'Summarization failed' }.to_json
  end
end

# 検証エンドポイント
post '/papers/:id/verify' do
  unless session[:user_id]
    halt 401, { error: 'Unauthorized' }.to_json
  end
  
  paper = Paper.find_by(id: params[:id], user_id: session[:user_id])
  unless paper
    halt 404, { error: 'Paper not found' }.to_json
  end
  
  begin
    logger.info "=== 検証開始 ==="
    logger.info "Paper ID: #{params[:id]}"
    logger.info "User ID: #{session[:user_id]}"
    logger.info "Current summary: #{paper.summary}"
    
    # 検証用のOpenAI API呼び出し - モック
    logger.info "Calling mock verification API..."
    verification_response = call_openai_api(paper.summary, 'verify')
    logger.info "Verification response: #{verification_response}"
    
    # 検証結果を保存
    logger.info "Updating paper with verification data..."
    paper.update!(summary: verification_response)
    logger.info "Verification data saved successfully"
    
    content_type :json
    logger.info "Returning verification response to client"
    verification_response.to_json
    
  rescue ActiveRecord::RecordInvalid => e
    logger.error "ActiveRecord Invalid in verification: #{e.message}"
    logger.error "Record errors: #{e.record.errors.full_messages}"
    halt 422, { error: "Database validation failed: #{e.message}" }.to_json
  rescue StandardError => e
    logger.error "=== 検証エラー詳細 ==="
    logger.error "Error class: #{e.class}"
    logger.error "Error message: #{e.message}"
    logger.error "Error backtrace: #{e.backtrace.join("\n")}"
    halt 500, { error: 'Verification failed' }.to_json
  end
end

# OpenAI API呼び出し関数（モックデータ）
def call_openai_api(data, action)
  # 注意：これはモックデータです。OpenAIAPIのコードは含まれていません
  
  case action
  when 'summarize'
    sleep 5
    # 要約生成の応答例（モック）
    #実際のコードではレスポンスボディを取り出す
    {
        summary:[
        {1=>"大規模言語モデル（LLM）の進展により文書要約の性能が向上したが、要約の自動評価には依然として人手作成の参照文が必要でコストが高いという課題がある。",trust:0,reason:""},
        {2=>"この課題に対して、参照文を必要としない評価手法としてQAGSが提案されており、要約文から生成された質問に対する原文と要約文の回答の一致率を評価する。",trust:0,reason:""},
        {3=>"QAGSはハルシネーションの有無の検出に有効だが、原文の重要情報が要約文に含まれているかまでは評価できないという限界がある。",trust:0,reason:""},
        {4=>"そこで本研究では、LLMを用いて原文から質問を生成し、要約文と原文それぞれへの回答の類似度を評価する新たなQAGS形式（QAGS-source）を提案する。",trust:0,reason:""},
        {5=>"この手法により、要約文が原文の重要情報を取りこぼしていないかというRelevanceの観点からの評価が可能となる。",trust:0,reason:""},
        {6=>"評価には、日本語の会議書き起こしデータと5名が独立して作成した議事録要約を用い、LLMとしてはGPT-4oを使用した。",trust:0,reason:""},
        {7=>"質問生成時には、答えが一つに絞られ、かつ重要な内容に関するもののみを対象とするよう制約を設け、雑談などの無関係情報を排除した。",trust:0,reason:""},
        {8=>"実験の結果、QAGS-sourceはRelevanceの人手評価との相関が最も高く、要約文の内容の取りこぼしを適切に評価できることが確認された。",trust:0,reason:""},
        {9=>"一方で、QAGS-summaryはConsistency（要約内容の正確性）との相関が高く、原文の内容に対する正確性の評価に適しているとされた。",trust:0,reason:""},
        {10=>"従来指標のROUGEやBLEUは表記の一致率のみを評価するため、人間の判断に基づく質的な評価との相関が低かった。",trust:0,reason:""},
        {11=>"LLMによる質問応答と類似度評価は意味を考慮でき、人手評価に近い精度を持つため、特に会議要約のような複雑なタスクでは有効である。",trust:0,reason:""},
        {12=>"今後の課題としては、原文と要約文の双方から質問を生成し統合する方法や、ConsistencyやRelevance以外の指標との相関強化が挙げられる。",trust:0,reason:""}
        ],
        reference:[
        {1=>[1,2,6]},
        {2=>[3,4,5,10,11,12,13,14]},
        {3=>[7,18]},
        {4=>[8,16,17]},
        {5=>[19,44,46,48]},
        {6=>[20,21,22,23,24,25,26,27,41]},
        {7=>[42]},
        {8=>[43,44,45,46,48,79]},
        {9=>[46,47]},
        {10=>[49,50,51]},
        {11=>[34,35,36,37,38,70,71,72,73,74,75,76]},
        {12=>[80]}
        ]
    }
  when 'verify'
   sleep 5
    # 検証結果の応答例（モック）
    {
        summary:[
        {1=>"大規模言語モデル（LLM）の進展により文書要約の性能が向上したが、要約の自動評価には依然として人手作成の参照文が必要でコストが高いという課題がある。",trust:2,reason:"ニャーンはキラキラを知らない"},
        {2=>"この課題に対して、参照文を必要としない評価手法としてQAGSが提案されており、要約文から生成された質問に対する原文と要約文の回答の一致率を評価する。",trust:3,reason:""},
        {3=>"QAGSはハルシネーションの有無の検出に有効だが、原文の重要情報が要約文に含まれているかまでは評価できないという限界がある。",trust:3,reason:""},
        {4=>"そこで本研究では、LLMを用いて原文から質問を生成し、要約文と原文それぞれへの回答の類似度を評価する新たなQAGS形式（QAGS-source）を提案する。",trust:3,reason:""},
        {5=>"この手法により、要約文が原文の重要情報を取りこぼしていないかというRelevanceの観点からの評価が可能となる。",trust:3,reason:""},
        {6=>"評価には、日本語の会議書き起こしデータと5名が独立して作成した議事録要約を用い、LLMとしてはGPT-4oを使用した。",trust:3,reason:""},
        {7=>"質問生成時には、答えが一つに絞られ、かつ重要な内容に関するもののみを対象とするよう制約を設け、雑談などの無関係情報を排除した。",trust:3,reason:""},
        {8=>"実験の結果、QAGS-sourceはRelevanceの人手評価との相関が最も高く、要約文の内容の取りこぼしを適切に評価できることが確認された。",trust:3,reason:""},
        {9=>"一方で、QAGS-summaryはConsistency（要約内容の正確性）との相関が高く、原文の内容に対する正確性の評価に適しているとされた。",trust:3,reason:""},
        {10=>"従来指標のROUGEやBLEUは表記の一致率のみを評価するため、人間の判断に基づく質的な評価との相関が低かった。",trust:3,reason:""},
        {11=>"LLMによる質問応答と類似度評価は意味を考慮でき、人手評価に近い精度を持つため、特に会議要約のような複雑なタスクでは有効である。",trust:3,reason:""},
        {12=>"今後の課題としては、原文と要約文の双方から質問を生成し統合する方法や、ConsistencyやRelevance以外の指標との相関強化が挙げられる。",trust:3,reason:""}
        ],
        reference:[
        {1=>[1,2,6]},
        {2=>[3,4,5,10,11,12,13,14]},
        {3=>[7,18]},
        {4=>[8,16,17]},
        {5=>[19,44,46,48]},
        {6=>[20,21,22,23,24,25,26,27,41]},
        {7=>[42]},
        {8=>[43,44,45,46,48,79]},
        {9=>[46,47]},
        {10=>[49,50,51]},
        {11=>[34,35,36,37,38,70,71,72,73,74,75,76]},
        {12=>[80]}
        ]
    }
  end
end




# ログアウト
post '/logout' do
  session.clear
  redirect '/login'
end

# ルートページ
get '/' do
  if session[:user_email]
    redirect '/workspace'
  else
    redirect '/login'
  end
end

# 404エラー
not_found do
  'ページが見つかりません。'
end