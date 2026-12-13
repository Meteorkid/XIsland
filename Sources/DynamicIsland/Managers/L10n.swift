import Foundation

/// Lightweight localization without Xcode string catalogs.
/// Supports zh, ko, ja, fr, en. Auto-detected from preferredLanguages,
/// with optional manual override via UserDefaults "appLanguage".
enum L10n {
    // MARK: - Available languages

    static let availableLanguages: [(code: String, name: String)] = [
        ("auto", "Auto"),
        ("zh", "中文"),
        ("en", "English"),
        ("ko", "한국어"),
        ("ja", "日本語"),
        ("fr", "Français"),
    ]

    static var currentLanguageName: String {
        availableLanguages.first { $0.code == effectiveLanguage }?.name ?? "English"
    }

    // MARK: - Language detection

    static var effectiveLanguage: String {
        if let manual = AppPreferences.defaults.string(forKey: "appLanguage"),
           manual != "auto",
           availableLanguages.contains(where: { $0.code == manual }) {
            return manual
        }
        let prefs = Locale.preferredLanguages
        for lang in prefs {
            let code = lang.prefix(2).lowercased()
            if ["zh", "ko", "ja", "fr"].contains(code) { return String(code) }
        }
        return "en"
    }

    static var isChinese: Bool { effectiveLanguage == "zh" }

    // MARK: - Helper

    static func localized(_ key: String,
                                  zh: String, ko: String, ja: String, fr: String, en: String) -> String {
        switch effectiveLanguage {
        case "zh": return zh
        case "ko": return ko
        case "ja": return ja
        case "fr": return fr
        default: return en
        }
    }

    // MARK: - UI strings

    static var taskAttention: String {
        localized("taskAttention", zh: "任务提醒", ko: "작업 알림", ja: "タスク通知",
                  fr: "Alertes de tâche", en: "Task alerts")
    }

    static var taskAttentionOnCompletion: String {
        localized("taskAttentionOnCompletion", zh: "完成时自动展开", ko: "완료 시 자동 펼침",
                  ja: "完了時に自動展開", fr: "Déplier à la fin",
                  en: "Auto-expand on completion")
    }

    static var taskAttentionOnInteraction: String {
        localized("taskAttentionOnInteraction", zh: "审批时自动展开", ko: "승인 요청 시 자동 펼침",
                  ja: "承認時に自動展開", fr: "Déplier pour les approbations",
                  en: "Auto-expand for approvals")
    }

    static var taskAttentionAcrossSpaces: String {
        localized("taskAttentionAcrossSpaces", zh: "在所有桌面与全屏应用上强制显示",
                  ko: "모든 Space와 전체 화면 앱에서 강제 표시",
                  ja: "すべてのスペースとフルスクリーンアプリで強制表示",
                  fr: "Afficher sur tous les espaces et apps plein écran",
                  en: "Force across all Spaces and full-screen apps")
    }

    static var taskAttentionOn: String {
        localized("taskAttentionOn", zh: "已开启", ko: "켜짐", ja: "オン", fr: "Activé", en: "On")
    }

    static var taskAttentionOff: String {
        localized("taskAttentionOff", zh: "已关闭", ko: "꺼짐", ja: "オフ", fr: "Désactivé", en: "Off")
    }

    static var taskAttentionDescription: String {
        localized("taskAttentionDescription",
                  zh: "任务完成时自动切回 X Island，吉祥物轻跳提醒验收；审批或提问时自动展开。打开详情或跳转会话后标为已查看。关闭后不再自动切换。",
                  ko: "작업이 완료되면 X Island로 돌아가 마스코트가 가볍게 뛰며 확인을 알립니다. 승인이나 질문은 자동으로 펼칩니다. 세부정보를 열거나 대화로 이동하면 확인한 것으로 표시합니다. 끄면 자동 전환하지 않습니다.",
                  ja: "タスク完了時に X Island へ戻り、マスコットの小さなジャンプで確認を促します。承認や質問は自動で展開します。詳細表示や会話への移動で確認済みになります。オフにすると自動切り替えしません。",
                  fr: "À la fin d’une tâche, revenir à X Island et faire sautiller la mascotte pour inviter à vérifier. Déplier les demandes d’approbation et les questions. Consulter les détails ou ouvrir la conversation marque le résultat comme lu. Désactiver arrête le changement automatique.",
                  en: "Return to X Island when a task finishes, with a gentle mascot bounce to request review. Expand approvals and questions automatically. Opening details or jumping to the chat marks the result viewed. Turn off to stop automatic switching.")
    }

    static var summaryGenerated: String {
        localized("summaryGenerated", zh: "摘要", ko: "요약", ja: "要約", fr: "Résumé", en: "Summary")
    }

    static var generateSummary: String {
        localized("generateSummary", zh: "生成摘要", ko: "요약 생성", ja: "要約を生成",
                  fr: "Générer un résumé", en: "Generate summary")
    }

    static var ollamaKeepAlive: String {
        localized("ollamaKeepAlive", zh: "模型驻留", ko: "모델 유지", ja: "モデルの保持",
                  fr: "Maintien du modèle", en: "Model residency")
    }

    static var ollamaKeepAliveDesc: String {
        localized("ollamaKeepAliveDesc",
                  zh: "生成后模型在内存中保留多久：越短越省资源，越长下次加载越快。",
                  ko: "생성 후 모델을 메모리에 유지하는 시간입니다.",
                  ja: "生成後にモデルをメモリに保持する時間です。",
                  fr: "Durée de maintien du modèle en mémoire après génération.",
                  en: "How long the model stays in memory after generating.")
    }

    static var ollamaKeepForever: String {
        localized("ollamaKeepForever", zh: "一直保留", ko: "계속 유지", ja: "常に保持",
                  fr: "Toujours garder", en: "Keep always")
    }

    static var ollamaFirstModel: String {
        localized("ollamaFirstModel", zh: "请选择模型", ko: "모델 선택",
                  ja: "モデルを選択", fr: "Choisir un modèle", en: "Select a model")
    }

    static var ollamaPullHelp: String {
        localized("ollamaPullHelp", zh: "下载推荐模型", ko: "추천 모델 다운로드",
                  ja: "おすすめモデルをダウンロード", fr: "Télécharger un modèle recommandé",
                  en: "Download a recommended model")
    }

    static var ollamaModelDesc: String {
        localized("ollamaModelDesc", zh: "选择已安装的模型；未选择时不会自动调用本地模型。",
                  ko: "설치된 모델을 선택하세요. 선택하지 않으면 로컬 모델을 자동 호출하지 않습니다.",
                  ja: "インストール済みモデルを選択。未選択時はローカルモデルを自動実行しません。",
                  fr: "Choisissez un modèle installé ; aucun appel local automatique sans sélection.",
                  en: "Choose an installed model; no local model is called automatically without a selection.")
    }

    static var ollamaMissing: String {
        localized("ollamaMissing", zh: "未检测到 Ollama", ko: "Ollama를 찾을 수 없습니다",
                  ja: "Ollama が見つかりません", fr: "Ollama introuvable", en: "Ollama not found")
    }

    static var ollamaNoModel: String {
        localized("ollamaNoModel", zh: "已安装 Ollama，尚未下载模型", ko: "Ollama는 있지만 모델이 없습니다",
                  ja: "Ollama はありますがモデルがありません", fr: "Ollama installé, aucun modèle",
                  en: "Ollama installed, no model yet")
    }

    static var ollamaPulling: String {
        localized("ollamaPulling", zh: "正在下载模型…", ko: "모델 다운로드 중…", ja: "モデルをダウンロード中…",
                  fr: "Téléchargement du modèle…", en: "Downloading model…")
    }

    static var ollamaGet: String {
        localized("ollamaGet", zh: "获取 Ollama", ko: "Ollama 받기", ja: "Ollama を入手",
                  fr: "Obtenir Ollama", en: "Get Ollama")
    }

    static var ollamaPull: String {
        localized("ollamaPull", zh: "下载 qwen2.5:3b", ko: "qwen2.5:3b 다운로드", ja: "qwen2.5:3b をダウンロード",
                  fr: "Télécharger qwen2.5:3b", en: "Download qwen2.5:3b")
    }

    static func ollamaReady(_ name: String) -> String {
        String(format: localized("ollamaReady", zh: "已就绪：%@", ko: "준비됨: %@", ja: "準備完了: %@",
                                 fr: "Prêt : %@", en: "Ready: %@"), name)
    }

    static var sectionSummary: String {
        localized("sectionSummary", zh: "任务摘要", ko: "작업 요약", ja: "タスク要約",
                  fr: "Résumé de tâche", en: "Task summary")
    }

    static var llmRecapTitle: String {
        localized("llmRecapTitle", zh: "LLM 摘要", ko: "LLM 요약", ja: "LLM 要約",
                  fr: "Résumé LLM", en: "LLM summary")
    }

    static var llmRecapDesc: String {
        localized("llmRecapDesc",
                  zh: "会话完成时用模型归纳做了什么、完成到哪一步；未配置时使用事件归纳。",
                  ko: "작업 완료 시 모델로 요약합니다. 미설정 시 이벤트 요약을 사용합니다.",
                  ja: "タスク完了時にモデルで要約します。未設定時はイベント要約を使います。",
                  fr: "Résume la tâche avec un modèle à la fin ; sinon résumé par événements.",
                  en: "Summarize the task with a model on completion; falls back to event summary.")
    }

    static var summaryProvider: String {
        localized("summaryProvider", zh: "服务商", ko: "제공자", ja: "プロバイダ",
                  fr: "Fournisseur", en: "Provider")
    }

    static var summaryProviderDesc: String {
        localized("summaryProviderDesc", zh: "使用哪家的 API。", ko: "사용할 API 제공자입니다.",
                  ja: "使用する API プロバイダです。", fr: "Fournisseur d'API utilisé.",
                  en: "Which API provider to use.")
    }

    static var aboutVersion: String {
        localized("aboutVersion", zh: "版本", ko: "버전", ja: "バージョン",
                  fr: "Version", en: "Version")
    }

    static var aboutSocket: String {
        localized("aboutSocket", zh: "Socket", ko: "소켓", ja: "ソケット",
                  fr: "Socket", en: "Socket")
    }

    static var aboutBridge: String {
        localized("aboutBridge", zh: "Bridge", ko: "브리지", ja: "ブリッジ",
                  fr: "Bridge", en: "Bridge")
    }

    static var aboutCurrentVersion: String {
        localized("aboutCurrentVersion", zh: "当前版本", ko: "현재 버전", ja: "現在のバージョン",
                  fr: "Version actuelle", en: "Current version")
    }

    static var aboutLatestRelease: String {
        localized("aboutLatestRelease", zh: "最新版本", ko: "최신 릴리스", ja: "最新リリース",
                  fr: "Dernière version", en: "Latest release")
    }

    static var aboutLastChecked: String {
        localized("aboutLastChecked", zh: "上次检查", ko: "마지막 확인", ja: "最終確認",
                  fr: "Dernière vérification", en: "Last checked")
    }

    static var aboutStatus: String {
        localized("aboutStatus", zh: "状态", ko: "상태", ja: "状態",
                  fr: "Statut", en: "Status")
    }

    static var aboutAutoCheck: String {
        localized("aboutAutoCheck", zh: "自动检查", ko: "자동 확인", ja: "自動確認",
                  fr: "Vérification auto", en: "Auto check")
    }

    static var aboutActions: String {
        localized("aboutActions", zh: "操作", ko: "작업", ja: "操作",
                  fr: "Actions", en: "Actions")
    }

    static var summaryStatusPrefix: String {
        localized("summaryStatusPrefix", zh: "状态", ko: "상태", ja: "状態",
                  fr: "Statut", en: "Status")
    }

    static var summaryConsentTitle: String {
        localized("summaryConsentTitle",
                  zh: "启用 LLM 摘要？",
                  ko: "LLM 요약을 사용하시겠습니까?",
                  ja: "LLM 要約を有効にしますか？",
                  fr: "Activer le résumé LLM ?",
                  en: "Enable LLM summaries?")
    }

    static var summaryConsentMessage: String {
        localized("summaryConsentMessage",
                  zh: "启用后，每个完成会话的任务描述和最近 30 条工具事件（含命令输出、文件路径）会发送到你选择的服务商；选择 Ollama 时只发送到本机。可在任意时间关闭。",
                  ko: "사용하면 완료된 작업의 설명과 최근 도구 이벤트 30개(명령 출력·파일 경로 포함)가 선택한 제공자로 전송됩니다. Ollama 선택 시 로컬로만 전송됩니다.",
                  ja: "有効にすると、完了したタスクの説明と直近30件のツールイベント（コマンド出力・ファイルパスを含む）が選択したプロバイダーに送信されます。Ollama はローカルのみです。",
                  fr: "Une fois activé, la description de la tâche et les 30 derniers événements d'outils (sorties de commandes, chemins de fichiers) sont envoyés au fournisseur choisi ; Ollama reste local.",
                  en: "When enabled, the task description and the last 30 tool events (including command output and file paths) are sent to the selected provider. Ollama stays on this Mac. You can turn this off at any time.")
    }

    static var summaryConsentConfirm: String {
        localized("summaryConsentConfirm", zh: "启用并同意", ko: "사용 및 동의", ja: "有効にして同意",
                  fr: "Activer et accepter", en: "Enable and agree")
    }

    static var summaryKeySaved: String {
        localized("summaryKeySaved", zh: "已保存到钥匙串", ko: "키체인에 저장됨",
                  ja: "キーチェーンに保存しました", fr: "Enregistré dans le trousseau",
                  en: "Saved to Keychain")
    }

    static var summaryKeySaveFailed: String {
        localized("summaryKeySaveFailed", zh: "保存失败，请检查钥匙串权限后重试。",
                  ko: "저장 실패. 키체인 권한을 확인하세요.",
                  ja: "保存に失敗しました。キーチェーンの権限を確認してください。",
                  fr: "Échec de l'enregistrement. Vérifiez l'accès au trousseau.",
                  en: "Could not save. Check Keychain access and try again.")
    }

    static func summaryProviderTitle(_ id: String) -> String {
        switch id {
        case "zhipu":
            return localized("summaryProviderZhipu", zh: "智谱 GLM-4-Flash（免费）",
                             ko: "Zhipu GLM-4-Flash (Free)", ja: "Zhipu GLM-4-Flash（無料）",
                             fr: "Zhipu GLM-4-Flash (gratuit)", en: "Zhipu GLM-4-Flash (Free)")
        case "gemini":
            return localized("summaryProviderGemini", zh: "Google Gemini（免费额度）",
                             ko: "Google Gemini (Free tier)", ja: "Google Gemini（無料枠）",
                             fr: "Google Gemini (offre gratuite)", en: "Google Gemini (Free tier)")
        case "groq":
            return localized("summaryProviderGroq", zh: "Groq（免费额度）",
                             ko: "Groq (Free tier)", ja: "Groq（無料枠）",
                             fr: "Groq (offre gratuite)", en: "Groq (Free tier)")
        case "openrouter":
            return localized("summaryProviderOpenRouter", zh: "OpenRouter（:free 模型）",
                             ko: "OpenRouter (:free 모델)", ja: "OpenRouter（:free モデル）",
                             fr: "OpenRouter (modèles :free)", en: "OpenRouter (:free models)")
        case "siliconflow":
            return localized("summaryProviderSiliconFlow", zh: "硅基流动（免费额度）",
                             ko: "SiliconFlow (Free tier)", ja: "SiliconFlow（無料枠）",
                             fr: "SiliconFlow (offre gratuite)", en: "SiliconFlow (Free tier)")
        case "ollama":
            return localized("summaryProviderOllama", zh: "本地 Ollama（完全免费）",
                             ko: "로컬 Ollama (무료)", ja: "ローカル Ollama（無料）",
                             fr: "Ollama local (gratuit)", en: "Local Ollama (Free)")
        case "openai":
            return localized("summaryProviderOpenAI", zh: "OpenAI（付费）",
                             ko: "OpenAI (유료)", ja: "OpenAI（有料）",
                             fr: "OpenAI (payant)", en: "OpenAI (Paid)")
        case "anthropic":
            return localized("summaryProviderAnthropic", zh: "Anthropic（付费）",
                             ko: "Anthropic (유료)", ja: "Anthropic（有料）",
                             fr: "Anthropic (payant)", en: "Anthropic (Paid)")
        default:
            return id
        }
    }

    static func summaryProviderNote(_ id: String) -> String? {
        switch id {
        case "zhipu":
            return localized("summaryProviderZhipuNote", zh: "注册即免费，中文摘要质量好，国内直连。",
                             ko: "Free after signup; good Chinese summaries; direct access in China.",
                             ja: "登録後無料。中国語の要約品質が良く、中国国内から直結。",
                             fr: "Gratuit après inscription ; bons résumés en chinois ; accès direct en Chine.",
                             en: "Free after signup; good Chinese summaries; direct access in China.")
        case "gemini":
            return localized("summaryProviderGeminiNote", zh: "有免费额度，需要可访问 Google 的网络。",
                             ko: "Has a free tier; requires network access to Google.",
                             ja: "無料枠あり。Google へのネットワークアクセスが必要。",
                             fr: "Offre gratuite ; nécessite un accès réseau à Google.",
                             en: "Has a free tier; requires network access to Google.")
        case "groq":
            return localized("summaryProviderGroqNote", zh: "免费额度、响应很快，英文摘要更稳。",
                             ko: "Free tier and very fast; stronger for English summaries.",
                             ja: "無料枠で高速。英語の要約が安定。",
                             fr: "Offre gratuite et très rapide ; meilleur en anglais.",
                             en: "Free tier and very fast; stronger for English summaries.")
        case "openrouter":
            return localized("summaryProviderOpenRouterNote", zh: "可选带 :free 后缀的免费模型，额度受上游限制。",
                             ko: "Choose models with the :free suffix; quota depends on upstream.",
                             ja: ":free サフィックスの無料モデルを選択。枠は上流に依存。",
                             fr: "Choisissez des modèles :free ; le quota dépend du fournisseur.",
                             en: "Choose models with the :free suffix; quota depends on upstream.")
        case "siliconflow":
            return localized("summaryProviderSiliconFlowNote", zh: "国内可直连，注册赠送额度。",
                             ko: "Direct access in China; signup credit included.",
                             ja: "中国国内から直結。登録時にクレジット付与。",
                             fr: "Accès direct en Chine ; crédit offert à l'inscription.",
                             en: "Direct access in China; signup credit included.")
        case "ollama":
            return localized("summaryProviderOllamaNote", zh: "需要先 ollama pull 一个模型，并在下方选择它。",
                             ko: "Run ollama pull first, then select the model below.",
                             ja: "先に ollama pull でモデルを取得し、下で選択してください。",
                             fr: "Exécutez d'abord ollama pull, puis sélectionnez le modèle ci-dessous.",
                             en: "Run ollama pull first, then select the model below.")
        case "openai":
            return localized("summaryProviderOpenAINote", zh: "按 token 计费，质量稳定。",
                             ko: "Billed per token; stable quality.",
                             ja: "トークン課金。品質が安定。",
                             fr: "Facturé au token ; qualité stable.",
                             en: "Billed per token; stable quality.")
        case "anthropic":
            return localized("summaryProviderAnthropicNote", zh: "按 token 计费。",
                             ko: "Billed per token.", ja: "トークン課金。",
                             fr: "Facturé au token.", en: "Billed per token.")
        default:
            return nil
        }
    }

    static var summaryAPIKey: String {
        localized("summaryAPIKey", zh: "API Key", ko: "API 키", ja: "API キー",
                  fr: "Clé API", en: "API key")
    }

    static var summaryAPIKeyDesc: String {
        localized("summaryAPIKeyDesc", zh: "保存在钥匙串；留空表示不启用云端摘要。",
                  ko: "키체인에 저장됩니다. 비우면 클라우드 요약을 사용하지 않습니다.",
                  ja: "キーチェーンに保存します。空欄ならクラウド要約は無効です。",
                  fr: "Stockée dans le trousseau ; vide = résumé cloud désactivé.",
                  en: "Stored in Keychain; leave empty to disable cloud summaries.")
    }

    static var summaryModel: String {
        localized("summaryModel", zh: "模型", ko: "모델", ja: "モデル",
                  fr: "Modèle", en: "Model")
    }

    static var summaryModelDesc: String {
        localized("summaryModelDesc", zh: "留空使用默认模型。", ko: "비우면 기본 모델을 사용합니다.",
                  ja: "空欄なら既定モデルを使います。", fr: "Vide = modèle par défaut.",
                  en: "Leave empty for the default model.")
    }

    static var save: String {
        localized("save", zh: "保存", ko: "저장", ja: "保存", fr: "Enregistrer", en: "Save")
    }

    static var mascotIconStyle: String {        localized("mascotIconStyle", zh: "图标风格", ko: "아이콘 스타일", ja: "アイコンのスタイル",
                  fr: "Style d'icône", en: "Icon style")
    }

    static var mascotIconStyleDesc: String {
        localized("mascotIconStyleDesc",
                  zh: "收起状态与卡片上的图标来源：自绘吉祥物、对应软件的真实 Logo，或自定义图片。",
                  ko: "접힌 상태와 카드에 표시할 아이콘 소스입니다.",
                  ja: "収納時とカードに表示するアイコンの種類です。",
                  fr: "Source de l'icône affichée sur la pilule et les cartes.",
                  en: "Where the icon on the pill and cards comes from.")
    }

