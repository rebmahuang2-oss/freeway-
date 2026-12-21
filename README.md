# FreeWay iOS 18 重製

依原 IPA 拆出的畫面結構、文字與端點重寫的 SwiftUI 專案，deployment target iOS 18。
主畫面版面照使用者提供的原版截圖，未改動。2026-12-19 依官方操作教學 PDF
（AutoCool Freeway 基本操作教學，12 頁）逐頁核對畫面/文字/設定項目。
注意：教學 PDF 主畫面底部是橫排導覽（地圖/資料夾/啾遊/幻影），但使用者
自己的原版截圖是右側直式分頁且明說主畫面不要改變，故主畫面維持右側
直式分頁，未改成底部導覽；其餘畫面照教學。

## 功能清單

### 已完成（程式已寫並接線；尚未編譯驗證）
- 主畫面：搜尋（座標或地點搜尋）、狀態列、模式列、恢復 GPS、資訊卡
  （上一點／下一點／開始／暫停、速度 −/+、跳躍設定、刪除、儲存／複製座標）
- 路線引擎 RouteEngine：單點／編輯／種花（循環次數，0=無限）／跳躍
  （逐點瞬移、移動前/到點後等待、反序）；速度 km/h、進度、剩餘時間、
  地圖標記與路線。模式列只剩 單點／編輯／種花／跳躍 四項
  （2026-12-19 依使用者指示刪除同心圓與排程功能）
- 資料夾／路線庫：本地儲存（Application Support/FreeWay/library.json）、
  新增／刪除／最愛／載入、座標文字匯入（每行「緯度,經度」）、地標
- 配對檔案匯入驗證：只接受 Remote pairing plist（public_key/private_key/
  identifier/alt_irk），拒絕 SideStore Lockdown 檔；存到
  FreeWayPrivatePairing/remote.plist，失敗保留原配對；設定顯示狀態與匯入時間
- 剪貼簿座標偵測：回前景偵測新複製內容，座標依設定動作處理
  （每次詢問／顯示在地圖／儲存地標／加入路徑／從路徑移除／繞行一圈／
  直接定位／複製到剪貼簿／無動作）；偏移、幻影、路線網址直接打開；
  偏移動作（每次詢問／一般路徑／跳躍路徑）
- 偏移深層連結：freeway-mobile://offset/<code> →
  GET https://autocoolapp.com/api/offset-share/<code>/ac（已用真實連結驗證）
- 幻影導入介面：貼整段訊息/網址/代碼、分享目前路線、停止並卸下
- 設定與連線（教學版）：取得 LocalDevVPN 卡片、背景維持（路線與終點）
  開關與背景活動狀態、子頁 路徑與提醒（執行中可編輯路徑/路徑開始方式
  詢問・重新開始・接續/斷線通知含通知權限）／懸浮與小提示（懸浮資訊
  開關）／座標接收／備份、日誌與更新／手機與連線（配對匯入與連線在
  此頁）、底部「原始定位・恢復 GPS」
- 座標接收（教學版）：剪貼簿座標偵測、偵測後動作、到 iPhone 設定允許
  貼上、偏移網址偵測後動作分段 每次詢問/一般路徑/跳躍路徑/無動作
  （無動作時官網與複製的偏移網址都不載入）
- 啾遊自取（教學版）：分類 蘑菇/美片/採果/團種/純點、搜尋名稱種類或
  分享者、我的發布、分享者 ID（可編輯）、發布、卡片（開花時間台灣
  時間/發布者/載入人數/節點/時長），點卡片載入幻影
- 我的資料夾（教學版）：歷史紀錄、地標/路線分段、搜尋名稱地區或座標、
  選擇資料夾（全部/未分類/自訂、新增/左滑刪除）、多選/我的最愛/
  加入路線到資料夾、路線卡（地點/首點座標/點數/使用時間、播放/分享/
  星號/編輯/刪除）、多選動作列（全選/加入資料夾/最愛/模式/刪除）、
  編輯模式彈出頁（一般/種花/跳躍路徑）
- 種花（教學版）：控制卡（種花・N點、輪次開始時間、速度、種花設定・
  N輪、上一點/開始路線/下一點）、種花路線設定（每輪 走法/半徑/圈數/
  離開前等待/到點後等待、新增一輪、套用設定）；單點卡（座標/複製
  座標/定位到此）
