import Foundation

extension AppLanguage {
    // Newline-delimited UTF-8 localization tables (one key list and one value block per language).
    static let strings: [String: [String: String]] = {
        let keys = rawKeys.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var result: [String: [String: String]] = [:]
        result.reserveCapacity(rawTables.count)
        for (code, block) in rawTables {
            let values = block.split(separator: "\n", omittingEmptySubsequences: false)
            var table: [String: String] = [:]
            table.reserveCapacity(keys.count + (code == "en" ? englishOnlyStrings.count : 0))
            for (key, value) in zip(keys, values) {
                table[key] = String(value)
            }
            if code == "en" {
                for (key, value) in englishOnlyStrings {
                    table[key] = value
                }
            }
            result[code] = table
        }
        return result
    }()

    // English-only technical/backend errors (AppLanguage.t falls back to "en" automatically).
    private static let englishOnlyStrings: [String: String] = [
        "direct.noInterface": "No active network connection",
        "devices.errorTitle": "Could not load devices",
        "update.checkFailedTitle": "Update check failed",
        "alert.openFailed": "Could not open {name}",
        "alert.launchAtLoginFailed": "Could not update Launch at Login",
        "alert.remoteUnlockFailed": "Could not update Remote Unlock",
        "alert.launchAtLoginSummary": "macOS could not update the login item for Link.",
        "alert.remoteUnlockSummary": "macOS could not update the Remote Unlock background service.",
        "alert.loginItemRequiresApproval": "Enable Link under Allow in the Background (or Background App Activity) in System Settings → General → Login Items & Extensions, then try again.",
        "ai.directFailed": "Direct network couldn’t start on this port.",
        "ai.updateFailed": "Couldn’t complete the update.",
    ]

    private static let rawKeys = """
    menu.local
    menu.connected
    menu.looking
    menu.noPeers
    menu.controlling
    menu.unavailable
    menu.open
    menu.checkUpdates
    menu.updateAvailable
    menu.quit
    menu.trayQuit
    status.connected
    status.ready
    status.setupNeeded
    status.offline
    perm.title
    perm.screenName
    perm.screenDesc
    perm.accessibilityName
    perm.accessibilityDesc
    perm.grant
    perm.granted
    share.title
    share.scanOrCopy
    share.copied
    share.copyLink
    direct.title
    direct.active
    direct.inactive
    direct.rotateHelp
    direct.portTooltip
    direct.portTitle
    direct.portApply
    direct.portHint
    direct.portInvalid
    devices.title
    devices.looking
    devices.emptyTitle
    devices.emptySub
    devices.controlling
    devices.online
    devices.offline
    devices.connect
    devices.connected
    devices.show
    footer.remoteUnlock
    footer.remoteUnlockHelp
    footer.launchAtLogin
    update.downloading
    update.verifying
    update.installing
    update.upToDateTitle
    update.upToDateBody
    update.ok
    update.availableTitle
    update.now
    update.later
    ai.copy
    ai.copied
    devices.wake
    devices.waking
    devices.wakeNoRelay
    devices.wakeFailed
    time.justNow
    time.minAgo
    time.hourAgo
    time.dayAgo
    direct.networksHelp
    direct.passwordSet
    direct.passwordNone
    direct.passwordTitle
    direct.passwordPlaceholder
    direct.passwordHint
    direct.passwordClear
    devices.connectFailed
    settings.basic
    settings.system
    settings.interfaces
    settings.type
    settings.ip
    settings.port
    settings.status
    settings.tab.basic
    settings.tab.system
    settings.tab.network
    """