    static var mascotStyleMascot: String {
        localized("mascotStyleMascot", zh: "吉祥物", ko: "마스코트", ja: "マスコット",
                  fr: "Mascotte", en: "Mascot")
    }

    static var mascotStyleAppLogo: String {
        localized("mascotStyleAppLogo", zh: "软件 Logo", ko: "앱 로고", ja: "アプリのロゴ",
                  fr: "Logo de l'app", en: "App logo")
    }

    static var mascotStyleCustom: String {
        localized("mascotStyleCustom", zh: "自定义图片", ko: "사용자 이미지", ja: "カスタム画像",
                  fr: "Image personnalisée", en: "Custom image")
    }

    static var mascotChooseImage: String {
        localized("mascotChooseImage", zh: "选择图片…", ko: "이미지 선택…", ja: "画像を選択…",
                  fr: "Choisir une image…", en: "Choose image…")
    }

    static var mascotSaveFailed: String {
        localized("mascotSaveFailed", zh: "无法保存自定义图标", ko: "사용자 아이콘을 저장할 수 없습니다",
                  ja: "カスタムアイコンを保存できません", fr: "Impossible d’enregistrer l’icône",
                  en: "Could not save custom icon")
    }

    static var mascotClearImage: String {
        localized("mascotClearImage", zh: "清除", ko: "지우기", ja: "クリア",
                  fr: "Effacer", en: "Clear")
    }

    static func mascotTask(_ number: Int) -> String {
        String(format: localized("mascotTask", zh: "任务 %d", ko: "작업 %d", ja: "タスク %d", fr: "Tâche %d", en: "Task %d"), number)
    }
    static var completedNeedsReview: String {
        localized("completedNeedsReview", zh: "已完成 · 未查看", ko: "완료 · 읽지 않음", ja: "完了 · 未確認", fr: "Terminé · Non consulté", en: "Completed · Unviewed")
    }
    static var markCompletionReviewed: String {
        localized("markCompletionReviewed", zh: "标为已查看", ko: "확인함으로 표시", ja: "確認済みにする", fr: "Marquer comme consulté", en: "Mark as viewed")
    }
    static var mascotGuideTitle: String {
        localized("mascotGuideTitle", zh: "吉祥物识别图例", ko: "마스코트 안내", ja: "マスコットの凡例", fr: "Légende des mascottes", en: "Mascot legend")
    }
    static var mascotGuideSummary: String {
        localized("mascotGuideSummary", zh: "造型认软件，配色区分聊天，表情和角标认状态。", ko: "모양은 앱, 색상은 대화, 표정과 배지는 상태를 나타냅니다.", ja: "形はアプリ、色は会話、表情とバッジは状態を示します。", fr: "La forme identifie l’app, la couleur distingue les conversations, l’expression et le badge indiquent l’état.", en: "Shape identifies the app, color distinguishes conversations, and expressions and badges show state.")
    }
    static var mascotTaskGuide: String {
        localized("mascotTaskGuide", zh: "同一聊天／任务保留配色。更多任务可在展开列表中查看；打开详情或主动跳转后确认已查看。", ko: "같은 대화와 작업은 색상을 유지합니다. 펼친 목록에서 다른 작업을 확인할 수 있습니다. 세부정보를 열거나 작업으로 이동하면 완료 결과를 확인한 것으로 표시합니다.", ja: "同じ会話・タスクは配色を保持します。ほかのタスクは展開した一覧で確認できます。詳細表示またはタスクへの移動で完了結果を確認済みにします。", fr: "Une conversation ou tâche conserve sa couleur. Consultez les autres tâches dans la liste dépliée. Ouvrir les détails ou accéder à la tâche marque son résultat comme consulté.", en: "A conversation or task keeps its color. View more tasks in the expanded list. Opening details or jumping to a task marks its completion viewed.")
    }

    static var historySaveFailed: String {
        localized("historySaveFailed", zh: "历史暂未保存，相关会话将保留供重试。",
                  ko: "기록이 저장되지 않았습니다. 재시도를 위해 세션을 유지합니다.",
                  ja: "履歴は未保存です。再試行できるようセッションを保持します。",
                  fr: "Historique non enregistré. Les sessions sont conservées pour réessayer.",
                  en: "History is not saved. Sessions are retained so you can retry.")
    }

    static var retryHistorySave: String {
        localized("retryHistorySave", zh: "重试保存", ko: "저장 재시도", ja: "保存を再試行",
                  fr: "Réessayer l’enregistrement", en: "Retry saving")
    }

    static var collapsePanel: String {
        localized("collapsePanel", zh: "收起面板", ko: "패널 접기", ja: "パネルを折りたたむ",
                  fr: "Réduire le panneau", en: "Collapse panel")
    }

    static var searchHistory: String {
        localized("searchHistory", zh: "搜索", ko: "검색", ja: "検索", fr: "Rechercher", en: "Search")
    }
    static var clearHistorySearch: String {
        localized("clearHistorySearch", zh: "清除搜索", ko: "검색 지우기", ja: "検索を解除", fr: "Effacer la recherche", en: "Clear search")
    }
    static var historyReadFailed: String {
        localized("historyReadFailed", zh: "历史读取失败", ko: "기록을 읽지 못했습니다", ja: "履歴を読み込めませんでした", fr: "Lecture de l’historique impossible", en: "History could not be loaded")
    }
    static var retryHistoryRead: String {
        localized("retryHistoryRead", zh: "重新读取", ko: "다시 읽기", ja: "再読み込み", fr: "Réessayer", en: "Retry loading")
    }
    static var noHistoryMatches: String {
        localized("noHistoryMatches", zh: "没有匹配的历史记录", ko: "일치하는 기록 없음", ja: "一致する履歴はありません", fr: "Aucun historique correspondant", en: "No matching history")
    }
    static var historyPreviousPage: String {
        localized("historyPreviousPage", zh: "上一页", ko: "이전", ja: "前へ", fr: "Précédent", en: "Previous")
    }
    static var historyNextPage: String {
        localized("historyNextPage", zh: "下一页", ko: "다음", ja: "次へ", fr: "Suivant", en: "Next")
    }
    static func historyPageSummary(_ page: Int, _ pages: Int, _ count: Int) -> String {
        localized("historyPageSummary", zh: "第 \(page)/\(pages) 页 · 共 \(count) 条",
                  ko: "\(page)/\(pages) 페이지 · \(count)개", ja: "\(page)/\(pages) ページ · \(count) 件",
                  fr: "Page \(page)/\(pages) · \(count) entrées", en: "Page \(page)/\(pages) · \(count) records")
    }
    static var exportAllHistory: String {
        localized("exportAllHistory", zh: "导出全部历史", ko: "전체 기록 내보내기", ja: "すべての履歴を書き出す", fr: "Exporter tout l’historique", en: "Export all history")
    }
    static var historyExportScope: String {
        localized("historyExportScope", zh: "导出全部会话、聊天和工具输入输出，不受当前搜索或页码限制。",
                  ko: "현재 검색이나 페이지에 관계없이 모든 세션, 대화, 도구 입력과 출력을 내보냅니다.",
                  ja: "検索やページに関係なく、全セッション、会話、ツールの入出力を書き出します。",
                  fr: "Exporte toutes les sessions, conversations et entrées/sorties d’outils, sans limite de recherche ou de page.",
                  en: "Exports all sessions, chats and tool inputs/outputs, regardless of the current search or page.")
    }
    static var historyExportFailed: String {
        localized("historyExportFailed", zh: "历史导出失败", ko: "기록 내보내기 실패", ja: "履歴の書き出しに失敗しました", fr: "Échec de l’export", en: "History export failed")
    }
    static func historyExportSucceeded(_ count: Int) -> String {
        localized("historyExportSucceeded", zh: "已导出 \(count) 条历史记录", ko: "기록 \(count)개 내보냄", ja: "履歴 \(count) 件を書き出しました",
                  fr: "\(count) entrées exportées", en: "Exported \(count) history records")
    }
    static var showHistoryExport: String {
        localized("showHistoryExport", zh: "在 Finder 中显示", ko: "Finder에서 보기", ja: "Finderに表示", fr: "Afficher dans le Finder", en: "Show in Finder")
    }
    static var historyClearScope: String {
        localized("historyClearScope", zh: "删除全部已结束会话及其聊天和工具记录，包括当前搜索以外的记录。未结束会话会保留。此操作无法撤销。",
                  ko: "현재 검색 범위 밖의 기록을 포함해 종료된 모든 세션, 대화 및 도구 기록을 삭제합니다. 진행 중인 세션은 유지됩니다. 되돌릴 수 없습니다.",
                  ja: "検索範囲外も含め、終了した全セッションと会話・ツール履歴を削除します。未終了のセッションは保持します。取り消せません。",
                  fr: "Supprime toutes les sessions terminées et leurs conversations et outils, même hors de la recherche. Les sessions en cours sont conservées. Cette action est irréversible.",
                  en: "Deletes all ended sessions and their chats and tool records, including records outside this search. Unfinished sessions are kept. This cannot be undone.")
    }

    static var activeSessions: String {
        localized("activeSessions",
            zh: "个活跃会话", ko: "개 활성 세션", ja: "件のアクティブセッション", fr: " sessions actives",
            en: " active")
    }

    static var approveTitle: String {
        localized("approveTitle",
            zh: "批准", ko: "허용", ja: "許可", fr: "Autoriser",
            en: "Allow")
    }

    static var denyTitle: String {
        localized("denyTitle",
            zh: "拒绝", ko: "거부", ja: "拒否", fr: "Refuser",
            en: "Deny")
    }

    static var permissionDenyWithReason: String {
        localized("permissionDenyWithReason",
            zh: "拒绝并说明", ko: "이유와 함께 거부", ja: "理由を添えて拒否",
            fr: "Refuser avec explication", en: "Deny with reason")
    }

    static var permissionDenyReasonPlaceholder: String {
        localized("permissionDenyReasonPlaceholder",
            zh: "告诉 Agent 为什么拒绝，或换一种做法", ko: "거부 이유 또는 다른 방법을 에이전트에 알려 주세요",
            ja: "拒否する理由や別の方法をエージェントに伝えてください",
            fr: "Expliquez à l’agent pourquoi refuser ou quoi faire à la place",
            en: "Tell the agent why, or what to do instead")
    }

    static var permissionSubmitDeny: String {
        localized("permissionSubmitDeny",
            zh: "提交拒绝", ko: "거부 제출", ja: "拒否を送信", fr: "Envoyer le refus",
            en: "Submit denial")
    }

    static var permissionCancel: String {
        localized("permissionCancel",
            zh: "取消", ko: "취소", ja: "キャンセル", fr: "Annuler",
            en: "Cancel")
    }

    static var permissionEditInput: String {
        localized("permissionEditInput",
            zh: "修改后批准", ko: "수정 후 허용", ja: "変更して許可",
            fr: "Modifier puis approuver", en: "Approve with changes")
    }

    static var permissionEditHint: String {
        localized("permissionEditHint",
            zh: "只修改这次调用的参数；Claude 仍会重新检查 deny/ask 规则",
            ko: "이번 호출의 인자만 수정합니다. Claude가 deny/ask 규칙을 다시 검사합니다",
            ja: "今回の呼び出しの引数だけを変更します。Claude は deny/ask ルールを再確認します",
            fr: "Modifie uniquement les paramètres de cet appel ; Claude réévalue les règles deny/ask",
            en: "Only changes this call; Claude still rechecks deny/ask rules")
    }

    static var permissionEditCommandLabel: String {
        localized("permissionEditCommandLabel",
            zh: "命令", ko: "명령", ja: "コマンド", fr: "Commande",
            en: "Command")
    }

    static var permissionEditJSONLabel: String {
        localized("permissionEditJSONLabel",
            zh: "工具参数 JSON", ko: "도구 인자 JSON", ja: "ツール引数 JSON",
            fr: "Paramètres JSON de l’outil", en: "Tool input JSON")
    }

    static var permissionApproveEdited: String {
        localized("permissionApproveEdited",
            zh: "批准修改", ko: "수정 승인", ja: "変更を承認", fr: "Approuver la modification",
            en: "Approve edit")
    }

    static var permissionInvalidInput: String {
        localized("permissionInvalidInput",
            zh: "参数必须是 JSON 对象", ko: "인자는 JSON 객체여야 합니다",
            ja: "引数は JSON オブジェクトである必要があります",
            fr: "Les paramètres doivent être un objet JSON",
            en: "Input must be a JSON object")
    }

    static var permissionEmptyCommand: String {
        localized("permissionEmptyCommand",
            zh: "命令不能为空", ko: "명령은 비워 둘 수 없습니다", ja: "コマンドを空にできません",
            fr: "La commande ne peut pas être vide", en: "Command cannot be empty")
    }

    static var permissionDenyAndStop: String {
        localized("permissionDenyAndStop",
            zh: "拒绝并停止", ko: "거부 후 중지", ja: "拒否して停止",
            fr: "Refuser et arrêter", en: "Deny and stop")
    }

    static var permissionStopThisTurn: String {
        localized("permissionStopThisTurn",
            zh: "同时停止本轮", ko: "이번 턴도 중지", ja: "このターンも停止",
            fr: "Arrêter aussi ce tour", en: "Stop this turn too")
    }

    static var permissionStopHint: String {
        localized("permissionStopHint",
            zh: "拒绝后停止 Claude 当前回合，不再让它换一种做法继续",
            ko: "거부 후 Claude의 현재 턴을 중지하여 다른 방식으로 계속하지 않게 합니다",
            ja: "拒否後に Claude の現在のターンを停止し、別の方法で続行させません",
            fr: "Refuse puis arrête le tour actuel de Claude au lieu de le laisser réessayer",
            en: "Deny and stop Claude's current turn instead of letting it try another approach")
    }

    static var permissionAllowForSession: String {
        localized("permissionAllowForSession",
            zh: "本会话允许此命令", ko: "이 세션에서 이 명령 허용", ja: "このセッションでこのコマンドを許可",
            fr: "Autoriser cette commande pour la session", en: "Allow this command for this session")
    }

    static var permissionAllowForSessionHint: String {
        localized("permissionAllowForSessionHint",
            zh: "只允许完全相同、无通配符的 Bash 命令；会话结束即失效，不写入设置文件",
            ko: "완전히 같고 와일드카드가 없는 Bash 명령만 허용합니다. 세션이 끝나면 사라지며 설정 파일에 기록하지 않습니다",
            ja: "完全に同じでワイルドカードを含まない Bash コマンドだけを許可します。セッション終了時に失効し、設定ファイルには書きません",
            fr: "Autorise uniquement une commande Bash identique et sans joker ; expire avec la session et n’écrit aucun fichier de réglages",
            en: "Allow only an identical, wildcard-free Bash command; expires with the session and writes no settings file")
    }

    static var planApprove: String {
        localized("planApprove",
            zh: "批准计划", ko: "계획 승인", ja: "計画を承認", fr: "Approuver le plan",
            en: "Approve Plan")
    }

    static var planDeny: String {
        localized("planDeny",
            zh: "拒绝计划", ko: "계획 거부", ja: "計画を拒否", fr: "Refuser le plan",
            en: "Deny Plan")
    }

    static var planFeedback: String {
        localized("planFeedback",
            zh: "反馈意见...", ko: "피드백...", ja: "フィードバック...", fr: "Commentaires...",
            en: "Feedback...")
    }

    static var viewFullPlan: String {
        localized("viewFullPlan",
            zh: "查看完整计划", ko: "전체 계획 보기", ja: "計画の全文を表示", fr: "Voir le plan complet",
            en: "View full plan")
    }

    static var viewPermissionDetails: String {
        localized("viewPermissionDetails",
            zh: "查看完整请求", ko: "전체 요청 보기", ja: "リクエスト全体を表示", fr: "Voir la demande complète",
            en: "View full request")
    }

    static var interactionSending: String {
        localized("interactionSending",
            zh: "正在发送…", ko: "전송 중…", ja: "送信中…", fr: "Envoi en cours…",
            en: "Sending…")
    }

    static var interactionSent: String {
        localized("interactionSent",
            zh: "已发送，等待 Agent 更新", ko: "전송됨 · 에이전트 업데이트 대기 중", ja: "送信済み · エージェントの更新を待機中", fr: "Envoyé · en attente de l’agent",
            en: "Sent · waiting for the agent to update")
    }

    static var interactionFailed: String {
        localized("interactionFailed",
            zh: "发送失败，请前往 Agent 重新发起", ko: "전송 실패. 에이전트에서 요청을 다시 시작하세요.", ja: "送信できませんでした。エージェントでリクエストをやり直してください。", fr: "Échec de l’envoi. Relancez la demande dans l’agent.",
            en: "Sending failed. Start a new request in the agent.")
    }

    static var interactionOpenAgent: String {
        localized("interactionOpenAgent",
            zh: "前往 Agent 处理", ko: "에이전트에서 처리", ja: "エージェントで操作", fr: "Ouvrir dans l’agent",
            en: "Continue in agent")
    }

    static var questionUnavailable: String {
        localized("questionUnavailable",
            zh: "问题或选项不完整，请前往 Agent 处理", ko: "질문 또는 선택지가 불완전합니다. 에이전트에서 처리하세요.", ja: "質問または選択肢が不完全です。エージェントで操作してください。", fr: "Question ou choix incomplets. Continuez dans l’agent.",
            en: "The question or choices are incomplete. Continue in the agent.")
    }

    static var customAnswer: String {
        localized("customAnswer", zh: "输入其他回答", ko: "직접 답변 입력", ja: "回答を入力", fr: "Saisir une réponse", en: "Type a custom answer")
    }

    static var sendAnswer: String {
        localized("sendAnswer", zh: "发送", ko: "보내기", ja: "送信", fr: "Envoyer", en: "Send")
    }

    static var permissionDiffAvailable: String {
        localized("permissionDiffAvailable",
            zh: "包含文件改动，展开查看完整 diff", ko: "파일 변경 사항이 있습니다. 펼쳐서 전체 diff를 확인하세요.", ja: "ファイル変更があります。展開して差分全体を確認してください。", fr: "Modifications incluses. Développez pour voir le diff complet.",
            en: "Includes file changes. Expand to read the full diff.")
    }

    static var permissionDiffPreview: String {
        localized("permissionDiffPreview",
            zh: "改动预览", ko: "변경 미리보기", ja: "変更プレビュー",
            fr: "Aperçu des modifications", en: "Change preview")
    }

    static var permissionDiffReplaceAll: String {
        localized("permissionDiffReplaceAll",
            zh: "替换全部匹配", ko: "모든 일치 항목 바꾸기", ja: "一致箇所をすべて置換",
            fr: "Remplacer toutes les occurrences", en: "Replace all matches")
    }

    static var permissionDiffTruncated: String {
        localized("permissionDiffTruncated",
            zh: "预览已截断，完整内容见下方工具参数", ko: "미리보기가 잘렸습니다. 전체 내용은 아래 도구 매개변수를 확인하세요.", ja: "プレビューは切り詰められました。全体は下のツールパラメーターを確認してください。", fr: "Aperçu tronqué. Voir les paramètres de l’outil ci-dessous.",
            en: "Preview truncated. See the full tool parameters below.")
    }

    static var permissionDiffNoChanges: String {
        localized("permissionDiffNoChanges",
            zh: "无可见改动", ko: "표시할 변경 없음", ja: "表示できる変更なし",
            fr: "Aucune modification visible", en: "No visible changes")
    }

    static var permissionDiffEmptyWrite: String {
        localized("permissionDiffEmptyWrite",
            zh: "将写入空文件", ko: "빈 파일을 씁니다", ja: "空のファイルを書き込みます",
            fr: "Écrit un fichier vide", en: "Writes an empty file")
    }

    static var permissionDiffNotebookDelete: String {
        localized("permissionDiffNotebookDelete",
            zh: "删除指定 Notebook 单元格", ko: "지정한 Notebook 셀을 삭제합니다", ja: "指定した Notebook セルを削除します",
            fr: "Supprime la cellule Notebook indiquée", en: "Deletes the specified Notebook cell")
    }

    static var permissionDiffWriteHint: String {
        localized("permissionDiffWriteHint",
            zh: "Write 预览的是完整写入内容，可能覆盖现有文件", ko: "Write는 전체 작성 내용을 미리 보여 주며 기존 파일을 덮어쓸 수 있습니다", ja: "Write は書き込む内容全体を表示し、既存ファイルを上書きする可能性があります",
            fr: "Write affiche le contenu complet à écrire et peut remplacer le fichier existant", en: "Write previews the full content to write and may overwrite the existing file")
    }

    static var permissionDiffPartialHint: String {
        localized("permissionDiffPartialHint",
            zh: "仅预览工具参数中的改动片段，未读取目标文件", ko: "도구 매개변수의 변경 일부만 미리 보며 대상 파일을 읽지 않습니다", ja: "ツールパラメーター内の変更部分のみを表示し、対象ファイルは読みません",
            fr: "Aperçu limité aux fragments de modification des paramètres ; le fichier cible n’est pas lu", en: "Preview only the change fragments in the tool parameters; the target file is not read")
    }