- 分享選單（分享路徑/分享幻影連結/複製/分田/導入種花路徑/導入跳躍
  路徑/加入資料夾）與分享幻影路徑頁（幻影連結/產生偏移座標網址開關、
  顯示資料夾名稱、分享至啾遊自取、花種、啾遊名稱、開花時間、時間
  第一圈/第二圈/不顯示、初始速度、路徑移動方式、循環方式、連結有效
  期限 1 小時（鎖定）、產生分享連結、偏移座標設定）
- 定位模擬後端（rust/ 目錄）：idevice 0.1.68（pin 版本）靜態函式庫，
  Remote pairing pair-verify → TLS-PSK/CDTunnel → RSD →
  DVT LocationSimulation set/clear；Swift 端 IdeviceBridge 包裝 C FFI，
  已注入 LocationSimulator。Rust 部分已在本機 cargo check 通過
  （host target）；iOS target 與實機行為尚未驗證

### 猜測（已實作但協定細節未驗證，需真實連結/帳號實測）
- 幻影協定 PhantomClient：端點與 headers（X-Phantom-Protocol、
  X-Phantom-Public-Key）由原 IPA 確認，Swift 端確認用 SHA256 + AES-GCM
  解密；但 protocol 值、public key 內容、AES 金鑰來源、密文欄位名為猜測，
  程式以寬鬆解析 + 多種金鑰候選嘗試，失敗會如實回報。
- 團體／社群 API：端點（/api/ios-mobile/group/list、community 等）由原 IPA
  確認；JSON 欄位為寬鬆解碼，請求格式與身分驗證未驗證，伺服器若要求
  原版授權（license/identity）會回錯誤並顯示在畫面上。

### 未完成（做不到或需額外函式庫）
- 團體語音 WebRTC：需原版 group socket 信令協定，無法從字串還原；
  目前只有麥克風權限流程與介面，不會假裝已加入語音。
- 雲端備份、授權/簽證、Live Activity：需原版帳號協定，未還原。
- 懸浮資訊（畫中畫 PiP）：設定頁已照教學，實際 PiP 懸浮視窗未實作。
- 分田：需原版伺服器功能，未還原（選單會如實說明）。
- 種花每輪細項（走法/半徑/圈數/等待）目前存設定並套用輪數到引擎
  flowerLoops，每輪參數尚未接進 RouteEngine 播放邏輯；輪次開始時間
  顯示為 --:--:-- 佔位。
- 背景維持/執行中可編輯/路徑開始方式/斷線通知開關目前存設定，
  行為接線（引擎編輯鎖定、接續進度、斷線推播）尚未完成。
- 分享幻影頁除名稱/座標/種花外，其餘分享設定尚未送到伺服器
  （協定欄位未驗證）；啾遊卡片欄位與發布格式同為寬鬆猜測。

## 編譯（沒有 Mac 也可以）
用 GitHub Actions 雲端編譯：把這個資料夾的全部檔案（含隱藏的 `.github` 資料夾）
上傳到一個 GitHub repository，到 Actions 分頁執行「Build unsigned IPA」，
跑完下載產出的 `FreeWay-iOS18-unsigned.ipa`，再用 SideStore 簽名安裝。
注意：用 GitHub 網頁上傳時，隱藏的 `.github/workflows/build-ipa.yml` 容易被漏掉；
如果 Actions 分頁是空的，先檢查這個檔案有沒有在 repository 裡。
本原始碼尚未實際編譯驗證；第一次雲端編譯若失敗，把錯誤訊息貼回來修正。

## URL Scheme（必須與原版一致）
Info.plist 加入 CFBundleURLTypes，scheme 為 `freeway-mobile`，
網頁「開啟 FreeWay」按鈕跳轉 `freeway-mobile://offset/<code>`，
App 收到後照原版向 `https://autocoolapp.com/api/offset-share/<code>/ac`
讀取 JSON（kind/label/points[[lat,lng]]/flowers/safe/acPhantom/expiresAt）
並載入路線。座標不在 autocoolapp.com/o/<code> 網頁裡，抓網頁讀不到。
幻影為 `freeway-mobile://phantom/<code>`，座標由伺服器加密提供。

