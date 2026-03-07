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
  @qa_payload = Qa.where(paper_id: @paper.id).order(created_at: :asc).map do |qa|
    { id: qa.id, question: qa.question, answer: qa.answer, context: qa.context }
  end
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
    
    # 検証用のOpenAI API呼び出し
    logger.info "Calling OpenAI verification API..."
    verification_response = call_openai_api({ summary: paper.summary, original: paper.original }, 'verify')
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

# 質問生成エンドポイント
post '/papers/:id/questions' do
  unless session[:user_id]
    halt 401, { error: 'Unauthorized' }.to_json
  end

  paper = Paper.find_by(id: params[:id], user_id: session[:user_id])
  unless paper
    halt 404, { error: 'Paper not found' }.to_json
  end

  begin
    body_content = ""

    if params[:question]
      body_content = { question: params[:question] }.to_json
    else
      input = env['rack.input']
      input.rewind if input.respond_to?(:rewind)
      body_content = input.read
    end

    if body_content.to_s.strip.empty?
      halt 400, { error: 'Empty request body' }.to_json
    end

    data = JSON.parse(body_content)
    question = data['question'].to_s.strip
    context_payload = data['context']
    halt 400, { error: 'Question is required' }.to_json if question.empty?

    original_data = paper.original
    if original_data.blank? || original_data == { 'status' => 'empty' } || original_data == { status: 'empty' }
      halt 400, { error: 'Original data is not available yet' }.to_json
    end

    answer = call_openai_api({ question: question, original: original_data, context: context_payload }, 'qa')

    qa = Qa.create!(
      paper_id: paper.id,
      question: question,
      context: context_payload || {},
      answer: answer
    )

    content_type :json
    {
      success: true,
      qa_id: qa.id,
      answer: qa.answer,
      context: qa.context
    }.to_json

  rescue JSON::ParserError => e
    logger.error "JSON Parse Error in question: #{e.message}"
    halt 400, { error: "Invalid JSON format: #{e.message}" }.to_json
  rescue ActiveRecord::RecordInvalid => e
    logger.error "ActiveRecord Invalid in question: #{e.message}"
    logger.error "Record errors: #{e.record.errors.full_messages}"
    halt 422, { error: "Database validation failed: #{e.message}" }.to_json
  rescue StandardError => e
    logger.error "=== 質問生成エラー詳細 ==="
    logger.error "Error class: #{e.class}"
    logger.error "Error message: #{e.message}"
    logger.error "Error backtrace: #{e.backtrace.join("\n")}"
    halt 500, { error: 'Question answer failed' }.to_json
  end
end

# 質問検証エンドポイント
post '/qas/:id/verify' do
  unless session[:user_id]
    halt 401, { error: 'Unauthorized' }.to_json
  end

  qa = Qa.find_by(id: params[:id])
  unless qa
    halt 404, { error: 'Question not found' }.to_json
  end

  paper = qa.paper
  unless paper && paper.user_id == session[:user_id]
    halt 404, { error: 'Paper not found' }.to_json
  end

  begin
    verification_response = call_openai_api({ summary: qa.answer, original: paper.original }, 'verify_qa')
    qa.update!(answer: verification_response)

    content_type :json
    { success: true, answer: qa.answer }.to_json

  rescue ActiveRecord::RecordInvalid => e
    logger.error "ActiveRecord Invalid in qa verification: #{e.message}"
    logger.error "Record errors: #{e.record.errors.full_messages}"
    halt 422, { error: "Database validation failed: #{e.message}" }.to_json
  rescue StandardError => e
    logger.error "=== 質問検証エラー詳細 ==="
    logger.error "Error class: #{e.class}"
    logger.error "Error message: #{e.message}"
    logger.error "Error backtrace: #{e.backtrace.join("\n")}"
    halt 500, { error: 'Question verification failed' }.to_json
  end
end

OPENAI_SUMMARY_MODEL = 'gpt-4o'
OPENAI_VERIFY_MODEL = 'gpt-4o'
OPENAI_QA_MODEL = 'gpt-4o'