    private static let rawTables: [(String, String)] = [
        ("en", """
        Link · Local
        Link · {count} connected
        Looking for desktops…
        No other desktops online
        {name} · Controlling this Mac
        {name} · Unavailable
        Show Window
        Check for Updates…
        Update Available (v{version})…
        Quit Link
        Quit
        {count} connected
        Ready
        Setup needed
        Offline
        macOS permissions needed
        Screen Recording
        View this Mac’s screen
        Accessibility
        Control mouse and keyboard
        Grant
        Granted
        Share This Mac
        Scan with your phone, or copy the link
        Copied
        Copy Link
        Start Service
        All interfaces active · choose an address to share
        Wi-Fi · EasyTier · NetBird
        Reset access token and sign out existing browsers
        Click to change port
        Direct Network Port
        Apply
        1024-65535 (excluding 7443 and 17581)
        Enter a port between 1024 and 65535 (not 7443 or 17581).
        My Devices
        Looking for your other devices…
        No other devices yet
        Open Link on another computer to connect in one click, or scan the QR code above from your phone.
        Controlling this Mac
        Online
        Offline
        Connect
        Connected
        Show
        Remote unlock
        Allow typing your password remotely on the macOS Lock Screen
        Launch at login
        Downloading v{version}… {pct}%
        Verifying update…
        Installing & restarting…
        You’re up to date
        Link {version} is currently the newest version available.
        OK
        Update Available (v{version})
        Update Now
        Later
        Copy for AI
        Copied · Paste to AI
        Wake
        Waking up…
        No LAN relay
        Wake failed
        just now
        {n}m ago
        {n}h ago
        {n}d ago
        Listening networks · click to enable or disable
        Password set
        Set password
        Direct access password
        New password
        Persistent password; token and password both work
        Clear password
        Could not connect to that device
        Network basics
        System features
        Network interfaces
        Type
        IP address
        Port
        Status
        Basics
        System
        Network
        """),
        ("zh-Hans", """
        Link · 仅本地
        Link · {count} 个连接
        正在查找设备…
        暂无其他在线设备
        {name} · 正在控制此 Mac
        {name} · 不可用
        显示窗口
        检查更新…
        发现新版本 (v{version})…
        退出 Link
        退出
        {count} 个连接
        就绪
        待授权
        离线
        需要 macOS 权限
        屏幕录制
        查看此 Mac 的屏幕画面
        辅助功能
        远程控制鼠标与键盘
        去授权
        已授权
        共享此 Mac
        用手机扫码，或复制链接
        已复制
        复制链接
        启动服务
        所有网络已就绪 · 选择要共享的地址
        支持 Wi-Fi、EasyTier 等网络
        重置访问口令并断开已连接的浏览器
        点击修改端口
        直连网络端口
        应用
        1024-65535（不含 7443 与 17581）
        请输入 1024 至 65535 之间的端口（不能为 7443 或 17581）。
        我的设备
        正在查找其他设备…
        暂无其他设备
        在另一台电脑打开 Link 即可一键连接，或用手机扫描上方二维码。
        正在控制此 Mac
        在线
        离线
        连接
        已连接
        切换
        远程解锁
        允许在 macOS 锁屏界面远程输入密码
        开机自启
        正在下载 v{version}… {pct}%
        正在校验安装包…
        正在安装并重启…
        已是最新版本
        Link {version} 已是当前最新版本。
        好
        发现新版本 (v{version})
        立即更新
        稍后
        复制给 AI 排错
        已复制 · 粘贴给 AI
        唤醒
        正在唤醒…
        无局域网中继
        唤醒失败
        刚刚
        {n} 分钟前
        {n} 小时前
        {n} 天前
        监听网络 · 点击启用或停用
        已设置密码
        设置密码
        直连访问密码
        新密码
        常驻密码；一次性 token 与密码均可使用
        清除密码
        连接设备失败
        网络基础配置
        系统功能
        网络接口配置
        类型
        IP 地址
        端口
        状态
        基础
        系统
        网络
        """),
        ("zh-Hant", """
        Link · 僅本機
        Link · {count} 個已連線
        正在搜尋裝置…
        暫無其他線上裝置
        {name} · 正在控制此 Mac
        {name} · 無法使用
        顯示視窗
        檢查更新…
        有新版本可用 (v{version})…
        結束 Link
        結束
        {count} 個已連線
        就緒
        待授權
        離線
        需要 macOS 權限
        螢幕錄製
        檢視此 Mac 的螢幕畫面
        輔助使用
        遠端控制滑鼠與鍵盤
        前往授權
        已授權
        分享此 Mac
        用手機掃描 QR 碼，或複製連結
        已複製
        複製連結
        啟動服務
        所有介面已啟用 · 選擇要分享的位址
        支援 Wi-Fi、EasyTier 等網路
        重設存取權杖並登出現有瀏覽器
        點擊變更連接埠
        直連網路連接埠
        套用
        1024-65535（不含 7443 與 17581）
        請輸入 1024 至 65535 之間的連接埠（不可為 7443 或 17581）。
        我的裝置
        正在搜尋其他裝置…
        尚無其他裝置
        在另一台電腦開啟 Link 即可一鍵連線，或用手機掃描上方 QR 碼。
        正在控制此 Mac
        線上
        離線
        連線
        已連線
        切換
        遠端解鎖
        允許在 macOS 鎖定畫面遠端輸入密碼
        登入時啟動
        正在下載 v{version}… {pct}%
        正在驗證更新…
        正在安裝並重新啟動…
        已是最新版本
        Link {version} 已是目前最新版本。
        好
        有新版本可用 (v{version})
        立即更新
        稍後
        複製給 AI 診斷
        已複製 · 貼給 AI
        喚醒
        正在喚醒…
        無同區網中繼
        喚醒失敗
        剛剛
        {n} 分鐘前
        {n} 小時前
        {n} 天前
        監聽網路 · 點擊啟用或停用
        已設定密碼
        設定密碼
        直連存取密碼
        新密碼
        常駐密碼；一次性 token 與密碼均可使用
        清除密碼
        連線裝置失敗
        網路基本設定
        系統功能
        網路介面設定
        類型
        IP 位址
        連接埠
        狀態
        基本
        系統
        網路
        """),
        ("ja", """
        Link · ローカル
        Link · {count} 件接続中
        デバイスを検索中…
        他にオンラインのデスクトップはありません
        {name} · この Mac を操作中
        {name} · 利用不可
        ウィンドウを表示
        アップデートを確認…
        アップデートあり (v{version})…
        Link を終了
        終了
        {count} 件接続中
        準備完了
        設定が必要
        オフライン
        macOS の権限が必要です
        画面収録
        この Mac の画面を表示
        アクセシビリティ
        マウスとキーボードを操作
        許可
        許可済み
        この Mac を共有
        スマホでスキャンするか、リンクをコピー
        コピー済み
        リンクをコピー
        サービスを開始
        全インターフェース有効 · 共有するアドレスを選択
        Wi-Fi・EasyTier などに対応
        アクセストークンをリセットし、接続中のブラウザを切断
        クリックしてポートを変更
        ダイレクト接続ポート
        適用
        1024-65535（7443 と 17581 を除く）
        1024〜65535 のポートを入力してください（7443・17581 は不可）。
        マイデバイス
        他のデバイスを検索中…
        他のデバイスはありません
        別のコンピューターで Link を開いてワンクリックで接続するか、スマホで上の QR コードを読み取ってください。
        この Mac を操作中
        オンライン
        オフライン
        接続
        接続済み
        表示
        リモートロック解除
        macOS のロック画面でリモートからのパスワード入力を許可
        ログイン時に起動
        v{version} をダウンロード中… {pct}%
        アップデートを検証中…
        インストールして再起動中…
        最新バージョンです
        Link {version} は現在最新です。
        OK
        アップデートあり (v{version})
        今すぐアップデート
        後で
        AI 診断用にコピー
        コピー済み · AI に貼り付け
        スリープ解除
        起動中…
        LAN 中継なし
        スリープ解除に失敗
        たった今
        {n}分前
        {n}時間前
        {n}日前
        待受ネットワーク · クリックで有効/無効
        パスワード設定済み
        パスワードを設定
        Direct アクセスパスワード
        新しいパスワード
        固定パスワード。ワンタイムトークンと両方利用可能
        パスワードを消去
        デバイスに接続できませんでした
        ネットワーク基本設定
        システム機能
        ネットワークインターフェース
        種類
        IP アドレス
        ポート
        状態
        基本
        システム
        ネットワーク
        """),
        ("ko", """
        Link · 로컬
        Link · {count}개 연결됨
        기기 검색 중…
        온라인 상태인 다른 데스크톱 없음
        {name} · 이 Mac 제어 중
        {name} · 사용 불가
        창 표시
        업데이트 확인…
        업데이트 가능 (v{version})…
        Link 종료
        종료
        {count}개 연결됨
        준비됨
        설정 필요
        오프라인
        macOS 권한 필요
        화면 기록
        이 Mac 화면 보기
        손쉬운 사용
        마우스 및 키보드 제어
        허용
        허용됨
        이 Mac 공유
        휴대폰으로 스캔하거나 링크 복사
        복사됨
        링크 복사
        서비스 시작
        모든 네트워크 활성 · 공유할 주소 선택
        Wi-Fi, EasyTier 등 지원
        액세스 토큰 재설정 및 기존 브라우저 로그아웃
        클릭하여 포트 변경
        직접 연결 포트
        적용
        1024-65535 (7443, 17581 제외)
        1024~65535 사이의 포트를 입력하세요 (7443, 17581 제외).
        내 기기
        다른 기기 검색 중…
        다른 기기가 아직 없습니다
        다른 컴퓨터에서 Link를 열어 원클릭으로 연결하거나 위 QR 코드를 스캔하세요.
        이 Mac 제어 중
        온라인
        오프라인
        연결
        연결됨
        전환
        원격 잠금 해제
        macOS 잠금 화면에서 원격으로 암호 입력 허용
        로그인 시 실행
        v{version} 다운로드 중… {pct}%
        업데이트 검증 중…
        설치 및 재시작 중…
        최신 버전입니다
        현재 최신 버전(Link {version})을 사용 중입니다.
        확인
        업데이트 가능 (v{version})
        지금 업데이트
        나중에
        AI용으로 복사
        복사됨 · AI에 붙여넣기
        깨우기
        깨우는 중…
        동일 LAN 릴레이 없음
        깨우기 실패
        방금 전
        {n}분 전
        {n}시간 전
        {n}일 전
        수신 네트워크 · 클릭하여 활성화/비활성화
        비밀번호 설정됨
        비밀번호 설정
        Direct 액세스 비밀번호
        새 비밀번호
        고정 비밀번호; 일회용 토큰과 비밀번호 모두 사용 가능
        비밀번호 지우기
        기기에 연결할 수 없습니다
        네트워크 기본 설정
        시스템 기능
        네트워크 인터페이스
        유형
        IP 주소
        포트
        상태
        기본
        시스템
        네트워크
        """),
        ("de", """
        Link · Lokal
        Link · {count} verbunden
        Suche nach Desktops…
        Keine weiteren Desktops online
        {name} · Steuert diesen Mac
        {name} · Nicht verfügbar
        Fenster anzeigen
        Nach Updates suchen…
        Update verfügbar (v{version})…
        Link beenden
        Beenden
        {count} verbunden
        Bereit
        Einrichtung nötig
        Offline
        macOS-Berechtigungen erforderlich
        Bildschirmaufnahme
        Bildschirm anzeigen
        Bedienungshilfen
        Maus & Tastatur steuern
        Erlauben
        Erlaubt
        Diesen Mac teilen
        Mit dem Handy scannen oder Link kopieren
        Kopiert
        Link kopieren
        Dienst starten
        Alle Schnittstellen aktiv · Adresse zum Teilen wählen
        Wi-Fi, EasyTier u. a.
        Zugriffstoken zurücksetzen und aktive Browser abmelden
        Zum Ändern des Ports klicken
        Direktnetzwerk-Port
        Übernehmen
        1024-65535 (ohne 7443 und 17581)
        Gib einen Port zwischen 1024 und 65535 ein (nicht 7443 oder 17581).
        Meine Geräte
        Suche nach anderen Geräten…
        Noch keine anderen Geräte
        Öffne Link auf einem anderen Computer oder scanne oben den QR-Code.
        Steuert diesen Mac
        Online
        Offline
        Verbinden
        Verbunden
        Anzeigen
        Fernentsperrung
        Passworteingabe auf dem macOS-Sperrbildschirm erlauben
        Bei Anmeldung öffnen
        v{version} wird geladen… {pct}%
        Update wird überprüft…
        Wird installiert & neu gestartet…
        Auf dem neuesten Stand
        Link {version} ist die neueste Version.
        OK
        Update verfügbar (v{version})
        Jetzt aktualisieren
        Später
        Für KI kopieren
        Kopiert · In KI einfügen
        Aufwecken
        Wird aufgeweckt…
        Kein LAN-Relay
        Aufwecken fehlgeschlagen
        gerade eben
        vor {n} Min.
        vor {n} Std.
        vor {n} T.
        Netzwerke · Klicken zum Aktivieren/Deaktivieren
        Passwort gesetzt
        Passwort festlegen
        Direct-Zugriffspasswort
        Neues Passwort
        Dauerhaftes Passwort; Token und Passwort funktionieren
        Passwort löschen
        Verbindung zum Gerät fehlgeschlagen
        Netzwerkgrundlagen
        Systemfunktionen
        Netzwerkschnittstellen
        Typ
        IP-Adresse
        Port
        Status
        Allgemein
        System
        Netzwerk
        """),
        ("fr", """
        Link · Local
        Link · {count} connecté(s)
        Recherche d’appareils…
        Aucun autre bureau en ligne
        {name} · Contrôle ce Mac
        {name} · Indisponible
        Afficher la fenêtre
        Rechercher des mises à jour…
        Mise à jour disponible (v{version})…
        Quitter Link
        Quitter
        {count} connecté(s)
        Prêt
        À configurer
        Hors ligne
        Autorisations macOS requises
        Enregistrement de l’écran
        Afficher l’écran de ce Mac
        Accessibilité
        Contrôler souris et clavier
        Autoriser
        Autorisé
        Partager ce Mac
        Scannez avec votre téléphone ou copiez le lien
        Copié
        Copier le lien
        Démarrer le service
        Toutes les interfaces actives · choisissez une adresse
        Wi-Fi, EasyTier, etc.
        Réinitialiser le jeton et déconnecter les navigateurs
        Cliquer pour modifier le port
        Port du réseau direct
        Appliquer
        1024-65535 (hors 7443 et 17581)
        Saisissez un port entre 1024 et 65535 (hors 7443 et 17581).
        Mes appareils
        Recherche d’autres appareils…
        Aucun autre appareil
        Ouvrez Link sur un autre ordinateur ou scannez le QR code ci-dessus.
        Contrôle ce Mac
        En ligne
        Hors ligne
        Se connecter
        Connecté
        Afficher
        Déverrouillage à distance
        Autoriser la saisie du mot de passe à distance sur l’écran verrouillé
        Ouvrir avec la session
        Téléchargement de v{version}… {pct}\u{00A0}%
        Vérification…
        Installation et redémarrage…
        À jour
        Link {version} est la dernière version disponible.
        OK
        Mise à jour disponible (v{version})
        Mettre à jour
        Plus tard
        Copier pour l’IA
        Copié · Coller dans l’IA
        Réveiller
        Réveil en cours…
        Aucun relais LAN
        Échec du réveil
        à l’instant
        il y a {n} min
        il y a {n} h
        il y a {n} j
        Réseaux d’écoute · cliquez pour activer/désactiver
        Mot de passe défini
        Définir un mot de passe
        Mot de passe d’accès Direct
        Nouveau mot de passe
        Mot de passe persistant ; jeton et mot de passe acceptés
        Effacer le mot de passe
        Impossible de se connecter à cet appareil
        Paramètres réseau
        Fonctions système
        Interfaces réseau
        Type
        Adresse IP
        Port
        État
        Général
        Système
        Réseau
        """),
        ("es", """
        Link · Local
        Link · {count} conectado(s)
        Buscando equipos…
        No hay otros escritorios en línea
        {name} · Controlando este Mac
        {name} · No disponible
        Mostrar ventana
        Buscar actualizaciones…
        Actualización disponible (v{version})…
        Salir de Link
        Salir
        {count} conectado(s)
        Listo
        Sin configurar
        Sin conexión
        Se requieren permisos de macOS
        Grabación de pantalla
        Ver la pantalla de este Mac
        Accesibilidad
        Controlar ratón y teclado
        Permitir
        Permitido
        Compartir este Mac
        Escanea con tu teléfono o copia el enlace
        Copiado
        Copiar enlace
        Iniciar servicio
        Todas las interfaces activas · elige una dirección
        Wi-Fi, EasyTier, etc.
        Restablecer token y cerrar sesiones activas
        Haz clic para cambiar el puerto
        Puerto de red directa
        Aplicar
        1024-65535 (excepto 7443 y 17581)
        Introduce un puerto entre 1024 y 65535 (excepto 7443 y 17581).
        Mis dispositivos
        Buscando otros dispositivos…
        Aún no hay otros dispositivos
        Abre Link en otro equipo o escanea el código QR de arriba con tu teléfono.
        Controlando este Mac
        En línea
        Sin conexión
        Conectar
        Conectado
        Mostrar
        Desbloqueo remoto
        Permitir escribir la contraseña a distancia en la pantalla de bloqueo de macOS
        Abrir al iniciar sesión
        Descargando v{version}… {pct}%
        Verificando actualización…
        Instalando y reiniciando…
        Estás al día
        Link {version} es la versión más reciente.
        Aceptar
        Actualización disponible (v{version})
        Actualizar ahora
        Más tarde
        Copiar para IA
        Copiado · Pegar en IA
        Despertar
        Despertando…
        Sin relay LAN
        Error al despertar
        ahora mismo
        hace {n} min
        hace {n} h
        hace {n} d
        Redes de escucha · haga clic para activar o desactivar
        Contraseña configurada
        Configurar contraseña
        Contraseña de acceso Direct
        Nueva contraseña
        Contraseña persistente; token y contraseña funcionan
        Borrar contraseña
        No se pudo conectar con ese dispositivo
        Configuración de red
        Funciones del sistema
        Interfaces de red
        Tipo
        Dirección IP
        Puerto
        Estado
        General
        Sistema
        Red
        """),
        ("pt", """
        Link · Local
        Link · {count} conectado(s)
        Procurando computadores…
        Nenhum outro desktop online
        {name} · Controlando este Mac
        {name} · Indisponível
        Mostrar janela
        Verificar atualizações…
        Atualização disponível (v{version})…
        Encerrar Link
        Sair
        {count} conectado(s)
        Pronto
        Configurar
        Offline
        Permissões do macOS necessárias
        Gravação de Tela
        Ver a tela deste Mac
        Acessibilidade
        Controlar mouse e teclado
        Permitir
        Permitido
        Compartilhar este Mac
        Escaneie com seu celular ou copie o link
        Copiado
        Copiar link
        Iniciar serviço
        Todas as interfaces ativas · escolha um endereço
        Wi-Fi, EasyTier, etc.
        Redefinir token de acesso e desconectar navegadores
        Clique para alterar a porta
        Porta de rede direta
        Aplicar
        1024-65535 (exceto 7443 e 17581)
        Digite uma porta entre 1024 e 65535 (exceto 7443 e 17581).
        Meus dispositivos
        Procurando outros dispositivos…
        Ainda não há outros dispositivos
        Abra o Link em outro computador para conectar com um clique, ou escaneie o código QR acima.
        Controlando este Mac
        Online
        Offline
        Conectar
        Conectado
        Mostrar
        Desbloqueio remoto
        Permitir digitar sua senha na tela bloqueada do macOS
        Abrir ao iniciar sessão
        Baixando v{version}… {pct}%
        Verificando atualização…
        Instalando e reiniciando…
        Tudo atualizado
        Link {version} já é a versão mais recente.
        OK
        Atualização disponível (v{version})
        Atualizar agora
        Mais tarde
        Copiar para IA
        Copiado · Cole na IA
        Acordar
        Acordando…
        Sem relay LAN
        Falha ao acordar
        agora
        há {n} min
        há {n} h
        há {n} d
        Redes de escuta · clique para ativar ou desativar
        Senha definida
        Definir senha
        Senha de acesso Direct
        Nova senha
        Senha persistente; token e senha funcionam
        Limpar senha
        Não foi possível conectar a esse dispositivo
        Configurações de rede
        Funções do sistema
        Interfaces de rede
        Tipo
        Endereço IP
        Porta
        Estado
        Geral
        Sistema
        Rede
        """),
    ]
}