    static func permissionDiffHunk(_ index: Int) -> String {
        localized("permissionDiffHunk",
            zh: "修改 \(index)", ko: "변경 \(index)", ja: "変更 \(index)",
            fr: "Modification \(index)", en: "Change \(index)")
    }

    static func permissionDiffMoreHunks(_ count: Int) -> String {
        localized("permissionDiffMoreHunks",
            zh: "还有 \(count) 处修改未显示", ko: "표시하지 않은 변경 \(count)개 더 있음", ja: "未表示の変更が \(count) 件あります",
            fr: "\(count) modification(s) supplémentaire(s) non affichée(s)", en: "\(count) more change(s) not shown")
    }

    static var permissionRawInput: String {
        localized("permissionRawInput",
            zh: "完整工具参数", ko: "전체 도구 매개변수", ja: "完全なツールパラメーター", fr: "Paramètres complets de l’outil",
            en: "Full tool parameters")
    }

    static var quotaUnknown: String {
        localized("quotaUnknown", zh: "额度未知", ko: "한도 알 수 없음", ja: "上限不明", fr: "Quota inconnu", en: "Quota unknown")
    }

    static func quotaTokensUsed(_ tokens: String) -> String {
        localized("quotaTokensUsed", zh: "本地已用 \(tokens) tokens", ko: "로컬에서 \(tokens) 토큰 사용", ja: "ローカル使用済み \(tokens) トークン", fr: "\(tokens) tokens utilisés localement", en: "\(tokens) tokens used locally")
    }

    static func quotaTokensRemaining(_ tokens: String) -> String {
        localized("quotaTokensRemaining", zh: "剩余 \(tokens) tokens", ko: "\(tokens) 토큰 남음", ja: "残り \(tokens) トークン", fr: "\(tokens) tokens restants", en: "\(tokens) tokens left")
    }

    static var quotaAPIAvailable: String {
        localized("quotaAPIAvailable", zh: "API 可访问", ko: "API 연결 가능", ja: "API 接続可能", fr: "API accessible", en: "API reachable")
    }

    static var quotaAPIUnavailable: String {
        localized("quotaAPIUnavailable", zh: "API 不可访问", ko: "API 연결 불가", ja: "API 接続不可", fr: "API inaccessible", en: "API unreachable")
    }

    static var jumpTitle: String {
        localized("jumpTitle",
            zh: "跳转", ko: "이동", ja: "ジャンプ", fr: "Aller",
            en: "Jump")
    }

    static var running: String {
        localized("running",
            zh: "运行中", ko: "실행 중", ja: "実行中", fr: "En cours",
            en: "Running")
    }

    static var thinking: String {
        localized("thinking",
            zh: "思考中", ko: "생각 중", ja: "思考中", fr: "Réflexion",
            en: "Thinking")
    }

    static var done: String {
        localized("done",
            zh: "完成", ko: "완료", ja: "完了", fr: "Terminé",
            en: "Done")
    }

    static var idle: String {
        localized("idle",
            zh: "空闲", ko: "대기", ja: "待機中", fr: "Inactif",
            en: "Idle")
    }

    static var error: String {
        localized("error",
            zh: "错误", ko: "오류", ja: "エラー", fr: "Erreur",
            en: "Error")
    }

    static var permission: String {
        localized("permission",
            zh: "权限审批", ko: "권한 승인", ja: "権限承認", fr: "Autorisation",
            en: "Permission")
    }

    static var permissionDeferToCodex: String {
        localized("permissionDeferToCodex",
            zh: "交回 Codex 确认", ko: "Codex에서 확인", ja: "Codex で確認",
            fr: "Confirmer dans Codex", en: "Review in Codex")
    }

    static var permissionDeferToNative: String {
        localized("permissionDeferToNative",
            zh: "交回 Cursor 确认", ko: "Cursor로 넘기기", ja: "Cursor に戻す", fr: "Renvoyer à Cursor",
            en: "Hand off to Cursor")
    }

    static func permissionQueueCount(_ count: Int) -> String {
        localized("permissionQueueCount",
            zh: "另有 \(count) 个待审批", ko: "대기 중 \(count)건 더 있음",
            ja: "保留中 \(count) 件", fr: "\(count) autre(s) en attente",
            en: "\(count) more waiting")
    }

    static func subagentPermission(_ agentID: String) -> String {
        localized("subagentPermission",
            zh: "子代理 · \(agentID)", ko: "하위 에이전트 · \(agentID)",
            ja: "サブエージェント · \(agentID)", fr: "Sous-agent · \(agentID)",
            en: "Subagent · \(agentID)")
    }

    static var approvalHistory: String {
        localized("approvalHistory",
            zh: "最近审批", ko: "최근 승인", ja: "最近の承認", fr: "Décisions récentes",
            en: "Recent decisions")
    }

    static var paneApprovalHistory: String {
        localized("paneApprovalHistory",
            zh: "审批记录", ko: "승인 기록", ja: "承認履歴", fr: "Historique d’approbation",
            en: "Approvals")
    }

    static var approvalHistoryDesc: String {
        localized("approvalHistoryDesc",
            zh: "本地账本只保存决定、来源和 payload 哈希，不复制完整命令或文件内容。",
            ko: "로컬 원장은 결정, 출처, payload 해시만 저장하며 전체 명령이나 파일 내용은 복사하지 않습니다.",
            ja: "ローカル台帳は決定・出所・payload ハッシュのみを保存し、完全なコマンドやファイル内容は複製しません。",
            fr: "Le registre local conserve la décision, l’origine et le hachage du payload, sans copier la commande ni le contenu du fichier.",
            en: "The local ledger stores decisions, origins and payload hashes only; it never copies full commands or file contents.")
    }

    static var approvalChainValid: String {
        localized("approvalChainValid",
            zh: "哈希链完整", ko: "해시 체인 정상", ja: "ハッシュチェーン正常", fr: "Chaîne de hachage intacte",
            en: "Hash chain intact")
    }

    static var approvalChainBroken: String {
        localized("approvalChainBroken",
            zh: "哈希链断裂", ko: "해시 체인 손상", ja: "ハッシュチェーン破損", fr: "Chaîne de hachage rompue",
            en: "Hash chain broken")
    }

    static var approvalLedgerUnavailable: String {
        localized("approvalLedgerUnavailable",
            zh: "账本不可用", ko: "원장을 사용할 수 없음", ja: "台帳を利用できません", fr: "Registre indisponible",
            en: "Ledger unavailable")
    }

    static var approvalFilterAll: String {
        localized("approvalFilterAll",
            zh: "全部决定", ko: "모든 결정", ja: "すべての決定", fr: "Toutes les décisions",
            en: "All decisions")
    }

    static var approvalSearchPlaceholder: String {
        localized("approvalSearchPlaceholder",
            zh: "搜索工具 / 会话 / 来源", ko: "도구 / 세션 / 출처 검색",
            ja: "ツール / セッション / 出所を検索", fr: "Rechercher outil / session / origine",
            en: "Search tool / session / origin")
    }

    static var approvalRefresh: String {
        localized("approvalRefresh",
            zh: "刷新", ko: "새로고침", ja: "更新", fr: "Actualiser",
            en: "Refresh")
    }

    static var approvalExport: String {
        localized("approvalExport",
            zh: "导出完整 JSONL", ko: "전체 JSONL 내보내기", ja: "完全な JSONL を書き出す",
            fr: "Exporter le JSONL complet", en: "Export full JSONL")
    }

    static var approvalReveal: String {
        localized("approvalReveal",
            zh: "在 Finder 中显示", ko: "Finder에서 보기", ja: "Finder に表示", fr: "Afficher dans le Finder",
            en: "Show in Finder")
    }

    static var approvalEmpty: String {
        localized("approvalEmpty",
            zh: "还没有审批记录。", ko: "아직 승인 기록이 없습니다.", ja: "承認履歴はまだありません。",
            fr: "Aucune décision pour le moment.", en: "No decisions recorded yet.")
    }

    static var approvalExportOK: String {
        localized("approvalExportOK",
            zh: "已导出", ko: "내보냄", ja: "書き出し完了", fr: "Exporté",
            en: "Exported")
    }

    static var approvalExportFailed: String {
        localized("approvalExportFailed",
            zh: "导出失败", ko: "내보내기 실패", ja: "書き出し失敗", fr: "Échec de l’export",
            en: "Export failed")
    }

    static func approvalDecision(_ decision: ApprovalAuditDecision) -> String {
        switch decision {
        case .approved:
            return localized("approvalDecision.approved",
                zh: "已允许", ko: "승인됨", ja: "許可", fr: "Autorisé", en: "Allowed")
        case .denied:
            return localized("approvalDecision.denied",
                zh: "已拒绝", ko: "거부됨", ja: "拒否", fr: "Refusé", en: "Denied")
        case .deferred:
            return localized("approvalDecision.deferred",
                zh: "交回原生", ko: "네이티브로 넘김", ja: "ネイティブへ", fr: "Renvoyé", en: "Native")
        case .expired:
            return localized("approvalDecision.expired",
                zh: "已超时", ko: "시간 초과", ja: "タイムアウト", fr: "Expiré", en: "Expired")
        case .nativeResolved:
            return localized("approvalDecision.nativeResolved",
                zh: "原生已处理", ko: "네이티브 처리됨", ja: "ネイティブ処理済み", fr: "Traité nativement", en: "Native resolved")
        case .nativeTurnEnded:
            return localized("approvalDecision.nativeTurnEnded",
                zh: "原生轮次结束", ko: "네이티브 턴 종료", ja: "ネイティブターン終了", fr: "Tour natif terminé", en: "Native turn ended")
        case .cancelled:
            return localized("approvalDecision.cancelled",
                zh: "已取消", ko: "취소됨", ja: "キャンセル", fr: "Annulé", en: "Cancelled")
        }
    }

    static var question: String {
        localized("question",
            zh: "问题回答", ko: "질문 답변", ja: "質問回答", fr: "Question",
            en: "Question")
    }

    static var review: String {
        localized("review",
            zh: "计划审查", ko: "계획 검토", ja: "計画レビュー", fr: "Révision",
            en: "Review")
    }

    static var compacting: String {
        localized("compacting",
            zh: "压缩中", ko: "압축 중", ja: "圧縮中", fr: "Compactage",
            en: "Compacting")
    }

    static var settings: String {
        localized("settings",
            zh: "设置", ko: "설정", ja: "設定", fr: "Paramètres",
            en: "Settings")
    }

    static var soundMute: String {
        localized("soundMute",
            zh: "静音", ko: "음소거", ja: "ミュート", fr: "Silence",
            en: "Mute")
    }

    static var unmute: String {
        localized("unmute",
            zh: "取消静音", ko: "음소거 해제", ja: "ミュート解除", fr: "Réactiver le son",
            en: "Unmute")
    }

    static var prefsEllipsis: String {
        localized("prefsEllipsis",
            zh: "设置...", ko: "설정...", ja: "設定...", fr: "Paramètres...",
            en: "Preferences...")
    }

    static var quitApp: String {
        localized("quitApp",
            zh: "退出 X Island", ko: "X Island 종료", ja: "X Islandを終了", fr: "Quitter X Island",
            en: "Quit X Island")
    }

    static var dismissAll: String {
        localized("dismissAll",
            zh: "关闭所有会话", ko: "모든 세션 닫기", ja: "すべてのセッションを閉じる", fr: "Fermer toutes les sessions",
            en: "Dismiss All Sessions")
    }

    static var ready: String {
        localized("ready",
            zh: "就绪", ko: "준비됨", ja: "準備完了", fr: "Prêt",
            en: "Ready")
    }

    static var active: String {
        localized("active",
            zh: "活跃", ko: "활성", ja: "アクティブ", fr: "actifs",
            en: "active")
    }

    static var total: String {
        localized("total",
            zh: "总计", ko: "총", ja: "合計", fr: "total",
            en: "total")
    }

    // MARK: - Preferences

    static var language: String {
        localized("language",
            zh: "语言", ko: "언어", ja: "言語", fr: "Langue",
            en: "Language")
    }

    static var bypassMode: String {
        localized("bypassMode",
            zh: "自动模式", ko: "자동 모드", ja: "自動モード", fr: "Mode automatique",
            en: "Bypass mode")
    }

    static var bypassDesc: String {
        localized("bypassDesc",
            zh: "自动批准所有权限、问题和计划审查", ko: "모든 권한, 질문, 계획 검토 자동 승인",
            ja: "すべての権限、質問、計画レビューを自動承認",
            fr: "Approuver automatiquement toutes les autorisations, questions et révisions de plan",
            en: "Auto-approve all permissions, questions, and plan reviews")
    }

    static var panelWidth: String {
        localized("panelWidth",
            zh: "面板宽度", ko: "패널 너비", ja: "パネル幅", fr: "Largeur du panneau",
            en: "Panel width")
    }

    static var islandWidth: String {
        localized("islandWidth",
            zh: "岛宽度", ko: "섬 너비", ja: "アイランド幅", fr: "Largeur de l'île",
            en: "Island width")
    }

    static var islandHeight: String {
        localized("islandHeight",
            zh: "岛高度", ko: "섬 높이", ja: "アイランド高さ", fr: "Hauteur de l'île",
            en: "Island height")
    }

    static var panelMaxHeight: String {
        localized("panelMaxHeight",
            zh: "面板最大高度", ko: "패널 최대 높이", ja: "パネル最大高さ", fr: "Hauteur max du panneau",
            en: "Panel max height")
    }

    static var panelSizePx: (_ px: Int) -> String = { px in
        switch effectiveLanguage {
        case "zh": return "\(px)像素"
        case "ko": return "\(px)px"
        case "ja": return "\(px)px"
        case "fr": return "\(px) px"
        default: return "\(px)px"
        }
    }

    // MARK: - Sound

    static var soundEnabled: String {
        localized("soundEnabled",
            zh: "声音开关", ko: "사운드 켜기", ja: "サウンドオン", fr: "Son activé",
            en: "Sound enabled")
    }

    static var volume: String {
        localized("volume",
            zh: "音量", ko: "볼륨", ja: "音量", fr: "Volume",
            en: "Volume")
    }

    // MARK: - Quiet Hours

    static var quietHours: String {
        localized("quietHours",
            zh: "定时勿扰", ko: "방해 금지 시간", ja: "おやすみ時間", fr: "Heures de silence",
            en: "Quiet Hours")
    }

    static var enableQuietHours: String {
        localized("enableQuietHours",
            zh: "启用定时勿扰", ko: "방해 금지 시간 활성화", ja: "おやすみ時間を有効にする",
            fr: "Activer les heures de silence",
            en: "Enable quiet hours")
    }

    static var fromTime: String {
        localized("fromTime",
            zh: "从", ko: "시작", ja: "開始", fr: "De",
            en: "From")
    }

    static var toTime: String {
        localized("toTime",
            zh: "至", ko: "종료", ja: "終了", fr: "À",
            en: "To")
    }

    static var statusLabel: String {
        localized("status",
            zh: "状态", ko: "상태", ja: "状態", fr: "Statut",
            en: "Status")
    }

    static var quietHoursActive: String {
        localized("quietHoursActive",
            zh: "勿扰中 — 声音已静音", ko: "활성화됨 — 음소거됨", ja: "有効 — ミュート中",
            fr: "Actif — sons coupés",
            en: "Active — sounds muted")
    }

    static var quietHoursInactive: String {
        localized("quietHoursInactive",
            zh: "非勿扰时段", ko: "방해 금지 시간 아님", ja: "時間外",
            fr: "Hors période de silence",
            en: "Outside quiet hours")
    }

    static var disabled: String {
        localized("disabled",
            zh: "已禁用", ko: "비활성화됨", ja: "無効", fr: "Désactivé",
            en: "Disabled")
    }

    // MARK: - Mute Rules

    static var muteRules: String {
        localized("muteRules",
            zh: "静音规则", ko: "음소거 규칙", ja: "ミュートルール", fr: "Règles de silence",
            en: "Mute Rules")
    }

    static var noRules: String {
        localized("noRules",
            zh: "暂无规则", ko: "규칙 없음", ja: "ルールなし", fr: "Aucune règle",
            en: "No rules configured")
    }

    static var regexPattern: String {
        localized("regexPattern",
            zh: "正则表达式", ko: "정규식 패턴", ja: "正規表現パターン", fr: "Expression régulière",
            en: "Regex pattern")
    }

    static var addRule: String {
        localized("addRule",
            zh: "添加", ko: "추가", ja: "追加", fr: "Ajouter",
            en: "Add")
    }

    // MARK: - Recap

    static var recap: String {
        localized("recap",
            zh: "回顾", ko: "요약", ja: "サマリー", fr: "Résumé",
            en: "Recap")
    }

    static var showMore: String {
        localized("showMore",
            zh: "展开更多", ko: "더 보기", ja: "もっと見る", fr: "Voir plus",
            en: "Show more")
    }

    static var showLess: String {
        localized("showLess",
            zh: "收起", ko: "접기", ja: "閉じる", fr: "Voir moins",
            en: "Show less")
    }

    // MARK: - Subagent

    static var completionUnconfirmed: String {
        localized("completionUnconfirmed",
            zh: "完成未确认", ko: "완료 확인 안 됨", ja: "完了未確認", fr: "Fin non confirmée",
            en: "Completion unconfirmed")
    }

    static func subagentCount(_ count: Int) -> String {
        switch effectiveLanguage {
        case "zh": return "\(count)个子代理"
        case "ko": return "하위 에이전트 \(count)개"
        case "ja": return "\(count)個のサブエージェント"
        case "fr": return "\(count) sous-agent\(count > 1 ? "s" : "")"
        default: return "\(count) subagent\(count > 1 ? "s" : "")"
        }
    }

    static func subagentCountRunning(_ count: Int) -> String {
        switch effectiveLanguage {
        case "zh": return "\(count)个子代理运行中"
        case "ko": return "하위 에이전트 \(count)개 실행 중"
        case "ja": return "\(count)個のサブエージェントが実行中"
        case "fr": return "\(count) sous-agent\(count > 1 ? "s" : "") en cours"
        default: return "\(count) subagent\(count > 1 ? "s" : "") running"
        }
    }

    // MARK: - General prefs

    static var usageQuota: String {
        localized("usageQuota",
            zh: "用量配额", ko: "사용량 할당량", ja: "使用量", fr: "Quota d'utilisation",
            en: "Usage Quota")
    }

    static func tokensLeft(_ provider: String, _ tokens: String) -> String {
        switch effectiveLanguage {
        case "zh": return "\(provider): 剩余 \(tokens) tokens"
        case "ko": return "\(provider): \(tokens) 남음"
        case "ja": return "\(provider): 残り\(tokens)トークン"
        case "fr": return "\(provider): \(tokens) restants"
        default: return "\(provider): \(tokens) left"
        }
    }

    static var autoCollapse: String {
        localized("autoCollapse",
            zh: "自动收起", ko: "자동 접기", ja: "自動で折りたたむ", fr: "Réduction automatique",
            en: "Auto-collapse")
    }

    static var completedDisplay: String {
        localized("completedDisplay",
            zh: "完成会话显示", ko: "완료 세션 표시", ja: "完了セッション表示", fr: "Affichage terminé",
            en: "Completed display")
    }

    static var smartSuppression: String {
        localized("smartSuppression",
            zh: "智能抑制", ko: "스마트 억제", ja: "スマート抑制", fr: "Suppression intelligente",
            en: "Smart suppression")
    }

    static var soundEffects: String {
        localized("soundEffects",
            zh: "音效", ko: "음향 효과", ja: "効果音", fr: "Effets sonores",
            en: "Sound effects")
    }

    static var importSoundPack: String {
        localized("importSoundPack",
            zh: "导入音效包", ko: "사운드 팩 가져오기", ja: "サウンドパックをインポート", fr: "Importer un pack audio",
            en: "Import Sound Pack")
    }

    static var builtinPack: String {
        localized("builtinPack",
            zh: "内置", ko: "내장", ja: "内蔵", fr: "Intégré",
            en: "Built-in")
    }

    static var agentConfig: String {
        localized("agentConfig",
            zh: "Agent 配置", ko: "에이전트 구성", ja: "エージェント設定", fr: "Configuration de l'agent",
            en: "Agent Configuration")
    }

    static var autoConfigured: String {
        localized("autoConfigured",
            zh: "已自动配置", ko: "자동 구성됨", ja: "自動設定済み", fr: "Auto-configuré",
            en: "Auto-configured")
    }

    static var notConfigured: String {
        localized("notConfigured",
            zh: "未配置", ko: "구성되지 않음", ja: "未設定", fr: "Non configuré",
            en: "Not configured")
    }

    static var keyboardShortcuts: String {
        localized("keyboardShortcuts",
            zh: "键盘快捷键", ko: "키보드 단축키", ja: "キーボードショートカット", fr: "Raccourcis clavier",
            en: "Keyboard Shortcuts")
    }

    static var activityLog: String {
        localized("activityLog",
            zh: "活动日志", ko: "활동 로그", ja: "アクティビティログ", fr: "Journal d'activité",
            en: "Activity Log")
    }