## 定位模擬：前提與實測步驟
免費 Apple ID（SideStore）簽名拿不到 packet-tunnel entitlement，
tunnel 不能內建在 FreeWay 裡，必須另外安裝 **LocalDevVPN**（App Store）
並在連線前開啟它；它只把 10.7.0.1 的封包繞回本機，不影響一般流量，
但開啟時會取代其他 VPN。另需：開發者模式已開啟、Remote pairing
配對檔已匯入（設定 → 配對檔案 → 匯入配對檔案）。

實測順序：
1. 開 LocalDevVPN → Connect
2. 開 FreeWay → 設定 → 手機與進階 → 連線定位服務
   （狀態應變「模擬中」；失敗會顯示實際錯誤訊息）
3. 主畫面選一個座標/路線開始，開 Apple 地圖或 Pikmin Bloom
   確認定位是否移動
4. 按「恢復 GPS」應回到真實定位

注意：模擬定位只在連線保持期間有效，App 被系統結束或 LocalDevVPN
斷開後 iOS 會自動還原。以上流程尚未經雲端編譯與實機驗證。

## 2026-12-19 實機回報修正
- 主畫面：狀態列與模式列改為整塊膠囊半透明底、等分、文字單行縮放不換行；
  資訊卡文字單行、右側避開直式分頁，不再直排/截斷。