# OpenAI API呼び出し関数
def call_openai_api(data, action)
  case action
  when 'summarize'
    prompt = build_summary_prompt(data)
    raw_response = fetch_openai_json(prompt, OPENAI_SUMMARY_MODEL)
    normalize_summary_output(raw_response)
  when 'qa'
    question = data[:question] || data['question']
    original_data = data[:original] || data['original']
    context_payload = data[:context] || data['context'] || {}
    prompt = build_qa_prompt(question, original_data, context_payload)
    raw_response = fetch_openai_json(prompt, OPENAI_QA_MODEL)
    normalize_summary_output(raw_response)
  when 'verify'
    summary_data = data[:summary] || data['summary'] || {}
    original_data = data[:original] || data['original'] || {}
    prompt = build_verify_prompt(summary_data, original_data, '要約')
    raw_response = fetch_openai_json(prompt, OPENAI_VERIFY_MODEL)
    apply_verification_to_summary(summary_data, raw_response)
  when 'verify_qa'
    summary_data = data[:summary] || data['summary'] || {}
    original_data = data[:original] || data['original'] || {}
    prompt = build_verify_prompt(summary_data, original_data, '回答')
    raw_response = fetch_openai_json(prompt, OPENAI_VERIFY_MODEL)
    apply_verification_to_summary(summary_data, raw_response)
  else
    raise "Unknown action: #{action}"
  end
end

def fetch_openai_json(prompt, model)
  api_key = ENV['OPENAI_API_KEY']
  raise 'OPENAI_API_KEY is not set' if api_key.to_s.strip.empty?

  uri = URI('https://api.openai.com/v1/chat/completions')
  payload = {
    model: model,
    temperature: 0.2,
    response_format: { type: 'json_object' },
    messages: [
      { role: 'system', content: 'You are a helpful assistant.' },
      { role: 'user', content: prompt }
    ]
  }

  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.open_timeout = 10
  http.read_timeout = 120

  request = Net::HTTP::Post.new(uri)
  request['Authorization'] = "Bearer #{api_key}"
  request['Content-Type'] = 'application/json'
  request.body = payload.to_json

  response = http.request(request)
  unless response.is_a?(Net::HTTPSuccess)
    raise "OpenAI API error: #{response.code} #{response.message} - #{response.body}"
  end

  parsed = JSON.parse(response.body)
  content = parsed.dig('choices', 0, 'message', 'content')
  raise 'OpenAI API returned empty content' if content.to_s.strip.empty?

  JSON.parse(content)
end