    static var expandCollapse: String {
        localized("expandCollapse",
            zh: "展开/收起", ko: "확장/접기", ja: "展開/折りたたみ", fr: "Déplier/Replier",
            en: "Expand/Collapse")
    }

    // MARK: - Appearance / Theme

    static var appearanceDark: String {
        localized("appearanceDark",
            zh: "深色", ko: "다크", ja: "ダーク", fr: "Sombre",
            en: "Dark")
    }

    static var appearanceLight: String {
        localized("appearanceLight",
            zh: "浅色", ko: "라이트", ja: "ライト", fr: "Clair",
            en: "Light")
    }

    static var appearanceSystem: String {
        localized("appearanceSystem",
            zh: "跟随系统", ko: "시스템", ja: "システム", fr: "Système",
            en: "System")
    }

    static var appearanceSection: String {
        localized("appearanceSection",
            zh: "外观", ko: "외관", ja: "外観", fr: "Apparence",
            en: "Appearance")
    }

    static var themeShortcut: String {
        localized("themeShortcut",
            zh: "切换主题", ko: "테마 전환", ja: "テーマ切替", fr: "Changer de thème",
            en: "Toggle theme")
    }

    // MARK: - Preferences section titles

    static var sectionSystem: String {
        localized("system",
            zh: "系统", ko: "시스템", ja: "システム", fr: "Système",
            en: "System")
    }

    static var sectionBehavior: String {
        localized("behavior",
            zh: "行为", ko: "동작", ja: "動作", fr: "Comportement",
            en: "Behavior")
    }

    static var sectionDisplay: String {
        localized("display",
            zh: "显示", ko: "표시", ja: "表示", fr: "Affichage",
            en: "Display")
    }

    static var sectionInteraction: String {
        localized("sectionInteraction",
            zh: "交互", ko: "상호작용", ja: "操作", fr: "Interaction",
            en: "Interaction")
    }

    static var sectionSound: String {
        localized("sectionSound",
            zh: "声音", ko: "사운드", ja: "サウンド", fr: "Son",
            en: "Sound")
    }

    static var sectionPlayback: String {
        localized("playback",
            zh: "播放", ko: "재생", ja: "再生", fr: "Lecture",
            en: "Playback")
    }

    static var sectionEvents: String {
        localized("sectionEvents",
            zh: "事件", ko: "이벤트", ja: "イベント", fr: "Événements",
            en: "Events")
    }

    static var sectionSoundPack: String {
        localized("sectionSoundPack",
            zh: "音效包", ko: "사운드 팩", ja: "サウンドパック", fr: "Pack audio",
            en: "Sound Pack")
    }

    static var sectionUsageTracking: String {
        localized("usageTracking",
            zh: "用量追踪", ko: "사용량 추적", ja: "使用量追跡", fr: "Suivi d'utilisation",
            en: "Usage Tracking")
    }

    static var sectionRemoteServers: String {
        localized("remoteServers",
            zh: "远程服务器", ko: "원격 서버", ja: "リモートサーバー", fr: "Serveurs distants",
            en: "Remote Servers")
    }

    static var sectionCLIHooks: String {
        localized("cliHooks",
            zh: "CLI Hooks", ko: "CLI 훅", ja: "CLIフック", fr: "Hooks CLI",
            en: "CLI Hooks")
    }

    static var sectionIDEIntegration: String {
        localized("ideIntegration",
            zh: "IDE 集成", ko: "IDE 통합", ja: "IDE統合", fr: "Intégration IDE",
            en: "IDE Integration")
    }

    static var sectionMaintenance: String {
        localized("maintenance",
            zh: "维护", ko: "유지보수", ja: "メンテナンス", fr: "Maintenance",
            en: "Maintenance")
    }

    static var sectionSessions: String {
        localized("sectionSessions",
            zh: "会话", ko: "세션", ja: "セッション", fr: "Sessions",
            en: "Sessions")
    }

    static var sectionAbout: String {
        localized("sectionAbout",
            zh: "关于", ko: "정보", ja: "について", fr: "À propos",
            en: "About")
    }

    // MARK: - History

    static var sectionHistory: String {
        localized("sectionHistory",
            zh: "历史", ko: "기록", ja: "履歴", fr: "Historique",
            en: "History")
    }

    static var historyRetentionDays: String {
        localized("historyRetentionDays",
            zh: "历史保留天数", ko: "기록 보존 기간", ja: "履歴保持日数", fr: "Durée de rétention",
            en: "Retention days")
    }

    static var clearHistory: String {
        localized("clearHistory",
            zh: "清除历史", ko: "기록 삭제", ja: "履歴をクリア", fr: "Effacer l'historique",
            en: "Clear History")
    }

    static var noHistory: String {
        localized("noHistory",
            zh: "暂无历史记录", ko: "기록 없음", ja: "履歴なし", fr: "Aucun historique",
            en: "No history yet")
    }

    static var sectionMacPrivacy: String {
        localized("sectionMacPrivacy",
            zh: "macOS 隐私与授权",
            ko: "macOS 개인정보 보호 및 권한",
            ja: "macOSのプライバシーとアクセス",
            fr: "Confidentialité et accès macOS",
            en: "macOS Privacy & Access")
    }

    static var macPrivacyIntro: String {
        localized("macPrivacyIntro",
            zh: "首次使用可在系统设置中授予所需权限：「自动化」用于跳转终端标签；辅助功能仅在部分场景需要。",
            ko: "첫 실행 시 시스템에서 권한을 허용하세요. 터미널 탭 이동에는 「자동화」가 필요합니다.",
            ja: "初回はシステム設定で許可してください。ターミナルタブへのジャンプには「自動化」が必要です。",
            fr: "Lors de la première utilisation, accordez les accès requis dans Réglages. « Automatisation » sert à aller à l’onglet du terminal.",
            en: "On first launch, grant access in System Settings. Automation is needed for jumping to terminal tabs (Apple Events).")
    }

    static var openPrivacySecurityButton: String {
        localized("openPrivacySecurityButton",
            zh: "隐私与安全性…", ko: "개인정보 보호 및 보안…", ja: "プライバシーとセキュリティ…", fr: "Confidentialité et sécurité…",
            en: "Privacy & Security…")
    }

    static var openAccessibilityButton: String {
        localized("openAccessibilityButton",
            zh: "辅助功能…", ko: "손쉬운 사용…", ja: "アクセシビリティ…", fr: "Accessibilité…",
            en: "Accessibility…")
    }

    static var openAutomationButton: String {
        localized("openAutomationButton",
            zh: "自动化（Apple 事件）…", ko: "자동화(Apple 이벤트)…", ja: "自動化（Apple イベント）…", fr: "Automatisation (Événements Apple)…",
            en: "Automation (Apple Events)…")
    }

    static var openLoginItemsButton: String {
        localized("openLoginItemsButton",
            zh: "登录项与扩展…", ko: "로그인 항목 및 확장…", ja: "ログイン項目と拡張機能…", fr: "Ouverture et extensions…",
            en: "Login Items & Extensions…")
    }

    // MARK: - Preferences pane titles

    static var paneGeneral: String {
        localized("paneGeneral",
            zh: "通用", ko: "일반", ja: "一般", fr: "Général",
            en: "General")
    }

    static var paneDisplay: String {
        localized("paneDisplay",
            zh: "显示", ko: "표시", ja: "表示", fr: "Affichage",
            en: "Display")
    }

    static var paneIntegration: String {
        localized("paneIntegration",
            zh: "联动", ko: "연동", ja: "連携", fr: "Intégration",
            en: "Integration")
    }

    static var paneAgents: String {
        localized("paneAgents",
            zh: "代理", ko: "에이전트", ja: "エージェント", fr: "Agents",
            en: "Agents")
    }

    // MARK: - Preferences misc rows

    static var launchAtLogin: String {
        localized("launchAtLogin",
            zh: "登录时启动", ko: "로그인 시 시작", ja: "ログイン時に起動", fr: "Lancer à l'ouverture",
            en: "Launch at Login")
    }

    static var showOnAllSpaces: String {
        localized("showOnAllSpaces",
            zh: "在所有桌面显示", ko: "모든 데스크탑에 표시", ja: "すべてのデスクトップに表示",
            fr: "Afficher sur tous les bureaux",
            en: "Show on all Spaces")
    }

    static var hideInFullscreen: String {
        localized("hideInFullscreen",
            zh: "全屏时隐藏", ko: "전체 화면 시 숨기기", ja: "フルスクリーン時に隠す",
            fr: "Masquer en plein écran",
            en: "Hide in fullscreen")
    }

    static var autoHideIdle: String {
        localized("autoHideIdle",
            zh: "空闲时自动隐藏", ko: "유휴 시 자동 숨기기", ja: "アイドル時に自動非表示",
            fr: "Masquer automatiquement en inactivité",
            en: "Auto-hide when idle")
    }

    static var compactBadges: String {
        localized("compactBadges",
            zh: "紧凑标签", ko: "소형 배지", ja: "コンパクトバッジ", fr: "Badges compacts",
            en: "Compact badges")
    }

    static var showTimestamps: String {
        localized("showTimestamps",
            zh: "显示时间戳", ko: "타임스탬프 표시", ja: "タイムスタンプを表示",
            fr: "Afficher l'horodatage",
            en: "Show timestamps")
    }

    static var recapOnlyCards: String {
        localized("recapOnlyCards",
            zh: "会话卡片只显示摘要", ko: "세션 카드에 요약만 표시", ja: "セッションカードは要約のみ",
            fr: "Cartes de session : résumé seul",
            en: "Session cards: summary only")
    }

    static var recapOnlyCardsDesc: String {
        localized("recapOnlyCardsDesc",
            zh: "隐藏提示词、回复流和工具调用，只保留结束后的 AI 摘要。没有摘要的会话会显示占位提示。",
            ko: "프롬프트, 응답 스트림, 도구 호출을 숨기고 완료 후 AI 요약만 표시합니다. 요약이 없는 세션에는 안내 문구가 표시됩니다.",
            ja: "プロンプト、応答ストリーム、ツール呼び出しを隠し、完了後の AI 要約だけを表示します。要約がないセッションには案内が表示されます。",
            fr: "Masque les invites, le flux de réponse et les appels d'outils ; seule la synthèse IA est affichée. Les sessions sans synthèse affichent un texte indicatif.",
            en: "Hide prompts, streaming replies and tool calls; keep only the post-run AI summary. Sessions without a summary show a placeholder.")
    }

    static var recapUnavailable: String {
        localized("recapUnavailable",
            zh: "此会话还没有摘要（由客户端在结束后上报）",
            ko: "이 세션에는 아직 요약이 없습니다(클라이언트가 완료 후 보고)",
            ja: "このセッションにはまだ要約がありません(クライアントが完了後に報告)",
            fr: "Pas encore de synthèse pour cette session (fournie par le client à la fin)",
            en: "No summary for this session yet (reported by the client on completion)")
    }

    static var activeWindow: String {
        localized("activeWindow", zh: "活跃窗口", ko: "활성 기간", ja: "アクティブ期間",
                  fr: "Fenêtre active", en: "Active window")
    }

    static var activeWindowDesc: String {
        localized("activeWindowDesc",
            zh: "只显示这段时间内有对话的会话；右键会话可保留，搜索不受限制。",
            ko: "이 기간에 대화가 있는 세션만 표시합니다. 세션을 마우스 오른쪽 클릭해 유지할 수 있으며 검색은 제한되지 않습니다.",
            ja: "この期間内に対話のあるセッションのみ表示します。右クリックで保持でき、検索は制限されません。",
            fr: "Affiche les sessions actives sur cette période ; clic droit pour en conserver une. La recherche n'est pas limitée.",
            en: "Show sessions with activity in this window. Right-click a session to keep it; search is not limited.")
    }

    static var allSessions: String {
        localized("allSessions", zh: "全部", ko: "전체", ja: "すべて",
                  fr: "Tout", en: "All")
    }

    static var pinActiveSession: String {
        localized("pinActiveSession", zh: "保留在活跃列表", ko: "활성 목록에 유지",
                  ja: "アクティブ一覧に保持", fr: "Garder dans la liste active",
                  en: "Keep in active list")
    }

    static var unpinActiveSession: String {
        localized("unpinActiveSession", zh: "取消保留", ko: "유지 해제",
                  ja: "保持を解除", fr: "Ne plus garder",
                  en: "Stop keeping")
    }

    static var noActiveSessions: String {
        localized("noActiveSessions", zh: "最近没有活跃会话", ko: "최근 활성 세션이 없습니다",
                  ja: "最近のアクティブセッションはありません", fr: "Aucune session active récemment",
                  en: "No active sessions recently")
    }

    static var noActiveSessionsDesc: String {
        localized("noActiveSessionsDesc",
            zh: "可在设置中调整「活跃窗口」，或直接搜索历史会话。",
            ko: "설정에서 '활성 기간'을 조정하거나 기록 세션을 검색하세요.",
            ja: "設定で「アクティブ期間」を変更するか、過去のセッションを検索してください。",
            fr: "Ajustez la « fenêtre active » dans les réglages, ou recherchez une session plus ancienne.",
            en: "Adjust the active window in settings, or search for an older session.")
    }

    static var showAllSessions: String {
        localized("showAllSessions", zh: "显示全部会话", ko: "모든 세션 표시",
                  ja: "すべてのセッションを表示", fr: "Afficher toutes les sessions",
                  en: "Show all sessions")
    }

    static var jumpInProgress: String {
        localized("jumpInProgress", zh: "正在跳转…", ko: "이동 중…", ja: "移動中…",
                  fr: "Ouverture…", en: "Opening…")
    }

    static var continueNextStep: String {
        localized("continueNextStep", zh: "继续下一步", ko: "다음 단계 계속",
                  ja: "次のステップへ", fr: "Continuer", en: "Continue")
    }

    static var continuePasted: String {
        localized("continuePasted", zh: "已粘贴，按回车发送", ko: "붙여넣었습니다. Enter로 전송하세요",
                  ja: "貼り付けました。Enter で送信", fr: "Collé — appuyez sur Entrée pour envoyer",
                  en: "Pasted — press Return to send")
    }

    static var continueCopied: String {
        localized("continueCopied", zh: "已复制，请按 ⌘V 粘贴后回车", ko: "복사했습니다. ⌘V로 붙여넣고 Enter",
                  ja: "コピーしました。⌘V で貼り付けて Enter", fr: "Copié — collez avec ⌘V puis Entrée",
                  en: "Copied — paste with ⌘V, then Return")
    }

    static var continueNeedsAccessibility: String {
        localized("continueNeedsAccessibility",
                  zh: "已复制；请在「隐私与安全性 → 辅助功能」允许 X Island 后重试",
                  ko: "복사했습니다. '개인정보 보호 및 보안 → 손쉬운 사용'에서 X Island를 허용한 뒤 다시 시도하세요",
                  ja: "コピーしました。「プライバシーとセキュリティ → アクセシビリティ」で X Island を許可して再試行してください",
                  fr: "Copié ; autorisez X Island dans « Confidentialité et sécurité → Accessibilité » puis réessayez",
                  en: "Copied — allow X Island in Privacy & Security → Accessibility, then retry")
    }

    static var continueNeedsAccessibilityPath: String {        localized("continueNeedsAccessibilityPath",
                  zh: "已复制；把 %@ 拖入「辅助功能」列表即可（设置与 Finder 已打开）",
                  ko: "복사했습니다. %@ 를 '손쉬운 사용' 목록으로 끌어다 놓으세요(설정과 Finder를 열었습니다)",
                  ja: "コピーしました。%@ を「アクセシビリティ」リストへドラッグしてください(設定と Finder を開きました)",
                  fr: "Copié ; glissez %@ dans la liste « Accessibilité » (réglages et Finder ouverts)",
                  en: "Copied — drag %@ into the Accessibility list (Settings and Finder opened)")
    }

    // MARK: - Permissions

    static var panePermissions: String {
        localized("panePermissions", zh: "权限", ko: "권한", ja: "権限",
                  fr: "Autorisations", en: "Permissions")
    }

    static var permissionsMovedTitle: String {
        localized("permissionsMovedTitle",
                  zh: "权限已集中到「权限」页",
                  ko: "권한이 '권한' 탭으로 모였습니다",
                  ja: "権限は「権限」タブにまとまりました",
                  fr: "Les autorisations sont regroupées dans l'onglet « Autorisations »",
                  en: "Permissions are grouped in the Permissions tab")
    }

    static var permissionsMovedDetail: String {
        localized("permissionsMovedDetail",
                  zh: "辅助功能、自动化、通知的状态与授权入口都在那里，并支持把应用图标直接拖进系统设置。",
                  ko: "손쉬운 사용, 자동화, 알림의 상태와 허용 항목이 모두 그곳에 있으며 앱 아이콘을 시스템 설정으로 끌어다 놓을 수 있습니다.",
                  ja: "アクセシビリティ、オートメーション、通知の状態と許可の入口がそこにあり、アプリアイコンをシステム設定へ直接ドラッグできます。",
                  fr: "Les états et entrées d'autorisation pour Accessibilité, Automatisation et Notifications s'y trouvent, avec glisser-déposer de l'icône dans Réglages Système.",
                  en: "Accessibility, Automation and Notifications status and authorization entries live there, with drag-and-drop of the app icon into System Settings.")
    }

    static var permissionsGo: String {
        localized("permissionsGo", zh: "前往", ko: "이동", ja: "移動",
                  fr: "Aller", en: "Go")
    }

    static var permissionAccessibility: String {
        localized("permissionAccessibility", zh: "辅助功能", ko: "손쉬운 사용", ja: "アクセシビリティ",
                  fr: "Accessibilité", en: "Accessibility")
    }

    static var permissionAccessibilityDetailPath: String {
        localized("permissionAccessibilityDetailPath",
                  zh: "「继续下一步」自动粘贴需要。当前运行：%@",
                  ko: "'다음 단계 계속' 자동 붙여넣기에 필요합니다. 현재 실행: %@",
                  ja: "「次のステップへ」の自動貼り付けに必要です。現在の実行: %@",
                  fr: "Requis pour le collage automatique. Exécution actuelle : %@",
                  en: "Required for Continue auto-paste. Running from: %@")
    }

    static var permissionReauthAfterUpdate: String {
        localized("permissionReauthAfterUpdate",
                  zh: "版本已更新，旧授权条目已清理。请把 X Island 重新拖入列表。",
                  ko: "버전이 업데이트되어 이전 권한 항목을 정리했습니다. X Island를 목록에 다시 추가하세요.",
                  ja: "バージョン更新に伴い古い権限項目を整理しました。X Island を再度リストへ追加してください。",
                  fr: "Version mise à jour : les anciennes entrées ont été nettoyées. Ajoutez à nouveau X Island.",
                  en: "Version updated — old entries were cleared. Drag X Island into the list again.")
    }

    static var permissionResetAccessibility: String {
        localized("permissionResetAccessibility", zh: "重置授权", ko: "권한 초기화",
                  ja: "権限をリセット", fr: "Réinitialiser", en: "Reset")
    }

    static var permissionRelaunch: String {
        localized("permissionRelaunch", zh: "重启应用", ko: "앱 재시작",
                  ja: "アプリを再起動", fr: "Relancer l'app", en: "Relaunch")
    }

    static var permissionResetDone: String {
        localized("permissionResetDone",
                  zh: "已重置。请重新拖入 X Island，若仍未生效请重启应用。",
                  ko: "초기화되었습니다. X Island를 다시 추가하세요. 그래도 안 되면 앱을 재시작하세요.",
                  ja: "リセットしました。X Island を再度追加してください。改善しない場合はアプリを再起動してください。",
                  fr: "Réinitialisé. Ajoutez à nouveau X Island ; redémarrez l'app si nécessaire.",
                  en: "Reset. Drag X Island in again; restart the app if it still fails.")
    }

    static var permissionAccessibilityDetail: String {
        localized("permissionAccessibilityDetail",
                  zh: "「继续下一步」自动粘贴需要；更新版本后需重新拖入一次。",
                  ko: "'다음 단계 계속' 자동 붙여넣기에 필요하며, 업데이트 후 다시 추가해야 합니다.",
                  ja: "「次のステップへ」の自動貼り付けに必要です。更新後は再度追加が必要です。",
                  fr: "Requis pour le collage automatique de « Continuer » ; à réautoriser après chaque mise à jour.",
                  en: "Required for Continue auto-paste; re-authorize after each update.")
    }

    static var permissionAutomation: String {
        localized("permissionAutomation", zh: "自动化", ko: "자동화", ja: "オートメーション",
                  fr: "Automatisation", en: "Automation")
    }

    static var permissionAutomationDetail: String {
        localized("permissionAutomationDetail",
                  zh: "跳转到终端标签页时使用，首次会由系统询问。",
                  ko: "터미널 탭으로 이동할 때 사용하며, 처음 한 번 시스템이 묻습니다.",
                  ja: "ターミナルのタブへ移動する際に使用します。初回はシステムが確認します。",
                  fr: "Utilisé pour revenir à l'onglet du terminal ; demandé par le système la première fois.",
                  en: "Used when jumping back to a terminal tab; macOS asks once.")
    }