- 啾遊 426 ios_mobile_access_denied：查原版 strings 確認有
  /api/ios-mobile/register、capabilities、identity/、license/* 端點，
  身分存 Keychain（app.freeway.mobile.cloud-identity-v1），無 Authorization/
  User-Agent 字串，X- headers 只有幻影的兩個。已實作首次先 register
  （deviceId+版本1.2.1/build161）、之後請求帶身分與版本、426 時清身分
  重新 register 重試一次，錯誤改友善文字。register 欄位與 token 傳遞位置
  為猜測，若仍 426 需真實流量確認（可能綁 license lease）。
- 補完：懸浮資訊畫中畫 PiP（路線執行+開關開時，進背景顯示輪次/點數/剩餘時間）、
  種花每輪參數接進引擎（走法/半徑/圈數/等待，輪次開始時間真實估算）、
  資料夾/啾遊改 modal sheet（關閉鈕有效）、背景維持/路徑開始方式/斷線通知接線。
  分田仍未還原，如實說明。以上均未編譯/實機驗證。
- 刪除同心圓與排程（使用者指示）：模式列只剩單點／編輯／種花／跳躍
  四項膠囊四等分；RouteEngine 同心圓產生、設定頁同心圓設定、資料夾
  排程管理與 AppState 排程 watcher 全部移除。舊 library.json 相容：
  schedules 未知欄位自動忽略，舊路線模式為同心圓／排程者降為編輯模式，
  不會整包解碼失敗。剪貼簿「繞行一圈」保留（單圈圓周序列）。

## 2026-12-20 實機回報修正（單點版面、啾遊 426）
- 單點模式照原版：底部改專屬卡（左下「原始定位」小膠囊、「恢復 GPS」
  橘色膠囊、深色座標卡＋「複製座標」、整寬藍色「➤ 定位到此」），
  點地圖更新選取座標與藍色圖釘「地圖選取位置」，目前位置橘色箭頭；
  其他模式維持路線資訊卡。狀態列改三個分開小膠囊
  （● 已準備／Wi-Fi・其他路徑／當地 MM/dd HH:mm），移除右側大時間；
  資訊卡「目前…」「跳躍設定・3…」截斷修正，文字完整顯示。
- 啾遊 426 根因是 headers 送錯，不是授權。反組譯原版確認固定 headers：
  X-App-Product: IOS_MOBILE、X-App-Version: 1.0.0-ios.2（協定版號）、
  X-App-Build: 161，有身分再加 X-Device-ID / X-Device-Token。
  身分：32-byte seed 存 Keychain（app.freeway.mobile.cloud-identity-v1），
  fingerprint = hex(SHA256("freeway-ios-mobile:" + seed))，
  POST /api/ios-mobile/register {"fingerprint": …} 取得 deviceId/deviceToken。
  啾遊列表改 GET /api/ios-mobile/community/feed?kind=mushroom|pure|postcard|flower；
  團體列表 GET /api/ios-mobile/group/list?scope=all。
  curl 驗證：無 headers 打 capabilities 回 426（與實機相同），正確 headers
  回 200；正確 headers 無身分打 feed/group/license 回 401（路由存在只缺身分）。
  register POST 與帶身分 feed 未能 curl 驗證（核准逾時），需實機確認；
  分享者 profile 建立流程與發布格式仍未還原，失敗會如實顯示錯誤。

## 2026-12-20 定位連不上修正
- remotepairing port 不是固定的 49152（重開機後第一個服務才拿到，之後會變）；改用 Bonjour `_remotepairing._tcp` 找實際 port（Info.plist 加 NSBonjourServices），找不到退回 49152。
- 「開始路線」舊版從未呼叫 connect，座標被靜默丟掉；現在開始前先連線並送第一點，失敗跳 alert。
- 單點「定位到此」失敗跳完整錯誤 alert；狀態膠囊顯示紅色「連線失敗」。
- 設定→手機與連線新增「連線診斷」逐步紀錄（配對檔／Bonjour port／LocalDevVPN TCP／配對驗證 tunnel 定位服務／送座標），可複製回報。
- Rust：每步錯誤標明步驟（配對檔解析／pair verify／validate pairing／tunnel／RSD／dtservicehub／channel）；AdapterHandle 改與 session 同壽命，避免 tunnel I/O task 提早結束；read_message 加逾時。
- 實測：Wi-Fi 開啟（remotepairing 需要）、LocalDevVPN Connect、開發者模式開，進設定→手機與連線按「連線定位服務」，看診斷紀錄卡在哪一步並截圖回報。

## 2026-12-20 「定位到此」閃退修正
- 最可能閃退點：Rust/idevice 內部 panic 未攔截，unwind 穿過 FFI 邊界
  直接 abort App（舊版無 catch_unwind、tokio runtime 用 expect、
  Mutex 中毒連鎖）。現在所有 FFI 入口包 catch_unwind，panic 轉成
  錯誤字串跳 alert 並重置 session；Cargo 明確 panic="unwind"；
  runtime 建立失敗回錯誤；Mutex 中毒自動回復；fw_last_error 字串
  leak 成 'static，指標永遠有效不懸空。
- Swift：probeLocalDevVPN 的 NWEndpoint.Port(rawValue:)! 強制解包
  改 guard（port 0 不再閃退）；Bonjour/probe 的 finish 改鎖外
  cancel/resume 防死鎖與 continuation 重複 resume；Bonjour 解析
  連線只保留一條；connect 重入防護（連點不跑兩條連線互相斷開）；
  路線 tick 送座標 in-flight 時跳過，避免 FFI queue 積壓。
- IdeviceBridge：配對檔空/baseAddress nil/port 0/座標超範圍先擋下
  不進 FFI；host 改 withCString 保證呼叫期間有效。
- 診斷落檔：Swift 診斷紀錄每行同步寫
  Application Support/FreeWayDiagnostics/connect-diagnostic.log，
  Rust 每步（解析配對檔→TCP→pair verify→tunnel→RSD→dtservicehub
  →送座標，含 panic 訊息）同步寫 rust-steps.log（新 FFI
  fw_set_step_log_path）。閃退重開後設定→手機與連線→連線診斷
  看得到上次卡在哪一步，可複製回報。
- Rust host cargo check 通過；Swift 僅括號平衡靜態檢查，未編譯驗證。

## 2026-12-21 啾遊伺服器修正
- 分享者 ID 改為伺服器建立：GET/POST `/api/ios-mobile/community/profile`（body `{"nickname":...}`，原版反組譯確認）；已填本地名稱者開啟啾遊自動補建立，失敗顯示伺服器訊息。蘑菇 409「請先建立分享者 ID」即因此。
- 卡片「載入幻影」改走 POST `/api/ios-mobile/community/phantom-load`（代碼為 feed item 的 id，否則 code；原版 loadCommunityPhantom），不再送 GET `/phantom/<id>`（404）。RSA-2048 公鑰未實作，解密仍可能失敗並誠實回報。
- 採果 = `feed?kind=flower`（原版字串確認），空白為當下無資料時顯示空狀態文字。
- 團種加入接 POST `/api/ios-mobile/group/join` {roomId}；團種同步 socket 未接，加入成功會明說。