def build_summary_prompt(sentences)
  original_block = format_sentences_for_prompt(sentences)
  <<~PROMPT
    論文に合わせて必要な情報をしっかり入れた適切な文量の要約を作ってください。
    次のスキーマに従った JSON オブジェクトのみ を返してください。エラーの原因になるため絶対にJSONオブジェクトの前後に文字を入れないでください
   例： {
      "summary": [
        {"1":"要約文1文分", "trust": 0, "reason": ""},{...
      ],
      "reference": [
        {"1":[1, 2, 6]},
        {"//summaryのID番号":[//その番号の要約文が参考にしている原文番号全てを配列に入れる]}
      ]
    }
    ルール：
    要約文は日本語で出力してください。
    {"1":"要約文1文分", "trust": 0, "reason": ""} のsummary sentenceには日本語で、"summary": []内のオブジェクト一個につき要約文一文を順に入れてってください。
    summary の項目番号は 1 から始まる連番にしてください。
    すべての項目で trust は 0、reason は空文字列にしてください。
    要約文は500字程度でお願いします
    スキーマに従った JSON オブジェクトのみ を返してください。エラーの原因になるため絶対にJSONオブジェクトの前後に文字を入れないでください
    "reference": [の項目にはその要約文番号と関連するすべての原文番号を格納してね
    原文（リファレンス用に原文番号付き）：
    #{original_block}
  PROMPT
end

def build_qa_prompt(question, original_data, context_payload)
  safe_question = question.to_s.strip
  context_payload ||= {}
  context_ids = Array(context_payload['ids'] || context_payload[:ids]).map(&:to_i).uniq
  context_text = context_payload['text'] || context_payload[:text]

  selected_block =
    if context_ids.any?
      context_ids.map do |id|
        sentence = original_data[id.to_s] || original_data[id] || ''
        "#{id}: #{sentence}"
      end.join("\n")
    else
      ""
    end

  full_block = format_sentences_for_prompt(original_data)

  context_text_block = context_text.to_s.strip

  <<~PROMPT
    論文の内容に基づいて質問に答えてください。
    論文の内容をそのまま返すのではなく、ユーザーの求めていることに合わせて柔軟に回答を作ってください。
    原文のコピペや同じ語順の長い引用は避けてください
    直接引用が必要な場合は最小限、回答の大部分は自分の言葉で書いてください。（ただし絶対に正確さは保ってください）
    質問: "#{safe_question}"

    #{context_text_block.empty? ? "" : "選択範囲テキスト:\\n#{context_text_block}\\n"}
    #{context_ids.any? ? "選択範囲（原文番号付き）：" : ""}
    #{selected_block}

    原文（全文・原文番号付き）：
    #{full_block}

    次のスキーマに従った JSON オブジェクトのみ を返してください。JSONの前後に文字を入れないでください。
    例： {
      "summary": [
        {"1":"回答文1文分", "trust": 0, "reason": ""},{...
      ],
      "reference": [
        {"1":[1, 2, 6]},
        {"//summaryのID番号":[//その番号の回答文が参考にしている原文番号全てを配列に入れる]}
      ]
    }
    ルール：
    回答文は日本語で出力してください。
    {"1":"回答文1文分", "trust": 0, "reason": ""} のsummary sentenceには日本語で、"summary": []内のオブジェクト一個につき回答文一文を順に入れてってください。
    summary の項目番号は 1 から始まる連番にしてください。
    すべての項目で trust は 0、reason は空文字列にしてください。
    "reference": [の項目にはその回答文番号と関連するすべての原文番号を格納してね
  PROMPT
end

def build_verify_prompt(summary_data, original_data, label)
  summary_lines, original_lines = build_verify_context(summary_data, original_data)
  <<~PROMPT
    [#{label}検証]

    論文の#{label}検証をしています
    出力してほしい内容の詳細↓↓↓
    ⭐️大切なのは、本来要約文に問題がないことが一番ということです。また論文の研究の正確な理解に支障がない言い換え、例えば言い換えてるけど内容は妥当などは問題ないです。理由は一切入れずに該当箇所とそれが要約の信頼性チェックのどの観点のどれに引っかかったのかだけ教えてください
    1ハルシネーションチェック：
    前提：なければないで全然OK、逆にあれば複数でもOK
    ここでのハルシネーションの定義としては、「書いていない誤情報の生成·追加」言い換えが正しければ誤情報ではないです。事実の解釈の問題というよりは事実と異なることを書いてる場合に適用してください
    2歪曲表現チェック：
    前提：なければないで全然OK、逆にあれば複数でもOK
    ここでの歪曲表現の定義としては、原文と要約文を比較した時の論理の飛躍or原文と要約文を比較した時の誇張または誤った解釈。原文と要約文を比較することが大切です。原文をある程度正しく言い換えられていればそれは問題ないです。
    基本下の３ついずれかに該当するものをでお願いします
    →"原文: 可能性 → 要約: 確実 のような断定化",
    "原文: 一部で成功 → 要約: 全体で成功 のような拡大解釈",
    "原文にない因果関係の追加"
    "原文にない解釈の追加"
    注意点としては順番としては２→１の順に出力して欲しくて、前で出力したもの（部分要約のリファレンス先の原文の参照番号が被ってる、もしくは同じ部分要約文の箇所の時）が他の項目で引っかかってもすでに言及されてるので再度入れなくて大丈夫です:    あともう一つの注意点として、まず部分要約の参照してる原文をチェック→要約文を読むという形で確認することです
    原文との対応一覧付きの要約文：『
    #{summary_lines}
    』

    （上の要約文で呼び出されてる原文番号の原文のみ一覧表示）『
    #{original_lines}
    』

    段落ごと、全体を俯瞰してではなく全ての要約文をチェックしてください。

    出力形式：
    Jsonのみを出力

    出力形式：
    各要約文について、以下の形式でチェック結果を出力してください。

    {
      "1": {
        "distortion": 0,
        "hallucination": 0,
        "reason": ""
      },
      "2": {
        "distortion": 0,
        "hallucination": 0,
        "reason": ""
      },{...
    }

    各項目の判定基準：

    - distortion: 論理の飛躍、研究の理解に支障の出る誇張、原文にはない解釈の追加がある場合は1、ない場合は0
    ※他の要約文の文脈から補完でき問題ない場合や、その要約文自体から補正できる場合は0
    ※多少の言い換えや表現の違いで内容が妥当な場合は0
    - hallucination: 書いていない誤情報（事実の相違）の生成・追加がある場合は1、ない場合は0
    ※解釈の違いではなく、事実が異なる場合のみ1

    注意事項：

    - 各要約文の番号（1, 2...）は、要約文に振られた番号に対応させてください
    - 判定は必ず0または1の数値で出力してください
    - JSON形式で出力してください
    - JSONオブジェクトの前後には何も入れないでください

    要約の評価にはその要約文の前後の文の要約と言う文脈も考慮してください。要約文を一文一文丁寧にチェックしてってください.まずはそれぞれの要約文に対応する原文を読んでみてください。段落ごと、全体を俯瞰してではなく全ての要約文をチェックしてください。
  PROMPT
end

def format_sentences_for_prompt(sentences)
  return '' if sentences.nil?

  if sentences.is_a?(Hash)
    sentences.keys.sort_by { |k| k.to_i }.map do |key|
      value = sentences[key]
      "#{key}: #{value}"
    end.join("\n")
  elsif sentences.is_a?(Array)
    sentences.each_with_index.map { |value, index| "#{index + 1}: #{value}" }.join("\n")
  else
    sentences.to_s
  end
end

def build_verify_context(summary_data, original_data)
  summary = normalize_summary_array(summary_data['summary'] || summary_data[:summary])
  reference = normalize_reference_array(summary_data['reference'] || summary_data[:reference])
  reference_map = build_reference_map(reference)

  summary_lines = summary.map do |item|
    key = extract_numeric_key(item)
    key_str = key.to_s
    refs = reference_map[key_str] || []
    text = item[key]
    "#{key_str}{#{refs.join(',')}} #{text}"
  end.join("\n")

  referenced_ids = reference_map.values.flatten.compact.map(&:to_i).uniq.sort
  original_lines = referenced_ids.map do |ref_id|
    sentence = original_data[ref_id.to_s] || original_data[ref_id] || ''
    "#{ref_id}: #{sentence}"
  end.join("\n")

  [summary_lines, original_lines]
end

def normalize_summary_output(raw)
  {
    'summary' => normalize_summary_array(raw['summary'] || raw[:summary]),
    'reference' => normalize_reference_array(raw['reference'] || raw[:reference])
  }
end

def normalize_summary_array(summary)
  items =
    case summary
    when Array
      summary
    when Hash
      summary.map { |key, value| { key => value } }
    else
      []
    end

  items.sort_by { |item| extract_numeric_key(item).to_i }.map do |item|
    key = extract_numeric_key(item)
    {
      key.to_s => item[key].to_s,
      'trust' => (item['trust'] || item[:trust] || 0).to_i,
      'reason' => (item['reason'] || item[:reason] || '').to_s
    }
  end
end

def normalize_reference_array(reference)
  items =
    case reference
    when Array
      reference
    when Hash
      reference.map { |key, value| { key => value } }
    else
      []
    end

  items.sort_by { |item| extract_numeric_key(item).to_i }.map do |item|
    key = extract_numeric_key(item)
    refs = Array(item[key]).map(&:to_i)
    { key.to_s => refs }
  end
end

def build_reference_map(reference_items)
  reference_items.each_with_object({}) do |item, map|
    key = extract_numeric_key(item)
    map[key.to_s] = item[key] || []
  end
end

def extract_numeric_key(item)
  item.keys.find { |key| key.to_s.match?(/\A\d+\z/) } || item.keys.first
end

def normalize_verification_map(verification_output)
  return {} unless verification_output.is_a?(Hash)

  verification_output.each_with_object({}) do |(key, value), map|
    next unless key.to_s.match?(/\A\d+\z/)

    entry = value.is_a?(Hash) ? value : {}
    map[key.to_s] = {
      'distortion' => (entry['distortion'] || entry[:distortion] || 0).to_i,
      'hallucination' => (entry['hallucination'] || entry[:hallucination] || 0).to_i,
      'reason' => (entry['reason'] || entry[:reason] || '').to_s
    }
  end
end

def apply_verification_to_summary(summary_data, verification_output)
  normalized_summary = normalize_summary_output(summary_data)
  verification_map = normalize_verification_map(verification_output)

  updated_summary = normalized_summary['summary'].map do |item|
    key = extract_numeric_key(item)
    key_str = key.to_s
    check = verification_map[key_str]

    if check.nil?
      trust = (item['trust'] || item[:trust] || 1).to_i
      reason = (item['reason'] || item[:reason] || '').to_s
    else
      trust =
        if check['hallucination'].to_i == 1
          1
        elsif check['distortion'].to_i == 1
          2
        else
          3
        end
      reason = trust == 3 ? '' : check['reason'].to_s
    end

    item.merge('trust' => trust, 'reason' => reason)
  end

  normalized_summary.merge('summary' => updated_summary)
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