    static var permissionNotifications: String {
        localized("permissionNotifications", zh: "通知", ko: "알림", ja: "通知",
                  fr: "Notifications", en: "Notifications")
    }

    static var permissionNotificationsDetail: String {
        localized("permissionNotificationsDetail",
                  zh: "任务完成与审批提醒使用系统通知。",
                  ko: "작업 완료 및 승인 알림에 시스템 알림을 사용합니다.",
                  ja: "タスク完了と承認の通知にシステム通知を使用します。",
                  fr: "Les alertes de fin de tâche et d'approbation utilisent les notifications système.",
                  en: "Task completion and approval reminders use system notifications.")
    }

    static var permissionGranted: String {
        localized("permissionGranted", zh: "已允许", ko: "허용됨", ja: "許可済み",
                  fr: "Autorisé", en: "Allowed")
    }

    static var permissionMissing: String {
        localized("permissionMissing", zh: "未允许", ko: "허용 안 됨", ja: "未許可",
                  fr: "Non autorisé", en: "Not allowed")
    }

    static var permissionOnDemand: String {
        localized("permissionOnDemand", zh: "按需", ko: "필요 시", ja: "必要時",
                  fr: "À la demande", en: "On demand")
    }

    static var permissionOpenSettings: String {
        localized("permissionOpenSettings", zh: "打开设置", ko: "설정 열기", ja: "設定を開く",
                  fr: "Ouvrir les réglages", en: "Open Settings")
    }

    static var permissionOpenAndFloat: String {
        localized("permissionOpenAndFloat", zh: "打开并浮起图标", ko: "설정 열고 아이콘 띄우기",
                  ja: "設定を開いてアイコンを表示", fr: "Ouvrir et afficher l'icône",
                  en: "Open & float icon")
    }

    static var permissionDragHint: String {
        localized("permissionDragHint",
                  zh: "拖到右侧「%@」列表",
                  ko: "오른쪽 '%@' 목록으로 끌어다 놓으세요",
                  ja: "右側の「%@」リストへドラッグ",
                  fr: "Glissez dans la liste « %@ » à droite",
                  en: "Drag into “%@” on the right")
    }

    static var permissionDragBannerHint: String {
        localized("permissionDragBannerHint",
                  zh: "将 %@ 拖到上方列表以允许「辅助功能」",
                  ko: "%@ 를 위쪽 목록으로 끌어 '손쉬운 사용'을 허용하세요",
                  ja: "%@ を上のリストへドラッグして「アクセシビリティ」を許可",
                  fr: "Glissez %@ dans la liste ci-dessus pour autoriser « Accessibilité »",
                  en: "Drag %@ into the list above to allow Accessibility")
    }

    static var permissionDragFallbackHint: String {
        localized("permissionDragFallbackHint",
                  zh: "若拖拽无效，点列表下方的 + 选择该 App",
                  ko: "끌어다 놓기가 안 되면 목록 아래 + 를 눌러 앱을 선택하세요",
                  ja: "ドラッグできない場合はリスト下の + からアプリを選択してください",
                  fr: "Si le glisser ne fonctionne pas, cliquez sur + sous la liste",
                  en: "If dragging fails, click + under the list to choose the app")
    }

    static var permissionDragBarTitle: String {        localized("permissionDragBarTitle",
                  zh: "%@（点我拖动）",
                  ko: "%@ (끌어서 이동)",
                  ja: "%@ (ドラッグして移動)",
                  fr: "%@ (glisser)",
                  en: "%@ (drag me)")
    }

    static var permissionDragClose: String {
        localized("permissionDragClose", zh: "关闭", ko: "닫기", ja: "閉じる",
                  fr: "Fermer", en: "Close")
    }

    static var permissionRevealApp: String {
        localized("permissionRevealApp", zh: "显示 App", ko: "앱 보기", ja: "アプリを表示",
                  fr: "Afficher l'app", en: "Show App")
    }

    static var permissionRefresh: String {
        localized("permissionRefresh", zh: "刷新状态", ko: "상태 새로고침", ja: "状態を更新",
                  fr: "Actualiser", en: "Refresh")
    }

    static var permissionHint: String {
        localized("permissionHint",
                  zh: "授权后会自动刷新，无需重启应用。",
                  ko: "허용 후 자동으로 새로고침되며 앱을 다시 시작할 필요가 없습니다.",
                  ja: "許可後は自動で更新されます。アプリの再起動は不要です。",
                  fr: "L'état se met à jour automatiquement, sans redémarrer l'app.",
                  en: "Status refreshes automatically — no need to restart the app.")
    }

    static var localSummary: String {
        localized("localSummary",
            zh: "摘要（本地）", ko: "요약(로컬)", ja: "要約(ローカル)",
            fr: "Résumé (local)", en: "Summary (local)")
    }

    static var compactSummaryLast: String {
        localized("compactSummaryLast",
            zh: "最后：", ko: "마지막: ", ja: "最後: ",
            fr: "Dernier : ", en: "Last: ")
    }

    static var compactSummaryCount: String {
        localized("compactSummaryCount",
            zh: "%d 次工具", ko: "도구 %d회", ja: "ツール %d回",
            fr: "%d outils", en: "%d tools")
    }

    static var compactSummaryDuration: String {
        localized("compactSummaryDuration",
            zh: "用时 %@", ko: "소요 %@", ja: "所要 %@",
            fr: "Durée %@", en: "Duration %@")
    }

    static var reduceMotion: String {
        localized("reduceMotion",
            zh: "减少动画", ko: "모션 줄이기", ja: "モーションを減らす", fr: "Réduire les animations",
            en: "Reduce motion")
    }

    static var hoverToExpandPanel: String {
        localized("hoverToExpandPanel",
            zh: "悬停展开面板", ko: "호버 확장 패널", ja: "ホバーでパネルを展開", fr: "Développer le panneau au survol",
            en: "Hover to expand panel")
    }

    static var scrollDownToExpand: String {
        localized("scrollDownToExpand",
            zh: "双指下滑展开", ko: "두 손가락 아래로 스크롤하여 펼치기", ja: "二本指の下スクロールで展開", fr: "Déplier avec un défilement vers le bas à deux doigts",
            en: "Scroll down to expand")
    }

    static var animationIntensity: String {
        localized("animationIntensity",
            zh: "动画强度", ko: "애니메이션 강도", ja: "アニメーション強度", fr: "Intensité de l'animation",
            en: "Animation intensity")
    }

    static var jellyIntensity: String {
        localized("jellyIntensity",
            zh: "果冻动画强度", ko: "젤리 애니메이션 강도", ja: "ゼリーアニメーション強度", fr: "Intensité de l'animation gélatineuse",
            en: "Jelly animation intensity")
    }

    static var jellyWeak: String {
        localized("jellyWeak",
            zh: "弱", ko: "약함", ja: "弱", fr: "Faible",
            en: "Weak")
    }

    static var jellyMedium: String {
        localized("jellyMedium",
            zh: "中", ko: "중간", ja: "中", fr: "Moyenne",
            en: "Medium")
    }

    static var jellyStrong: String {
        localized("jellyStrong",
            zh: "强", ko: "강함", ja: "強", fr: "Forte",
            en: "Strong")
    }

    static var sectionCollapsedModules: String {
        localized("sectionCollapsedModules",
            zh: "收起态模块", ko: "접힘 상태 모듈", ja: "折りたたみ時のモジュール", fr: "Modules repliés",
            en: "Collapsed modules")
    }

    static var sectionActivityTicker: String {
        localized("sectionActivityTicker",
            zh: "活动跑马灯", ko: "활동 티커", ja: "アクティビティティッカー", fr: "Ticker d'activité",
            en: "Activity ticker")
    }

    static var showCollapsedAgentIcon: String {
        localized("showCollapsedAgentIcon",
            zh: "显示 Agent 图标", ko: "에이전트 아이콘 표시", ja: "エージェントアイコンを表示", fr: "Afficher l'icône de l'agent",
            en: "Show agent icons")
    }

    static var collapsedRecentTaskLimit: String {
        localized("collapsedRecentTaskLimit",
            zh: "最近任务数量", ko: "최근 작업 수", ja: "最近のタスク数", fr: "Nombre de tâches récentes",
            en: "Recent task count")
    }

    static var showCollapsedSessionCount: String {
        localized("showCollapsedSessionCount",
            zh: "显示会话数量", ko: "세션 수 표시", ja: "セッション数を表示", fr: "Afficher le nombre de sessions",
            en: "Show session count")
    }

    static var showCollapsedQuota: String {
        localized("showCollapsedQuota",
            zh: "显示额度摘要", ko: "사용량 요약 표시", ja: "クォータ概要を表示", fr: "Afficher le résumé des quotas",
            en: "Show quota summary")
    }

    static var showActivityTicker: String {
        localized("showActivityTicker",
            zh: "显示活动跑马灯", ko: "활동 티커 표시", ja: "アクティビティティッカーを表示", fr: "Afficher le ticker d'activité",
            en: "Show activity ticker")
    }

    static var activityTickerSpeed: String {
        localized("activityTickerSpeed",
            zh: "跑马灯速度", ko: "티커 속도", ja: "ティッカー速度", fr: "Vitesse du ticker",
            en: "Ticker speed")
    }

    static var tickerContentMode: String {
        localized("tickerContentMode",
            zh: "跑马灯内容", ko: "티커 내용", ja: "ティッカー内容", fr: "Contenu du ticker",
            en: "Ticker content")
    }

    static var tickerContentActivity: String {
        localized("tickerContentActivity",
            zh: "活动状态", ko: "활동 상태", ja: "アクティビティ", fr: "Activité",
            en: "Activity")
    }

    static var tickerContentProject: String {
        localized("tickerContentProject",
            zh: "项目名", ko: "프로젝트", ja: "プロジェクト", fr: "Projet",
            en: "Project")
    }

    static var tickerContentAutomatic: String {
        localized("tickerContentAutomatic",
            zh: "自动轮换", ko: "자동 전환", ja: "自動切替", fr: "Rotation auto",
            en: "Automatic")
    }

    static var permanent: String {
        localized("permanent",
            zh: "永久", ko: "영구", ja: "永続", fr: "Permanent",
            en: "Permanent")
    }

    static var noRemoteServers: String {
        localized("noRemoteServers",
            zh: "未配置远程服务器", ko: "원격 서버 구성 안 됨", ja: "リモートサーバー未設定",
            fr: "Aucun serveur distant configuré",
            en: "No remote servers configured")
    }

    static var enableSwipeSwitch: String {
        localized("enableSwipeSwitch",
            zh: "启用双指横滑切换", ko: "두 손가락 좌우 스와이프 전환", ja: "二本指の横スワイプ切替",
            fr: "Activer le basculement par glissement à deux doigts",
            en: "Enable two-finger swipe switching")
    }

    static var switchSensitivity: String {
        localized("switchSensitivity",
            zh: "切换灵敏度", ko: "전환 민감도", ja: "切替感度", fr: "Sensibilité du basculement",
            en: "Switch sensitivity")
    }

    static var startupDisplay: String {
        localized("startupDisplay",
            zh: "启动时显示", ko: "시작 시 표시", ja: "起動時に表示", fr: "Afficher au lancement",
            en: "Show on launch")
    }

    static var startupLastUsed: String {
        localized("startupLastUsed",
            zh: "上次使用", ko: "마지막 사용", ja: "前回使用", fr: "Dernière utilisée",
            en: "Last used")
    }

    static var sensitivityLow: String {
        localized("sensitivityLow",
            zh: "低", ko: "낮음", ja: "低", fr: "Faible",
            en: "Low")
    }

    static var sensitivityMedium: String {
        localized("sensitivityMedium",
            zh: "中", ko: "중간", ja: "中", fr: "Moyenne",
            en: "Medium")
    }

    static var sensitivityHigh: String {
        localized("sensitivityHigh",
            zh: "高", ko: "높음", ja: "高", fr: "Élevée",
            en: "High")
    }

    // MARK: - 触觉反馈

    static var sectionHaptics: String {
        localized("sectionHaptics",
            zh: "触觉反馈", ko: "햅틱 피드백", ja: "触覚フィードバック", fr: "Retour haptique",
            en: "Haptic feedback")
    }

    static var hapticIntensity: String {
        localized("hapticIntensity",
            zh: "反馈强度", ko: "피드백 강도", ja: "フィードバック強度", fr: "Intensité du retour",
            en: "Feedback level")
    }

    static var hapticIntensityDesc: String {
        localized("hapticIntensityDesc",
            zh: "控制哪些操作会触发触控板振动。档位越高，纳入反馈的事件越多。",
            ko: "어떤 동작이 촉각 피드백을 트리거할지 제어합니다. 단계가 높을수록 더 많은 이벤트가 포함됩니다.",
            ja: "どの操作で触覚フィードバックを返すかを制御します。段階が高いほど対象イベントが増えます。",
            fr: "Contrôle les actions déclenchant un retour haptique. Plus le niveau est élevé, plus d'événements sont inclus.",
            en: "Controls which actions trigger trackpad feedback. Higher levels include more events.")
    }

    static var hapticIntensityOff: String {
        localized("hapticIntensityOff",
            zh: "关闭", ko: "끔", ja: "オフ", fr: "Désactivé",
            en: "Off")
    }

    static var hapticIntensityMinimal: String {
        localized("hapticIntensityMinimal",
            zh: "极简", ko: "최소", ja: "最小", fr: "Minimal",
            en: "Minimal")
    }

    static var hapticIntensityStandard: String {
        localized("hapticIntensityStandard",
            zh: "标准", ko: "표준", ja: "標準", fr: "Standard",
            en: "Standard")
    }

    static var hapticIntensityFull: String {
        localized("hapticIntensityFull",
            zh: "完整", ko: "전체", ja: "フル", fr: "Complet",
            en: "Full")
    }

    static var hapticIntensityOffDesc: String {
        localized("hapticIntensityOffDesc",
            zh: "不产生任何触觉反馈。",
            ko: "촉각 피드백을 전혀 발생시키지 않습니다.",
            ja: "触覚フィードバックを一切発生させません。",
            fr: "Aucun retour haptique.",
            en: "No haptic feedback at all.")
    }

    static var hapticIntensityMinimalDesc: String {
        localized("hapticIntensityMinimalDesc",
            zh: "仅权限审批与失败时反馈，干扰最小。",
            ko: "권한 승인과 실패 시에만 피드백합니다.",
            ja: "権限承認と失敗時のみフィードバックします。",
            fr: "Retour uniquement pour les approbations et échecs.",
            en: "Feedback only for approvals and failures.")
    }

    static var hapticIntensityStandardDesc: String {
        localized("hapticIntensityStandardDesc",
            zh: "在极简基础上加入等待输入与面板展开/收起。",
            ko: "최소에 더해 입력 대기와 패널 열기/닫기를 포함합니다.",
            ja: "最小に加え、入力待ちとパネルの開閉を含みます。",
            fr: "Inclut aussi les saisies en attente et l'ouverture/fermeture du panneau.",
            en: "Adds input prompts and panel expand/collapse.")
    }

    static var hapticIntensityFullDesc: String {
        localized("hapticIntensityFullDesc",
            zh: "所有事件均反馈，包含会话切换与工具完成。",
            ko: "모든 이벤트에 피드백하며 세션 전환과 도구 완료를 포함합니다.",
            ja: "全イベントにフィードバックし、セッション切替とツール完了を含みます。",
            fr: "Tous les événements, y compris le changement de session et la fin d'outil.",
            en: "All events, including session switch and tool completion.")
    }

    static var hapticEventPermission: String {
        localized("hapticEventPermission", zh: "权限审批", ko: "권한 승인", ja: "権限承認", fr: "Approbation", en: "Approval request")
    }

    static var hapticEventInput: String {
        localized("hapticEventInput", zh: "等待输入", ko: "입력 대기", ja: "入力待ち", fr: "Saisie requise", en: "Input required")
    }

    static var hapticEventExpand: String {
        localized("hapticEventExpand", zh: "面板展开", ko: "패널 열기", ja: "パネル展開", fr: "Ouverture du panneau", en: "Panel expand")
    }

    static var hapticEventCollapse: String {
        localized("hapticEventCollapse", zh: "面板收起", ko: "패널 닫기", ja: "パネル収納", fr: "Fermeture du panneau", en: "Panel collapse")
    }

    static var hapticEventSwitch: String {
        localized("hapticEventSwitch", zh: "会话切换", ko: "세션 전환", ja: "セッション切替", fr: "Changement de session", en: "Session switch")
    }

    static var hapticEventToolDone: String {
        localized("hapticEventToolDone", zh: "工具完成", ko: "도구 완료", ja: "ツール完了", fr: "Fin d'outil", en: "Tool completion")
    }

    static var hapticEventFailure: String {
        localized("hapticEventFailure", zh: "失败 / 拒绝", ko: "실패/거부", ja: "失敗・拒否", fr: "Échec / refus", en: "Failure / denial")
    }

    // MARK: - 图标与卡片动效

    static var sectionMicroMotion: String {
        localized("sectionMicroMotion",
            zh: "微动效", ko: "마이크로 모션", ja: "マイクロモーション", fr: "Micro-animations",
            en: "Micro-animations")
    }

    static var symbolEffectsEnabled: String {
        localized("symbolEffectsEnabled",
            zh: "图标动效", ko: "아이콘 효과", ja: "アイコンエフェクト", fr: "Effets d'icône",
            en: "Icon effects")
    }

    static var symbolEffectsEnabledDesc: String {
        localized("symbolEffectsEnabledDesc",
            zh: "状态图标在等待输入时脉动、运行中分层变色、工具完成时弹跳。",
            ko: "대기 중 아이콘은 맥동하고, 실행 중에는 레이어별로 색이 변하며, 완료 시 튕깁니다.",
            ja: "待機中のアイコンは脈動し、実行中は層ごとに色が変わり、完了時は弾みます。",
            fr: "Les icônes pulsent en attente, changent de couleur en cours et rebondissent à la fin.",
            en: "Icons pulse when waiting, shift color while running, and bounce on completion.")
    }

    static var cascadeEntranceEnabled: String {
        localized("cascadeEntranceEnabled",
            zh: "列表入场级联", ko: "목록 순차 등장", ja: "リストの順次表示", fr: "Apparition en cascade",
            en: "Cascading list entrance")
    }

    static var cascadeEntranceEnabledDesc: String {
        localized("cascadeEntranceEnabledDesc",
            zh: "打开面板时，会话卡片依次上浮落定，而非整体闪现。",
            ko: "패널을 열 때 카드가 하나씩 떠오르며 나타납니다.",
            ja: "パネルを開くとカードが順に浮かび上がります。",
            fr: "À l'ouverture, les cartes apparaissent une à une.",
            en: "Cards rise into place one by one when the panel opens.")
    }

    static var proximityLiftEnabled: String {
        localized("proximityLiftEnabled",
            zh: "指针距离感应", ko: "포인터 근접 반응", ja: "ポインタ近接反応", fr: "Réaction de proximité",
            en: "Pointer proximity lift")
    }

    static var proximityLiftEnabledDesc: String {
        localized("proximityLiftEnabledDesc",
            zh: "指针靠近时，附近卡片连续隆起（类似 macOS Dock）。可能增加少量 CPU 占用。",
            ko: "포인터가 가까워지면 주변 카드가 연속적으로 솟아오릅니다(Dock과 유사). CPU 사용량이 약간 증가할 수 있습니다.",
            ja: "ポインタが近づくと周辺カードが連続的に浮き上がります（Dock と同様）。CPU 使用量がわずかに増える場合があります。",
            fr: "Les cartes proches se soulèvent en continu (comme le Dock). Peut augmenter légèrement l'usage CPU.",
            en: "Nearby cards lift continuously as the pointer approaches (like the Dock). May slightly increase CPU usage.")
    }

    static var counterpartInstalled: String {
        localized("counterpartInstalled",
            zh: "应用安装状态", ko: "앱 설치 상태", ja: "アプリのインストール状態", fr: "Installation de l'app",
            en: "App installation")
    }

    static var counterpartProtocol: String {
        localized("counterpartProtocol",
            zh: "协议状态", ko: "프로토콜 상태", ja: "プロトコル状態", fr: "État du protocole",
            en: "Protocol status")
    }

    static var testSwitch: String {
        localized("testSwitch",
            zh: "立即切换测试", ko: "즉시 전환 테스트", ja: "今すぐ切替テスト", fr: "Tester le basculement",
            en: "Switch test")
    }

    static var testSwitchButton: String {
        localized("testSwitchButton",
            zh: "切换到对方", ko: "상대 앱으로 전환", ja: "相手へ切り替え", fr: "Basculer maintenant",
            en: "Switch now")
    }

    static var statusInstalled: String {
        localized("statusInstalled",
            zh: "已安装", ko: "설치됨", ja: "インストール済み", fr: "Installée",
            en: "Installed")
    }

    static var statusMissing: String {
        localized("statusMissing",
            zh: "未安装", ko: "미설치", ja: "未インストール", fr: "Absente",
            en: "Missing")
    }

    static var statusRunning: String {
        localized("statusRunning",
            zh: "运行中", ko: "실행 중", ja: "実行中", fr: "En cours",
            en: "Running")
    }

    static var statusStopped: String {
        localized("statusStopped",
            zh: "未运行", ko: "중지됨", ja: "停止中", fr: "Arrêtée",
            en: "Stopped")
    }

    static var statusReady: String {
        localized("statusReady",
            zh: "协议正常", ko: "준비됨", ja: "準備完了", fr: "Prêt",
            en: "Ready")
    }

    static var statusMisconfigured: String {
        localized("statusMisconfigured",
            zh: "协议异常", ko: "설정 오류", ja: "設定異常", fr: "Mal configuré",
            en: "Misconfigured")
    }

    static var hookActive: String {
        localized("hookActive",
            zh: "已配置", ko: "설정됨", ja: "設定済み", fr: "Configuré",
            en: "Configured")
    }

    static var hookOff: String {
        localized("hookOff",
            zh: "未配置", ko: "미설정", ja: "未設定", fr: "Non configuré",
            en: "Not configured")
    }

    static var hookViaExtension: String {
        localized("hookViaExtension", zh: "通过扩展接入", ko: "확장으로 연결", ja: "拡張機能で接続", fr: "Via une extension", en: "Via extension")
    }

    static var hookViaObserver: String {
        localized("hookViaObserver", zh: "服务状态观察", ko: "서버 상태 관찰", ja: "サーバー状態監視", fr: "Observation du serveur", en: "Server observation")
    }

    static var hookViaCody: String {
        localized("hookViaCody", zh: "Cody Agent 观察", ko: "Cody Agent 관찰", ja: "Cody Agent 監視", fr: "Observation Cody Agent", en: "Cody Agent observation")
    }

    static var hookViaAmazonQ: String {
        localized("hookViaAmazonQ", zh: "旧 Q 进程观察", ko: "이전 Q 프로세스 관찰", ja: "旧 Q プロセス監視", fr: "Observation Q historique", en: "Legacy Q observation")
    }

    static var hookViaWorkBuddy: String {
        localized("hookViaWorkBuddy", zh: "WorkBuddy 插件观察", ko: "WorkBuddy 플러그인 관찰", ja: "WorkBuddy プラグイン監視", fr: "Observation WorkBuddy", en: "WorkBuddy plugin observation")
    }

    static var hookWorkBuddyHint: String {
        localized("hookWorkBuddyHint", zh: "需手动导出并在 WorkBuddy 中安装观察插件。此开关仅控制接收；不会写入配置或回传审批决定。真实客户端验收尚未完成。",
                  ko: "WorkBuddy 관찰 플러그인을 직접 설치해야 합니다. 이 스위치는 수신만 제어합니다.",
                  ja: "監視プラグインを WorkBuddy に手動でインストールしてください。このスイッチは受信のみを制御します。",
                  fr: "Installez manuellement le plugin WorkBuddy. Ce réglage contrôle uniquement la réception.",
                  en: "Manually export and install the WorkBuddy observer plugin. This toggle controls reception only; it does not write configuration or make permission decisions. Native client acceptance is pending.")
    }

    static var hookAmazonQHint: String {
        localized("hookAmazonQHint", zh: "仅接收显式包装的 qchat 1.19.7；需审查选定 agent 的 hooks 配置。不会自动安装，不覆盖 Q IDE 或 Kiro，审批仍在原客户端。",
                  ko: "명시적으로 래핑한 qchat 1.19.7만 지원합니다. 자동 설치하지 않습니다.",
                  ja: "明示的にラップした qchat 1.19.7 のみ対象です。自動設定はしません。",
                  fr: "Uniquement qchat 1.19.7 explicitement enveloppé. Aucune installation automatique.",
                  en: "Receives only explicitly wrapped qchat 1.19.7 with reviewed agent hooks. No automatic installation; Q IDE and Kiro are not covered. Approve in the original client.")
    }

    static var hookCodyHint: String {
        localized("hookCodyHint", zh: "仅接收显式包装的 Cody jsonrpc-stdio 进程；不自动修改 IDE 或认证。普通 Cody CLI/IDE 会话不在此通道范围。",
                  ko: "명시적으로 래핑한 Cody jsonrpc-stdio 프로세스만 관찰합니다.",
                  ja: "明示的にラップした Cody jsonrpc-stdio プロセスのみ監視します。",
                  fr: "Observe uniquement un processus Cody jsonrpc-stdio explicitement enveloppé.",
                  en: "Receives only an explicitly wrapped Cody jsonrpc-stdio process. Does not change IDE or authentication settings. Ordinary CLI/IDE sessions are outside this channel.")
    }

    static var hookObserverHint: String {
        localized("hookObserverHint", zh: "仅接收显式指定的 cn serve 状态；需手动启动限时观察命令。开关不启动服务，不配置 hooks，审批在 Continue 完成。",
                  ko: "명시적으로 지정한 cn serve만 관찰합니다. 승인은 Continue에서 처리합니다.",
                  ja: "明示的に指定した cn serve のみ監視します。承認は Continue で行います。",
                  fr: "Observe uniquement le serveur cn serve choisi explicitement. Approbations dans Continue.",
                  en: "Receives only an explicitly selected cn serve via a manually started, time-limited observer. Does not start a server or configure hooks. Approve in Continue.")
    }

    static var hookViaACP: String {
        localized("hookViaACP", zh: "ACP 外部接入", ko: "ACP 연결", ja: "ACP 連携", fr: "Agent ACP", en: "External ACP")
    }

    static var hookACPHint: String {
        localized("hookACPHint", zh: "需要显式包装选定的外部 ACP Agent；内置 AI 不在此通道范围。此开关控制接收，审批仍在原编辑器完成。",
                  ko: "선택한 외부 ACP Agent를 연결해야 합니다. 승인은 원래 편집기에서 처리합니다.",
                  ja: "選択した外部 ACP Agent の設定が必要です。承認は元のエディターで行います。",
                  fr: "Nécessite un agent ACP externe configuré. Les autorisations restent dans l’éditeur.",
                  en: "Requires explicit wrapping of an external ACP agent. Built-in AI is separate; permissions remain in the editor. This switch controls reception.")
    }

    static var hookPending: String {
        localized("hookPending", zh: "待适配", ko: "통합 대기", ja: "対応準備中", fr: "Intégration en cours", en: "Integration pending")
    }

    static var hookViaModelClient: String {
        localized("hookViaModelClient", zh: "通过客户端接入", ko: "클라이언트 연결", ja: "クライアント経由", fr: "Via le client", en: "Via client")
    }

    static var hookViaKiro: String {
        localized("hookViaKiro", zh: "Kiro V3 手动接入", ko: "Kiro V3 수동 연결", ja: "Kiro V3 手動連携", fr: "Kiro V3 manuel", en: "Manual Kiro V3")
    }

    static var hookKiroHint: String {
        localized("hookKiroHint", zh: "可导出 Kiro CLI 2.31.0 V3 的独立观察配置。请按指南检查并安装；不会自动改写配置，不接管审批，不覆盖 IDE。",
                  ko: "Kiro CLI 2.31.0 V3 관찰 설정을 내보낼 수 있습니다. 자동 설치 또는 승인은 하지 않습니다.",
                  ja: "Kiro CLI 2.31.0 V3 の監視設定を書き出せます。自動設定や承認は行いません。",
                  fr: "Export de configuration pour Kiro CLI 2.31.0 V3. Installation manuelle, sans contrôle des autorisations.",
                  en: "Export an observation configuration for Kiro CLI 2.31.0 V3. Review and install using the guide; no automatic configuration, approval control or IDE coverage.")
    }

    static var hookModelClientHint: String {
        localized("hookModelClientHint", zh: "在 Claude Code、OpenCode、Cline 或 Pi 中选择 GLM，并启用对应客户端的 X Island 接入。会话保留客户端名称，显示其上报的模型；可用 GLM 筛选。",
                  ko: "Claude Code, OpenCode, Cline 또는 Pi에서 GLM을 선택하고 해당 클라이언트를 연결하세요.",
                  ja: "Claude Code、OpenCode、Cline、Pi で GLM を選び、対応するクライアントを連携してください。",
                  fr: "Choisissez GLM dans Claude Code, OpenCode, Cline ou Pi et activez son intégration.",
                  en: "Select GLM in Claude Code, OpenCode, Cline or Pi and enable that client's integration. Sessions keep their client identity, show the reported model and can be filtered by GLM.")
    }

    static var setupGuide: String {
        localized("setupGuide", zh: "接入说明", ko: "설정 안내", ja: "設定ガイド", fr: "Guide", en: "Setup guide")
    }

    static var hookPendingHint: String {
        localized("hookPendingHint", zh: "原生接入仍待实现或验证，已停用旧通用模板；不会改写现有配置。",
                  ko: "기본 통합 검증 대기 중입니다. 기존 설정은 변경하지 않습니다.",
                  ja: "ネイティブ連携は検証中です。既存設定は変更しません。",
                  fr: "L’intégration native reste à valider. La configuration existante est conservée.",
                  en: "Native integration remains pending. Legacy generic templates are disabled and existing configuration is preserved.")
    }

    static var hookExtensionHint: String {
        localized("hookExtensionHint", zh: "需要在对应编辑器安装 X Island Bridge 扩展并启用已支持的来源。此开关控制本应用是否接收该来源。",
                  ko: "편집기에 X Island Bridge 확장이 필요합니다. 이 스위치는 수신을 제어합니다.",
                  ja: "エディターに X Island Bridge 拡張機能が必要です。このスイッチは受信を制御します。",
                  fr: "Nécessite X Island Bridge dans l’éditeur. Ce bouton contrôle la réception.",
                  en: "Requires X Island Bridge in the editor and an enabled supported source. This switch controls reception in this app.")
    }

    static var hookConfigurationHint: String {
        localized("hookConfigurationHint",
            zh: "此处仅检查配置。部分软件还需在原软件中启用或信任后才会生效。",
            ko: "설정 여부만 확인합니다. 일부 앱에서는 활성화하거나 신뢰해야 작동합니다.",
            ja: "設定の有無を確認します。一部のアプリでは有効化や信頼の承認も必要です。",
            fr: "Vérifie la configuration. Certaines applications exigent aussi une activation ou une autorisation de confiance.",
            en: "Checks configuration only. Some apps also require enabling or trusting the hooks in that app.")
    }

    static var ideInstalled: String {
        localized("ideInstalled",
            zh: "已安装", ko: "설치됨", ja: "インストール済み", fr: "Installé",
            en: "Installed")
    }

    static var ideNotFound: String {
        localized("ideNotFound",
            zh: "未找到", ko: "찾을 수 없음", ja: "見つかりません", fr: "Introuvable",
            en: "Not Found")
    }

    // MARK: - Preferences subtitles

    static var autoCollapseDesc: String {
        localized("autoCollapseDesc",
            zh: "鼠标离开面板和岛后自动收起；待审批或待回答时保持展开。关闭后仅手动收起。",
            ko: "포인터가 패널과 아일랜드를 벗어나면 자동으로 접습니다. 승인이나 답변을 기다리는 동안은 펼친 상태를 유지합니다. 끄면 수동으로만 접습니다.",
            ja: "ポインターがパネルとアイランドの外に出ると自動で折りたたみます。承認や回答待ちの間は開いたままにします。オフの場合は手動でのみ折りたたみます。",
            fr: "Réduire lorsque le pointeur quitte le panneau et l’îlot. Rester ouvert pendant une demande d’approbation ou de réponse. Désactiver pour réduire uniquement à la main.",
            en: "Collapse after the pointer leaves both the panel and island. Stay open while awaiting approval or an answer. Turn off to collapse manually only.")
    }

    static var pointerExitCollapseDelay: String {
        localized("pointerExitCollapseDelay",
            zh: "离开后的延迟", ko: "포인터가 벗어난 뒤 지연", ja: "ポインターが離れた後の待ち時間",
            fr: "Délai après sortie du pointeur", en: "Delay after pointer leaves")
    }

    static var pointerExitCollapseDelayDesc: String {
        localized("pointerExitCollapseDelayDesc",
            zh: "所有展开方式共用此延迟。鼠标在面板或岛内时不计时；离开后开始，重新进入会取消。0秒表示立即开始收起动画，不会关闭自动收起。",
            ko: "모든 펼치기 방식에 같은 지연을 적용합니다. 패널과 아일랜드를 벗어나면 시간을 재고, 다시 들어오면 취소합니다. 0초는 자동 접기를 끄는 대신 접기 애니메이션을 즉시 시작합니다.",
            ja: "すべての開き方で同じ待ち時間を使います。パネルとアイランドの外に出ると計時し、戻ると解除します。0秒では自動折りたたみを無効にせず、すぐにアニメーションを開始します。",
            fr: "Le même délai s’applique à toutes les ouvertures. Le décompte commence en quittant le panneau et l’îlot ; le retour l’annule. 0 seconde démarre immédiatement l’animation au lieu de désactiver la réduction automatique.",
            en: "Use the same delay however the panel was opened. Count only after leaving both the panel and island; re-entry cancels it. 0 seconds starts the collapse animation immediately instead of disabling auto-collapse.")
    }

    static var pointerExitCollapseDelayHint: String {
        localized("pointerExitCollapseDelayHint",
            zh: "0 秒：离开后立即开始收起动画。",
            ko: "0초: 포인터가 벗어나면 접기 애니메이션을 즉시 시작합니다.",
            ja: "0秒：ポインターが離れるとすぐに折りたたみアニメーションを開始します。",
            fr: "0 seconde : commencer l’animation dès la sortie du pointeur.",
            en: "0 seconds: start the collapse animation as soon as the pointer leaves.")
    }

    static var neverOption: String {
        localized("neverOption",
            zh: "永不", ko: "안 함", ja: "なし", fr: "Jamais",
            en: "Never")
    }

    static var smartSuppressionDesc: String {
        localized("smartSuppressionDesc",
            zh: "当 Agent 终端获得焦点时不自动展开", ko: "에이전트 터미널이 포커스되면 자동 확장 안 함",
            ja: "エージェント端末がフォーカスされているときは自動展開しない",
            fr: "Ne pas ouvrir automatiquement quand le terminal de l'agent est actif",
            en: "Don't auto-expand when the agent terminal is focused")
    }

    static var completedDisplayDesc: String {
        localized("completedDisplayDesc",
            zh: "已完成会话保持可见的时长", ko: "완료된 세션이 표시되는 시간",
            ja: "完了したセッションが表示され続ける時間",
            fr: "Durée d'affichage des sessions terminées",
            en: "How long completed sessions remain visible")
    }

    static var launchAtLoginDesc: String {
        localized("launchAtLoginDesc",
            zh: "登录 macOS 时自动启动 X Island", ko: "macOS 로그인 시 자동 시작",
            ja: "macOS ログイン時に自動起動",
            fr: "Lancer automatiquement au démarrage de macOS",
            en: "Start X Island automatically when you log in to macOS")
    }

    static var showOnAllSpacesDesc: String {
        localized("showOnAllSpacesDesc",
            zh: "在所有桌面空间（Mission Control）中显示面板", ko: "모든 데스크톱 공간에 패널 표시",
            ja: "すべてのスペース（ミッションコントロール）でパネルを表示",
            fr: "Afficher le panneau sur tous les espaces Mission Control",
            en: "Show the panel on all desktop spaces (Mission Control)")
    }

    static var hideInFullscreenDesc: String {
        localized("hideInFullscreenDesc",
            zh: "全屏应用运行时隐藏面板", ko: "전체 화면 앱 실행 중 패널 숨기기",
            ja: "フルスクリーンアプリ実行中にパネルを非表示",
            fr: "Masquer le panneau en mode plein écran",
            en: "Hide the panel when a full-screen app is running")
    }

    static var autoHideIdleDesc: String {
        localized("autoHideIdleDesc",
            zh: "没有活跃会话时自动隐藏面板，有新会话时恢复显示", ko: "활성 세션이 없을 때 패널 자동 숨기기",
            ja: "活跃セッションがないときパネルを自動非表示にし、新しいセッションで再表示",
            fr: "Masquer automatiquement le panneau quand il n'y a aucune session active",
            en: "Auto-hide the panel when there are no active sessions; it reappears when a new session starts")
    }

    static var panelWidthDesc: String {
        localized("panelWidthDesc",
            zh: "展开面板的宽度（像素），拖动滑块无极调节", ko: "展开된 패널의 너비 (픽셀)",
            ja: "展開パネルの幅（ピクセル）、スライダーで調整",
            fr: "Largeur du panneau déplié (pixels), ajustable avec le curseur",
            en: "Width of the expanded panel in pixels, adjustable with the slider")
    }

    static var islandWidthDesc: String {
        localized("islandWidthDesc",
            zh: "收起状态下灵动岛的宽度（像素），拖动滑块无极调节",
            ko: "접힌 상태의 아일랜드 너비 (픽셀)",
            ja: "折りたたみ時のアイランド幅（ピクセル）、スライダーで調整",
            fr: "Largeur de l'île en mode réduit (pixels), ajustable avec le curseur",
            en: "Width of the island when collapsed in pixels, adjustable with the slider")
    }

    static var islandHeightDesc: String {
        localized("islandHeightDesc",
            zh: "收起状态下灵动岛的高度（像素），拖动滑块无极调节",
            ko: "접힌 상태의 아일랜드 높이 (픽셀)",
            ja: "折りたたみ時のアイランド高さ（ピクセル）、スライダーで調整",
            fr: "Hauteur de l'île en mode réduit (pixels), ajustable avec le curseur",
            en: "Height of the island when collapsed in pixels, adjustable with the slider")
    }

    static var panelMaxHeightDesc: String {
        localized("panelMaxHeightDesc",
            zh: "展开面板的最大高度（像素），内容超出时可滚动", ko: "펼친 패널의 최대 높이(픽셀)",
            ja: "展開パネルの最大高さ（ピクセル）、内容が多い場合はスクロール",
            fr: "Hauteur maximale du panneau déplié (pixels), défilement si le contenu dépasse",
            en: "Maximum height of the expanded panel in pixels; content scrolls when it exceeds this")
    }

    static var compactBadgesDesc: String {
        localized("compactBadgesDesc",
            zh: "在展开视图中使用紧凑的徽章样式，节省空间", ko: "展开된 뷰에서 компак트한 배지 스타일 사용",
            ja: "展開ビューでコンパクトなバッジスタイルを使用し、スペースを節約",
            fr: "Utiliser des badges compacts dans la vue dépliée pour économiser de l'espace",
            en: "Use compact badge style in the expanded view to save space")
    }

    static var showTimestampsDesc: String {
        localized("showTimestampsDesc",
            zh: "在会话卡片上显示时间戳", ko: "세션 카드에 타임스탬프 표시",
            ja: "セッションカードにタイムスタンプを表示",
            fr: "Afficher les horodatages sur les cartes de session",
            en: "Show timestamps on session cards")
    }

    static var reduceMotionDesc: String {
        localized("reduceMotionDesc",
            zh: "减少动画效果，适合对动态敏感的用户", ko: "애니메이션 효과 줄이기",
            ja: "アニメーション効果を減らす",
            fr: "Réduire les animations pour les sensibles au mouvement",
            en: "Reduce animation effects, useful for motion-sensitive users")
    }

    static var hoverToExpandPanelDesc: String {
        localized("hoverToExpandPanelDesc",
            zh: "鼠标悬停在药丸上时自动展开面板，无需点击", ko: "알약에 마우스를 올리면 자동으로 패널 확장",
            ja: "薬丸にマウスを乗せるとパネルが自動展開",
            fr: "Déplier le panneau automatiquement en survolant le comprimé",
            en: "Automatically expand the panel when hovering over the pill, no click needed")
    }

    static var scrollDownToExpandDesc: String {
        localized("scrollDownToExpandDesc",
            zh: "仅在灵动岛收起时响应双指下滑，用来直接展开面板而不影响已展开内容的滚动。",
            ko: "아일랜드가 접힌 상태일 때만 두 손가락 아래 스크롤로 패널을 펼치며, 펼쳐진 패널 내부 스크롤과 충돌하지 않습니다.",
            ja: "島が折りたたまれているときだけ、二本指の下スクロールでパネルを展開します。展開済みパネル内のスクロールとは競合しません。",
            fr: "N'agit que lorsque l'île est repliée : un défilement vers le bas à deux doigts ouvre le panneau sans gêner le défilement horizontal ou interne.",
            en: "Only responds while the island is collapsed, so a two-finger downward scroll expands the panel without conflicting with scrolling inside the expanded view.")
    }

    static var animationIntensityDesc: String {
        localized("animationIntensityDesc",
            zh: "调整展开与收起过渡的动效力度；开启“减少动画”后会自动使用最低档。",
            ko: "펼치기와 접기 전환의 움직임 강도를 조절합니다. 「모션 줄이기」를 켜면 자동으로 가장 낮은 강도를 사용합니다.",
            ja: "展開・折りたたみ時の動きの強さを調整します。「モーションを減らす」を有効にすると自動で最小になります。",
            fr: "Ajuste l'intensité des transitions d'ouverture et de fermeture ; « Réduire les animations » force automatiquement le niveau le plus faible.",
            en: "Adjust how strong the expand and collapse transitions feel. Turning on Reduce motion automatically uses the lowest intensity.")
    }

    static var jellyIntensityDesc: String {
        localized("jellyIntensityDesc",
            zh: "调整鼠标从下方进入灵动岛时的果冻弹跳强度，参数与 XNook 保持一致。",
            ko: "마우스가 아래에서 아일랜드로 들어올 때의 젤리 탄성 강도를 조절하며, XNook과 같은 파라미터를 사용합니다.",
            ja: "下から島に入るときのゼリー風バウンスの強さを調整します。パラメータは XNook と揃えています。",
            fr: "Ajuste l'intensité du rebond gélatineux quand le pointeur entre par le bas ; les paramètres sont alignés sur XNook.",
            en: "Adjust the jelly-style bounce when the pointer enters from below. The tuning matches XNook.")
    }

    static var showCollapsedAgentIconDesc: String {
        localized("showCollapsedAgentIconDesc",
            zh: "收起状态下显示活跃会话的 Agent 图标；关闭后仅保留其他状态模块",
            ko: "접힌 상태에서 활성 세션의 에이전트 아이콘을 표시합니다. 끄면 다른 상태 모듈만 남습니다.",
            ja: "折りたたみ時にアクティブセッションのエージェントアイコンを表示します。オフにすると他の状態モジュールだけ残ります。",
            fr: "Affiche les icônes d'agent quand l'île est repliée ; désactivez pour ne garder que les autres modules d'état.",
            en: "Show active-session agent icons while the island is collapsed; turn this off to keep only the other status modules.")
    }

    static func collapsedRecentTaskLimitDesc(_ count: Int) -> String {
        localized("collapsedRecentTaskLimitDesc",
            zh: "收起时最多显示或轮换 \(count) 个任务图标，待处理请求优先，其余按最近活动排序。展开列表仍显示全部任务。",
            ko: "접힌 상태에서 최대 \(count)개의 작업 아이콘을 표시하거나 순환합니다. 대기 중인 요청을 우선하고 나머지는 최근 활동 순으로 정렬합니다. 펼친 목록에는 모든 작업이 표시됩니다.",
            ja: "折りたたみ時は最大 \(count) 件のタスクアイコンを表示または切り替えます。対応待ちのリクエストを優先し、残りは最近のアクティビティ順に並べます。展開したリストにはすべてのタスクが表示されます。",
            fr: "Affiche ou fait défiler jusqu'à \(count) icônes de tâches dans l'état replié. Les demandes en attente sont prioritaires ; les autres tâches sont triées par activité récente. La liste dépliée affiche toujours toutes les tâches.",
            en: "Show or rotate through up to \(count) task icons while collapsed. Pending requests come first, followed by the most recently active tasks. The expanded list still shows all tasks.")
    }

    static var showCollapsedSessionCountDesc: String {
        localized("showCollapsedSessionCountDesc",
            zh: "在收起状态显示当前会话数量，方便快速判断是否仍有任务在运行",
            ko: "접힌 상태에서 현재 세션 수를 표시해 아직 진행 중인 작업이 있는지 빠르게 확인합니다.",
            ja: "折りたたみ時に現在のセッション数を表示し、まだ動いている作業があるかをすばやく確認できます。",
            fr: "Affiche le nombre de sessions dans l'état replié pour voir rapidement s'il reste du travail en cours.",
            en: "Show the current session count while collapsed so you can quickly see whether work is still active.")
    }

    static var showCollapsedQuotaDesc: String {
        localized("showCollapsedQuotaDesc",
            zh: "在收起状态显示首个可用的额度摘要，例如 Claude、Codex 或 Kimi 的剩余额度",
            ko: "접힌 상태에서 Claude, Codex, Kimi 같은 첫 번째 사용 가능한 사용량 요약을 표시합니다.",
            ja: "折りたたみ時に Claude、Codex、Kimi など最初に利用可能なクォータ概要を表示します。",
            fr: "Affiche dans l'état replié le premier résumé de quota disponible, par exemple Claude, Codex ou Kimi.",
            en: "Show the first available quota summary while collapsed, such as remaining Claude, Codex, or Kimi usage.")
    }

    static var showActivityTickerDesc: String {
        localized("showActivityTickerDesc",
            zh: "收起状态下滚动显示当前工具、最近一次工具结果或会话状态文本",
            ko: "접힌 상태에서 현재 도구, 최근 도구 결과, 또는 세션 상태 텍스트를 스크롤해 표시합니다.",
            ja: "折りたたみ時に現在のツール、直近のツール結果、またはセッション状態テキストをスクロール表示します。",
            fr: "Fait défiler l'outil en cours, le dernier résultat d'outil, ou le texte d'état de la session quand l'île est repliée.",
            en: "Scroll the current tool, most recent tool result, or session status text while the island is collapsed.")
    }

    static var activityTickerSpeedDesc: String {
        localized("activityTickerSpeedDesc",
            zh: "调整收起状态活动跑马灯的滚动速度",
            ko: "접힌 상태 활동 티커의 스크롤 속도를 조절합니다.",
            ja: "折りたたみ時のアクティビティティッカーのスクロール速度を調整します。",
            fr: "Ajuste la vitesse de défilement du ticker d'activité en mode replié.",
            en: "Adjust how fast the collapsed activity ticker scrolls.")
    }

    static var tickerContentModeDesc: String {
        localized("tickerContentModeDesc",
            zh: "选择收起状态跑马灯显示活动状态、项目名，或在两者之间自动轮换。",
            ko: "접힌 상태 티커에 활동 상태, 프로젝트 이름, 또는 두 내용을 자동 순환해 표시합니다.",
            ja: "折りたたみ時のティッカーにアクティビティ、プロジェクト名、またはその自動切替を表示します。",
            fr: "Choisissez d'afficher l'activité, le nom du projet, ou une rotation automatique entre les deux lorsque l'île est repliée.",
            en: "Choose whether the collapsed ticker shows activity, the project name, or rotates between the two automatically.")
    }

    static var sectionIslandSwitching: String {
        localized("sectionIslandSwitching",
            zh: "灵动岛切换", ko: "아일랜드 전환", ja: "アイランド切替", fr: "Basculement d'îles",
            en: "Island switching")
    }

    static var sectionCompanionIsland: String {
        localized("sectionCompanionIsland",
            zh: "对方灵动岛", ko: "상대 아일랜드", ja: "相手側の島", fr: "Île compagnon",
            en: "Companion island")
    }

    static var enableSwipeSwitchDesc: String {
        localized("enableSwipeSwitchDesc",
            zh: "在收起的岛上双指横滑，预览并排连接的两款岛；松手切换，短滑回弹。对方未运行或暂不能预览时，松手后再显示。",
            ko: "접힌 아일랜드를 두 손가락으로 옆으로 밀면 다른 아일랜드가 나란히 보입니다. 손을 떼면 전환되고, 짧게 밀면 돌아옵니다. 미리 보기를 사용할 수 없으면 손을 뗀 뒤 다른 앱을 엽니다.",
            ja: "折りたたまれた島を二本指で横に動かすと、隣の島をプレビューできます。指を離すと切り替わり、短い移動なら元に戻ります。プレビューできない場合は、指を離した後に相手のアプリを開きます。",
            fr: "Faites glisser l’île réduite à deux doigts pour voir l’autre île à côté. Relâchez pour basculer ; un geste court revient au départ. Si l’aperçu est indisponible, l’autre app s’ouvre au relâchement.",
            en: "Swipe with two fingers on the collapsed island to reveal the other island alongside it. Release to switch, or release a short swipe to return. If a preview is unavailable, the other app opens after release.")
    }

    static var switchSensitivityDesc: String {
        localized("switchSensitivityDesc",
            zh: "调整横滑切换所需的水平位移与方向判定强度",
            ko: "전환을 트리거하기 위해 필요한 수평 이동량과 방향 판정 강도를 조정합니다.",
            ja: "切替に必要な横方向の移動量と方向判定の厳しさを調整します。",
            fr: "Ajuste la distance horizontale et la fermeté nécessaires pour déclencher un basculement.",
            en: "Adjust how much horizontal movement is required before a swipe switch is triggered.")
    }

    static var startupDisplayDesc: String {
        localized("startupDisplayDesc",
            zh: "控制冷启动后默认显示哪个灵动岛；“上次使用”会记住最近一次显示的应用",
            ko: "콜드 런치 후 기본으로 표시할 아일랜드를 선택합니다. “마지막 사용”은 최근 표시한 앱을 기억합니다.",
            ja: "コールド起動後にどの島を表示するかを選びます。「前回使用」は直近で表示したアプリを覚えます。",
            fr: "Choisissez quelle île afficher après un lancement à froid. « Dernière utilisée » mémorise la dernière app affichée.",
            en: "Choose which island appears after a cold launch. “Last used” remembers the app that was shown most recently.")
    }

    static var counterpartInstalledDesc: String {
        localized("counterpartInstalledDesc",
            zh: "检查另一款灵动岛应用是否已安装在当前 Mac 上",
            ko: "다른 아일랜드 앱이 이 Mac에 설치되어 있는지 확인합니다.",
            ja: "もう一方の島アプリがこの Mac にインストールされているか確認します。",
            fr: "Vérifie si l'autre app île est installée sur ce Mac.",
            en: "Check whether the other island app is installed on this Mac.")
    }

    static var counterpartProtocolDesc: String {
        localized("counterpartProtocolDesc",
            zh: "检查切换所依赖的 URL Scheme 是否仍由另一款灵动岛正确处理",
            ko: "전환에 사용하는 URL Scheme 가 다른 아일랜드 앱으로 제대로 연결되어 있는지 확인합니다.",
            ja: "切替に使う URL Scheme がもう一方の島アプリに正しく関連付けられているか確認します。",
            fr: "Vérifie que l'URL scheme utilisé pour le basculement est toujours géré par l'autre app île.",
            en: "Check whether the URL scheme used for switching is still handled by the other island app.")
    }

    static var testSwitchDesc: String {
        localized("testSwitchDesc",
            zh: "立即请求切换到另一款灵动岛，用来验证联动配置与显示接管是否正常",
            ko: "다른 아일랜드 앱으로 즉시 전환하여 연동 설정과 표시 인계가 제대로 동작하는지 확인합니다.",
            ja: "すぐにもう一方の島へ切り替え、連携設定と表示引き継ぎが正しく動くか確認します。",
            fr: "Bascule immédiatement vers l'autre app île pour vérifier l'intégration et la reprise d'affichage.",
            en: "Immediately switch to the other island app to verify the integration settings and takeover flow.")
    }

    // MARK: - About pane sections

    static var sectionApplication: String {
        localized("sectionApplication",
            zh: "应用程序", ko: "애플리케이션", ja: "アプリケーション", fr: "Application",
            en: "Application")
    }

    static var sectionUpdates: String {
        localized("sectionUpdates",
            zh: "更新", ko: "업데이트", ja: "アップデート", fr: "Mises à jour",
            en: "Updates")
    }

    // MARK: - Misc UI

    static var noActivity: String {
        localized("noActivity",
            zh: "暂无活动", ko: "활동 없음", ja: "アクティビティなし", fr: "Aucune activité",
            en: "No activity yet")
    }

    // MARK: - Agent Flow

    static var agentFlow: String {
        localized("agentFlow",
            zh: "Agent Flow", ko: "Agent Flow", ja: "Agent Flow", fr: "Agent Flow",
            en: "Agent Flow")
    }

    static var agentFlowEmpty: String {
        localized("agentFlowEmpty",
            zh: "当前没有待处理阻塞", ko: "대기 중인 차단 없음", ja: "保留中のブロックなし", fr: "Aucun bloc en attente",
            en: "No pending blockers")
    }

    static var agentFlowGoHandle: String {
        localized("agentFlowGoHandle",
            zh: "前往处理", ko: "처리하기", ja: "対応する", fr: "Traiter",
            en: "Handle")
    }

    static var agentFlowBlockedUnit: String {
        localized("agentFlowBlockedUnit",
            zh: "阻塞", ko: "차단", ja: "ブロック", fr: "bloqués",
            en: "blocked")
    }

    static var agentFlowActiveUnit: String {
        localized("agentFlowActiveUnit",
            zh: "活跃", ko: "활성", ja: "アクティブ", fr: "actifs",
            en: "active")
    }

    /// 专用状态（permission / question / planReview）下进入 Agent Flow 总览的入口按钮文案。
    /// 紧凑表述，适配灵动岛顶部工具栏的有限横向空间。
    static var agentFlowViewEntry: String {
        localized("agentFlowViewEntry",
            zh: "查看 Agent Flow", ko: "Agent Flow 보기", ja: "Agent Flow を表示", fr: "Voir Agent Flow",
            en: "View Agent Flow")
    }

    static var agentFlowWaitingHumanInput: String {
        localized("agentFlowWaitingHumanInput",
            zh: "等待人工输入", ko: "사용자 입력 대기", ja: "入力待ち", fr: "Saisie requise",
            en: "Needs input")
    }

    static var agentFlowWaitingPermission: String {
        localized("agentFlowWaitingPermission",
            zh: "等待权限", ko: "권한 대기", ja: "権限待ち", fr: "Autorisation requise",
            en: "Needs approval")
    }

    static var agentFlowToolFailure: String {
        localized("agentFlowToolFailure",
            zh: "工具失败", ko: "도구 실패", ja: "ツール失敗", fr: "Échec outil",
            en: "Tool failed")
    }

    static var agentFlowNoBlocker: String {
        localized("agentFlowNoBlocker",
            zh: "无阻塞", ko: "차단 없음", ja: "ブロックなし", fr: "Aucun blocage",
            en: "No blocker")
    }

    static var agentFlowUngroupedSessions: String {
        localized("agentFlowUngroupedSessions",
            zh: "未分组会话", ko: "그룹 없는 세션", ja: "未グループのセッション", fr: "Sessions non groupées",
            en: "Ungrouped sessions")
    }

    static var agentFlowWaitingAnswer: String {
        localized("agentFlowWaitingAnswer",
            zh: "等待回答", ko: "답변 대기", ja: "回答待ち", fr: "Réponse attendue",
            en: "Waiting for answer")
    }

    static var agentFlowWaitingPlanReview: String {
        localized("agentFlowWaitingPlanReview",
            zh: "等待计划审核", ko: "계획 검토 대기", ja: "計画レビュー待ち", fr: "Revue du plan attendue",
            en: "Waiting for plan review")
    }

    static var agentFlowWaitingPermissionApproval: String {
        localized("agentFlowWaitingPermissionApproval",
            zh: "等待权限批准", ko: "권한 승인 대기", ja: "権限承認待ち", fr: "Autorisation attendue",
            en: "Waiting for approval")
    }

    static func agentFlowWaitingAnswerReason(_ text: String?) -> String {
        let preview = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !preview.isEmpty else { return agentFlowWaitingAnswer }
        return agentFlowReason(
            detail: preview,
            zhPrefix: "等待回答：",
            koPrefix: "답변 대기: ",
            jaPrefix: "回答待ち: ",
            frPrefix: "Réponse attendue : ",
            enPrefix: "Waiting for answer: "
        )
    }

    static func agentFlowWaitingApprovalReason(_ tool: String?) -> String {
        let name = tool?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else { return agentFlowWaitingPermissionApproval }
        return agentFlowReason(
            detail: name,
            zhPrefix: "等待批准：",
            koPrefix: "승인 대기: ",
            jaPrefix: "承認待ち: ",
            frPrefix: "Autorisation attendue : ",
            enPrefix: "Waiting for approval: "
        )
    }

    static func agentFlowToolFailureReason(_ text: String) -> String {
        let detail = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty else { return agentFlowToolFailure }
        return agentFlowReason(
            detail: detail,
            zhPrefix: "工具失败：",
            koPrefix: "도구 실패: ",
            jaPrefix: "ツール失敗: ",
            frPrefix: "Échec outil : ",
            enPrefix: "Tool failed: "
        )
    }

    private static func agentFlowReason(
        detail: String,
        zhPrefix: String,
        koPrefix: String,
        jaPrefix: String,
        frPrefix: String,
        enPrefix: String
    ) -> String {
        let truncated = detail.count > 60 ? String(detail.prefix(60)) + "…" : detail
        let prefix = localized("agentFlowReasonPrefix",
            zh: zhPrefix, ko: koPrefix, ja: jaPrefix, fr: frPrefix,
            en: enPrefix)
        return prefix + truncated
    }

    static func toolRunning(_ tool: String) -> String {
        switch effectiveLanguage {
        case "zh": return "正在运行 \(tool)..."
        case "ko": return "\(tool) 실행 중..."
        case "ja": return "\(tool) 実行中..."
        case "fr": return "Exécution de \(tool)..."
        default: return "Running \(tool)..."
        }
    }

    static var youPrefix: String {
        localized("youPrefix",
            zh: "你", ko: "당신", ja: "あなた", fr: "Vous",
            en: "You")
    }

    // MARK: - Session Grouping

    static var groupNone: String {
        localized("groupNone",
            zh: "不分组", ko: "그룹 없음", ja: "グループなし", fr: "Aucun groupement",
            en: "None")
    }

    static var groupAgentType: String {
        localized("groupAgentType",
            zh: "按代理类型", ko: "에이전트 유형별", ja: "エージェント種別別", fr: "Par type d'agent",
            en: "Agent Type")
    }

    static var groupWorkspace: String {
        localized("groupWorkspace",
            zh: "按工作区", ko: "작업 공간별", ja: "ワークスペース別", fr: "Par espace de travail",
            en: "Workspace")
    }

    static var groupStatus: String {
        localized("groupStatus",
            zh: "按状态", ko: "상태별", ja: "状態別", fr: "Par statut",
            en: "Status")
    }

    static var groupDate: String {
        localized("groupDate",
            zh: "按日期", ko: "날짜별", ja: "日付別", fr: "Par date",
            en: "Date")
    }

    static var dateGroupToday: String {
        localized("dateGroupToday",
            zh: "今天", ko: "오늘", ja: "今日", fr: "Aujourd'hui",
            en: "Today")
    }

    static var dateGroupYesterday: String {
        localized("dateGroupYesterday",
            zh: "昨天", ko: "어제", ja: "昨日", fr: "Hier",
            en: "Yesterday")
    }

    static var dateGroupThisWeek: String {
        localized("dateGroupThisWeek",
            zh: "本周", ko: "이번 주", ja: "今週", fr: "Cette semaine",
            en: "This Week")
    }

    static var dateGroupOlder: String {
        localized("dateGroupOlder",
            zh: "更早", ko: "이전", ja: "それ以前", fr: "Plus ancien",
            en: "Older")
    }

    // MARK: - Export

    static var exportSession: String {
        localized("exportSession",
            zh: "导出会话", ko: "세션 내보내기", ja: "セッション書き出し", fr: "Exporter la session",
            en: "Export Session")
    }

    static var exportFormat: String {
        localized("exportFormat",
            zh: "导出格式", ko: "내보내기 형식", ja: "書き出し形式", fr: "Format d'export",
            en: "Export Format")
    }

    static var batchExport: String {
        localized("batchExport",
            zh: "批量导出", ko: "일괄 내보내기", ja: "一括書き出し", fr: "Export groupé",
            en: "Batch Export")
    }

    static var searchSessions: String {
        localized("searchSessions",
            zh: "搜索会话...", ko: "세션 검색...", ja: "セッション検索...", fr: "Rechercher des sessions...",
            en: "Search sessions...")
    }

    // MARK: - Filter chips

    static var filterAll: String {
        localized("filterAll",
            zh: "全部", ko: "전체", ja: "すべて", fr: "Tout",
            en: "All")
    }

    // MARK: - Status display names

    static var statusActive: String {
        localized("statusActive",
            zh: "活跃", ko: "활성", ja: "アクティブ", fr: "Actif",
            en: "Active")
    }

    static var statusIdle: String {
        localized("statusIdle",
            zh: "空闲", ko: "대기", ja: "アイドル", fr: "Inactif",
            en: "Idle")
    }

    static var statusObservationUnavailable: String {
        localized("statusObservationUnavailable",
            zh: "状态未知", ko: "상태 알 수 없음", ja: "状態不明", fr: "État inconnu",
            en: "State unknown")
    }

    static var observationInterrupted: String {
        localized("observationInterrupted",
            zh: "观察中断", ko: "관찰 중단", ja: "観測中断", fr: "Observation interrompue",
            en: "Observation interrupted")
    }

    static var statusThinking: String {
        localized("statusThinking",
            zh: "思考中", ko: "생각 중", ja: "思考中", fr: "Réflexion",
            en: "Thinking")
    }

    static var statusWaitingPermission: String {
        localized("statusWaitingPermission",
            zh: "等待权限", ko: "권한 대기", ja: "権限待ち", fr: "Attente d'autorisation",
            en: "Waiting Permission")
    }

    static var statusWaitingAnswer: String {
        localized("statusWaitingAnswer",
            zh: "等待回答", ko: "답변 대기", ja: "回答待ち", fr: "Attente de réponse",
            en: "Waiting Answer")
    }

    static var statusWaitingPlanReview: String {
        localized("statusWaitingPlanReview",
            zh: "等待计划审查", ko: "계획 검토 대기", ja: "計画レビュー待ち", fr: "Révision en attente",
            en: "Waiting Plan Review")
    }

    static var statusCompleted: String {
        localized("statusCompleted",
            zh: "已完成", ko: "완료", ja: "完了", fr: "Terminé",
            en: "Completed")
    }

    static var statusError: String {
        localized("statusError",
            zh: "错误", ko: "오류", ja: "エラー", fr: "Erreur",
            en: "Error")
    }

    static var statusCompacting: String {
        localized("statusCompacting",
            zh: "压缩中", ko: "압축 중", ja: "圧縮中", fr: "Compactage",
            en: "Compacting")
    }

    // MARK: - Statistics

    static var paneStatistics: String {
        localized("paneStatistics",
            zh: "统计", ko: "통계", ja: "統計", fr: "Statistiques",
            en: "Statistics")
    }

    static var sectionStatistics: String {
        localized("sectionStatistics",
            zh: "统计分析", ko: "통계 분석", ja: "統計分析", fr: "Analyse statistique",
            en: "Statistics")
    }

    static var timeRangeWeek: String {
        localized("timeRangeWeek",
            zh: "本周", ko: "이번 주", ja: "今週", fr: "Cette semaine",
            en: "Week")
    }

    static var timeRangeMonth: String {
        localized("timeRangeMonth",
            zh: "本月", ko: "이번 달", ja: "今月", fr: "Ce mois",
            en: "Month")
    }

    static var timeRangeAll: String {
        localized("timeRangeAll",
            zh: "全部", ko: "전체", ja: "すべて", fr: "Tout",
            en: "All")
    }

    static var statTotalSessions: String {
        localized("statTotalSessions",
            zh: "总会话数", ko: "총 세션", ja: "総セッション数", fr: "Total sessions",
            en: "Sessions")
    }

    static var statTotalDuration: String {
        localized("statTotalDuration",
            zh: "总时长", ko: "총 시간", ja: "合計時間", fr: "Durée totale",
            en: "Duration")
    }

    static var statTotalCost: String {
        localized("statTotalCost",
            zh: "总费用", ko: "총 비용", ja: "合計コスト", fr: "Coût total",
            en: "Cost")
    }

    static var statTotalTokens: String {
        localized("statTotalTokens",
            zh: "总 Token", ko: "총 토큰", ja: "合計トークン", fr: "Tokens totaux",
            en: "Tokens")
    }

    static var statDailyUsage: String {
        localized("statDailyUsage",
            zh: "每日使用量", ko: "일별 사용량", ja: "日別使用量", fr: "Utilisation quotidienne",
            en: "Daily Usage")
    }

    static var statAgentDistribution: String {
        localized("statAgentDistribution",
            zh: "代理分布", ko: "에이전트 분포", ja: "エージェント分布", fr: "Répartition par agent",
            en: "Agent Distribution")
    }

    static var statTopTools: String {
        localized("statTopTools",
            zh: "常用工具 (Top 10)", ko: "자주 사용하는 도구 (Top 10)", ja: "よく使うツール (Top 10)", fr: "Outils les plus utilisés (Top 10)",
            en: "Top Tools")
    }

    static var statTokenTrend: String {
        localized("statTokenTrend",
            zh: "Token 趋势", ko: "토큰 추세", ja: "トークントレンド", fr: "Tendance des tokens",
            en: "Token Trend")
    }

    // MARK: - Keyboard Shortcuts

    static var shortcutExport: String {
        localized("shortcutExport",
            zh: "导出会话", ko: "세션 내보내기", ja: "セッション書き出し", fr: "Exporter la session",
            en: "Export Session")
    }

    static var shortcutSearch: String {
        localized("shortcutSearch",
            zh: "搜索会话", ko: "세션 검색", ja: "セッション検索", fr: "Rechercher",
            en: "Search Sessions")
    }

    static var shortcutPrevious: String {
        localized("shortcutPrevious",
            zh: "上一个会话", ko: "이전 세션", ja: "前のセッション", fr: "Session précédente",
            en: "Previous Session")
    }

    static var shortcutNext: String {
        localized("shortcutNext",
            zh: "下一个会话", ko: "다음 세션", ja: "次のセッション", fr: "Session suivante",
            en: "Next Session")
    }

    static var shortcutToggleTheme: String {
        localized("shortcutToggleTheme",
            zh: "切换主题", ko: "테마 전환", ja: "テーマ切替", fr: "Changer de thème",
            en: "Toggle Theme")
    }

    // MARK: - Approval Context Map

    static var approvalGraph: String {
        localized("approvalGraph",
            zh: "任务图", ko: "작업 그래프", ja: "タスクグラフ", fr: "Graphe des tâches",
            en: "Task graph")
    }

    static var approvalGraphMCPConfiguration: String {
        localized("approvalGraphMCPConfiguration",
            zh: "审批任务图 MCP", ko: "승인 작업 그래프 MCP", ja: "承認タスクグラフ MCP",
            fr: "MCP du graphe d’approbation", en: "Approval graph MCP")
    }

    static var approvalGraphMCPConfigurationDescription: String {
        localized("approvalGraphMCPConfigurationDescription",
            zh: "为已安装且兼容的客户端添加本地 MCP。配置前会显示目标客户端、完整命令和权限范围；写入后仍需在客户端确认信任。",
            ko: "설치된 호환 클라이언트에 로컬 MCP를 추가합니다. 구성 전에 대상, 전체 명령 및 권한 범위를 표시하며 클라이언트에서도 신뢰를 확인해야 합니다.",
            ja: "インストール済みの対応クライアントにローカル MCP を追加します。設定前に対象、完全なコマンド、権限範囲を表示し、クライアント側でも信頼の確認が必要です。",
            fr: "Ajoute un MCP local aux clients compatibles installés. Les cibles, la commande complète et les limites sont affichées avant l’écriture; la confiance reste à confirmer dans le client.",
            en: "Adds a local MCP server to installed compatible clients. The targets, full command and permission boundary are shown before writing; trust is still confirmed in each client.")
    }

    static var approvalGraphMCPConfigure: String {
        localized("approvalGraphMCPConfigure",
            zh: "配置…", ko: "구성…", ja: "設定…", fr: "Configurer…", en: "Configure…")
    }

    static func approvalGraphSummary(accepted: Int, pending: Int) -> String {
        String(format: localized("approvalGraphSummary",
            zh: "%d 已保留 · %d 待处理", ko: "%d 승인 · %d 대기",
            ja: "%d 承認済み · %d 保留", fr: "%d acceptés · %d en attente",
            en: "%d accepted · %d pending"), accepted, pending)
    }

    static var approvalGraphKeep: String {
        localized("approvalGraphKeep",
            zh: "保留", ko: "유지", ja: "保持", fr: "Conserver", en: "Keep")
    }

    static var approvalGraphDiscard: String {
        localized("approvalGraphDiscard",
            zh: "撤回", ko: "취소", ja: "取り下げ", fr: "Retirer", en: "Discard")
    }

    static var approvalGraphActionFailed: String {
        localized("approvalGraphActionFailed",
            zh: "任务图保存失败，未修改已保留内容", ko: "작업 그래프 저장 실패",
            ja: "タスクグラフを保存できませんでした", fr: "Échec de l’enregistrement du graphe",
            en: "Could not save the task graph")
    }

    static var approvalGraphStatusPending: String {
        localized("approvalGraphStatusPending", zh: "待处理", ko: "대기", ja: "保留", fr: "En attente", en: "Pending")
    }

    static var approvalGraphStatusActive: String {
        localized("approvalGraphStatusActive", zh: "进行中", ko: "진행 중", ja: "進行中", fr: "En cours", en: "Active")
    }

    static var approvalGraphStatusDone: String {
        localized("approvalGraphStatusDone", zh: "完成", ko: "완료", ja: "完了", fr: "Terminé", en: "Done")
    }

    static var approvalGraphStatusBlocked: String {
        localized("approvalGraphStatusBlocked", zh: "阻塞", ko: "차단됨", ja: "ブロック", fr: "Bloqué", en: "Blocked")
    }

    static var approvalGraphStatusCancelled: String {
        localized("approvalGraphStatusCancelled", zh: "取消", ko: "취소됨", ja: "キャンセル", fr: "Annulé", en: "Cancelled")
    }

    static var approvalContextMap: String {
        localized("approvalContextMap",
            zh: "上下文地图", ko: "컨텍스트 맵", ja: "コンテキストマップ", fr: "Carte de contexte",
            en: "Context map")
    }

    static var approvalContextMapTask: String {
        localized("approvalContextMapTask",
            zh: "任务", ko: "작업", ja: "タスク", fr: "Tâche",
            en: "Task")
    }

    static var approvalContextMapPlan: String {
        localized("approvalContextMapPlan",
            zh: "计划", ko: "계획", ja: "計画", fr: "Plan",
            en: "Plan")
    }

    static var approvalContextMapChanges: String {
        localized("approvalContextMapChanges",
            zh: "变更", ko: "변경", ja: "変更", fr: "Modifications",
            en: "Changes")
    }

    static var approvalContextMapPending: String {
        localized("approvalContextMapPending",
            zh: "待审批", ko: "승인 대기", ja: "承認待ち", fr: "En attente",
            en: "Awaiting review")
    }

    static var approvalContextMapNoChanges: String {
        localized("approvalContextMapNoChanges",
            zh: "暂无文件变更", ko: "파일 변경 없음", ja: "ファイル変更なし", fr: "Aucune modification",
            en: "No file changes")
    }

    static var approvalContextMapDescription: String {
        localized("approvalContextMapDescription",
            zh: "在权限审批和计划审阅卡片中显示任务、计划与文件变更的结构化速览，默认折叠为一行摘要。关闭后不再显示。",
            ko: "권한 승인 및 계획 검토 카드에 작업, 계획, 파일 변경의 구조화된 요약을 표시합니다. 기본적으로 한 줄로 접혀 있습니다. 끄면 표시하지 않습니다.",
            ja: "権限承認と計画レビューのカードに、タスク・計画・ファイル変更の構造化された概要を表示します。既定では1行に折りたたまれます。オフにすると表示しません。",
            fr: "Affiche un aperçu structuré de la tâche, du plan et des modifications de fichiers dans les cartes d’approbation. Replié sur une ligne par défaut. Désactiver pour masquer.",
            en: "Show a structured overview of the task, plan, and file changes in approval cards. Collapsed to one line by default. Turn off to hide it.")
    }

    static var approvalContextMapReasonScope: String {
        localized("approvalContextMapReasonScope",
            zh: "原因/范围：", ko: "이유/범위: ", ja: "理由/範囲: ", fr: "Raison/portée : ",
            en: "Reason/scope: ")
    }

    static var approvalContextMapFile: String {
        localized("approvalContextMapFile",
            zh: "文件", ko: "파일", ja: "ファイル", fr: "Fichier",
            en: "File")
    }

    static func approvalContextMapItemsCount(_ count: Int) -> String {
        String(format: localized("approvalContextMapItemsCount",
            zh: "%d 项", ko: "%d개", ja: "%d 件", fr: "%d éléments",
            en: "%d items"), count)
    }

    static func approvalContextMapFileCount(_ count: Int) -> String {
        String(format: localized("approvalContextMapFileCount",
            zh: "%d 个文件", ko: "파일 %d개", ja: "%d ファイル", fr: "%d fichiers",
            en: "%d files"), count)
    }

    static var approvalContextMapDeltaTitle: String {
        localized("approvalContextMapDeltaTitle",
            zh: "较上一轮", ko: "지난 회차 대비", ja: "前回との差分", fr: "Depuis le tour précédent",
            en: "Since last round")
    }

    static var annotationButton: String {
        localized("annotationButton",
            zh: "批注", ko: "주석", ja: "注釈", fr: "Annoter",
            en: "Annotate")
    }

    static var annotationQuestion: String {
        localized("annotationQuestion",
            zh: "提问", ko: "질문", ja: "質問", fr: "Question",
            en: "Question")
    }

    static var annotationCommand: String {
        localized("annotationCommand",
            zh: "命令", ko: "명령", ja: "コマンド", fr: "Commande",
            en: "Command")
    }

    static var annotationPlaceholder: String {
        localized("annotationPlaceholder",
            zh: "写下批注…", ko: "주석을 입력하세요…", ja: "注釈を入力…", fr: "Écrire une annotation…",
            en: "Write an annotation…")
    }

    static var annotationCopyAndJump: String {
        localized("annotationCopyAndJump",
            zh: "复制并跳转", ko: "복사 후 이동", ja: "コピーして移動", fr: "Copier et ouvrir",
            en: "Copy & jump")
    }

    static var annotationCopied: String {
        localized("annotationCopied",
            zh: "已复制，跳转后粘贴发送", ko: "복사됨. 이동 후 붙여넣어 전송하세요.", ja: "コピーしました。移動後に貼り付けて送信します。", fr: "Copié. Collez et envoyez après le saut.",
            en: "Copied. Paste and send after the jump.")
    }

    static var annotationCancel: String {
        localized("annotationCancel",
            zh: "取消", ko: "취소", ja: "キャンセル", fr: "Annuler",
            en: "Cancel")
    }

    static var annotationQuestionMessageFormat: String {
        localized("annotationQuestionMessageFormat",
            zh: "关于「%@」：%@", ko: "「%@」에 대한 질문: %@", ja: "「%@」についての質問: %@", fr: "Question sur « %@ » : %@",
            en: "Question about \"%@\": %@")
    }

    static var annotationCommandMessageFormat: String {
        localized("annotationCommandMessageFormat",
            zh: "请根据以下批注调整「%@」：%@", ko: "다음 주석에 따라 「%@」을(를) 조정하세요: %@", ja: "次の注釈に従って「%@」を調整してください: %@", fr: "Ajustez « %@ » selon cette note : %@",
            en: "Please adjust \"%@\" based on this note: %@")
    }

    static var approvalContextMapCreatedLabel: String {
        localized("approvalContextMapCreatedLabel",
            zh: "新建", ko: "새로 만듦", ja: "新規", fr: "Nouveau",
            en: "New")
    }

    static var approvalContextMapModifiedLabel: String {
        localized("approvalContextMapModifiedLabel",
            zh: "修改", ko: "수정", ja: "変更", fr: "Modifié",
            en: "Modified")
    }

    static var approvalContextMapDeletedLabel: String {
        localized("approvalContextMapDeletedLabel",
            zh: "删除", ko: "삭제", ja: "削除", fr: "Supprimé",
            en: "Deleted")
    }

    static func approvalContextMapCreated(_ count: Int) -> String {
        String(format: localized("approvalContextMapCreated",
            zh: "%d 新建", ko: "새 파일 %d", ja: "新規 %d", fr: "%d nouveau",
            en: "%d new"), count)
    }

    static func approvalContextMapModified(_ count: Int) -> String {
        String(format: localized("approvalContextMapModified",
            zh: "%d 修改", ko: "수정 %d", ja: "変更 %d", fr: "%d modifié",
            en: "%d modified"), count)
    }

    static func approvalContextMapDeleted(_ count: Int) -> String {
        String(format: localized("approvalContextMapDeleted",
            zh: "%d 删除", ko: "삭제 %d", ja: "削除 %d", fr: "%d supprimé",
            en: "%d deleted"), count)
    }

    static func approvalContextMapMore(_ count: Int) -> String {
        String(format: localized("approvalContextMapMore",
            zh: "还有 %d 个文件", ko: "파일 %d개 더", ja: "他 %d ファイル", fr: "%d fichiers de plus",
            en: "%d more files"), count)
    }
}


extension L10n {
    static func sessionJumpMessage(_ result: SessionJumpResult) -> String {
        switch result {
        case .conversationRequested, .companionRequested, .terminalFocused: return ""
        case .conversationFocused:
            return localized("jumpConversationFocused", zh: "已在客户端中定位并打开对应会话。", ko: "클라이언트에서 해당 대화를 찾아 열었습니다.", ja: "クライアント内で該当する会話を開きました。", fr: "Conversation localisée et ouverte dans le client.", en: "Located and opened the matching conversation in the client.")
        case .projectOpened:
            return localized("jumpProjectOpened", zh: "已切换到客户端并打开项目目录；该客户端不支持直达会话，请在聊天列表中选择。", ko: "클라이언트를 열고 프로젝트 폴더를 열었습니다. 이 클라이언트는 대화로 바로 이동할 수 없습니다.", ja: "クライアントを開きプロジェクトを表示しました。このクライアントは会話への直接移動に対応していません。", fr: "Client ouvert sur le dossier du projet ; la navigation directe vers la conversation n'est pas prise en charge.", en: "Client opened on the project folder; this client does not support jumping straight to a conversation.")
        case .applicationRaised:
            return localized("jumpApplicationRaised", zh: "已切换到对应客户端，但未能唯一定位会话行；没有点击其他会话。", ko: "해당 클라이언트로 전환했지만 대화 행을 고유하게 찾지 못했습니다. 다른 대화를 클릭하지 않았습니다.", ja: "クライアントへ切り替えましたが、会話行を一意に特定できませんでした。他の会話は選択していません。", fr: "Client activé, mais la ligne de conversation n'a pas pu être identifiée de façon unique ; aucune autre conversation n'a été sélectionnée.", en: "Switched to the client, but the conversation row could not be uniquely identified. No other session was selected.")
        case .missingIdentity:
            return localized("jumpMissingIdentity", zh: "缺少对应聊天或终端标签的定位标识，请从原客户端重新运行一次任务。", ko: "정확한 세션 식별자가 없습니다. 클라이언트에서 작업을 다시 실행하세요.", ja: "会話やタブの識別子がありません。元のクライアントでタスクを再実行してください。", fr: "Identifiant de conversation ou d’onglet manquant. Relancez une tâche dans le client.", en: "The conversation or terminal tab identifier is missing. Run a task again in the original client.")
        case .unavailable:
            return localized("jumpUnavailable", zh: "此客户端尚无可用的精确会话跳转，请在原客户端打开该聊天。", ko: "이 클라이언트의 정확한 대화 이동은 아직 지원되지 않습니다.", ja: "このクライアントでは正確な会話への移動がまだ利用できません。", fr: "La navigation précise n’est pas encore disponible pour ce client.", en: "Precise conversation navigation is not available for this client. Open the chat in the original client.")
        case .applicationUnavailable:
            return localized("jumpApplicationUnavailable", zh: "无法打开对应客户端，未切换到其他软件或窗口。", ko: "대상 클라이언트를 열 수 없습니다.", ja: "対象のクライアントを開けませんでした。", fr: "Impossible d’ouvrir le client demandé.", en: "The target client could not be opened. No other app or window was selected.")
        case .automationDenied:
            return localized("jumpAutomationDenied", zh: "请在系统设置的“隐私与安全性 → 自动化”中允许 X Island 控制对应终端。", ko: "시스템 설정의 개인정보 보호 및 보안 → 자동화에서 터미널 제어를 허용하세요.", ja: "システム設定のプライバシーとセキュリティ → オートメーションで対象ターミナルの制御を許可してください。", fr: "Autorisez le contrôle du terminal dans Réglages système → Confidentialité et sécurité → Automatisation.", en: "Allow X Island to control this terminal in System Settings → Privacy & Security → Automation.")
        case .accessibilityDenied:
            return localized("jumpAccessibilityDenied", zh: "请在系统设置的“隐私与安全性 → 辅助功能”中允许 X Island 控制对应客户端。", ko: "시스템 설정의 개인정보 보호 및 보안 → 손쉬운 사용에서 X Island의 클라이언트 제어를 허용하세요.", ja: "システム設定のプライバシーとセキュリティ → アクセシビリティで X Island にクライアントの制御を許可してください。", fr: "Autorisez X Island à contrôler ce client dans Réglages système → Confidentialité et sécurité → Accessibilité.", en: "Allow X Island to control this client in System Settings → Privacy & Security → Accessibility.")
        case .targetNotFound:
            return localized("jumpTargetNotFound", zh: "对应终端标签页已关闭，或无法唯一定位；未打开其他会话。", ko: "터미널 탭을 찾지 못했거나 일치 항목이 여러 개입니다.", ja: "対象のターミナルタブが閉じているか、一意に特定できませんでした。", fr: "L’onglet est fermé ou ne peut pas être identifié de façon unique.", en: "The terminal tab is closed or could not be uniquely identified. No other session was selected.")
        case .conversationAmbiguous:
            return localized("jumpConversationAmbiguous", zh: "界面里有多个同名会话条目，未点击任何一个；请在客户端中手动选择。", ko: "같은 이름의 대화 항목이 여러 개 있어 아무것도 클릭하지 않았습니다. 클라이언트에서 직접 선택하세요.", ja: "同名の会話項目が複数あるため、いずれもクリックしていません。クライアントで手動選択してください。", fr: "Plusieurs entrées de conversation portent le même nom ; aucune n'a été cliquée. Sélectionnez-la dans le client.", en: "Several conversation rows share that title, so none was clicked. Select the conversation manually in the client.")
        case .commandFailed:
            return localized("jumpCommandFailed", zh: "未能定位该终端会话，请确认标签页仍打开且客户端的远程控制可用。", ko: "터미널 세션을 찾지 못했습니다. 탭과 원격 제어를 확인하세요.", ja: "ターミナルセッションを移動できませんでした。タブとリモート制御を確認してください。", fr: "Session introuvable. Vérifiez l’onglet et le contrôle à distance du terminal.", en: "The terminal session could not be focused. Check that its tab is open and remote control is available.")
        }
        }
}
