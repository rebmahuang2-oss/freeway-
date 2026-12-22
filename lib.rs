// FreeWay 定位模擬後端 FFI（idevice 0.1.68）。
//
// 連線流程（依 idevice 原始碼與 tools/location_simulation.rs 查證）：
//   1. TCP 連到 remotepairing 服務（LocalDevVPN 開啟時 10.7.0.1:<port>；
//      iOS 不允許 App 直接連自己裝置的服務位址，必須經 LocalDevVPN 的
//      packet tunnel 把封包繞回本機，免費簽名拿不到 packet-tunnel
//      entitlement，所以不能內建 tunnel，改用外部 LocalDevVPN App）
//   2. RemotePairingClient::attempt_pair_verify + validate_pairing（配對檔）
//   3. create_tcp_listener 取得 tunnel port，連過去做 TLS-PSK + CDTunnel
//   4. jktcp 軟體 TCP stack（tunnel_tcp_stack）連 RSD port
//   5. RsdHandshake → RemoteServerClient（com.apple.instruments.dtservicehub）
//   6. LocationSimulationClient set/clear（連線必須保持，斷線即還原定位）
//
// 閃退防護（2026-12-20「按定位到此直接閃退」修正）：
//   - 所有 extern "C" 入口都包 catch_unwind：idevice/tokio 內部若 panic，
//     攔截成錯誤字串回傳，不讓 unwind 穿過 FFI 邊界 abort 整個 App。
//   - panic hook 把 panic 訊息寫進步驟 log 檔，閃退重開後設定頁看得到。
//   - tokio runtime 建立失敗回傳錯誤，不再 expect panic。
//   - Mutex 中毒（panic 時持鎖）自動回復，不連鎖失敗。
//   - 每一步連線進度同步寫入步驟 log 檔（fw_set_step_log_path 設定），
//     程序被殺／閃退後仍可讀到卡在哪一步。

use std::ffi::{CStr, CString};
use std::io::Write;
use std::net::IpAddr;
use std::os::raw::{c_char, c_double, c_int};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::Duration;

use idevice::dvt::location_simulation::LocationSimulationClient;
use idevice::dvt::remote_server::RemoteServerClient;
use idevice::remote_pairing::{
    connect_tls_psk_tunnel_native, RemotePairingClient, RpPairingFile, RpPairingSocket,
};
use idevice::rsd::RsdHandshake;
use idevice::{IdeviceError, ReadWrite, RsdService};

struct Session {
    // LocationSimulationClient 借用 RemoteServerClient；用 Box::leak 取得
    // 'static 參照，disconnect 時回收（見 drop_session）。
    client: LocationSimulationClient<'static, Box<dyn ReadWrite>>,
    server: *mut RemoteServerClient<Box<dyn ReadWrite>>,
    // jktcp AdapterHandle 必須跟 session 同壽命：它的背景 I/O task
    // 在最後一個 handle drop 時結束，tunnel 封包就沒人處理，
    // 座標送不出去。舊版 handle 在 connect_inner 結束就 drop。
    _adapter_handle: idevice::tcp::handle::AdapterHandle,
    // remotepairing 控制連線同樣必須跟 session 同壽命：tunnel listener
    // 是在這條已驗證的控制連線上建立的，connect_inner 一返回就 drop
    // 等於主動斷開控制連線，裝置端可能隨即拆除 listener/tunnel，
    // 造成 fw_connect 報成功、第一筆座標就送不出去。欄位宣告在最後，
    // drop_session 時在 channel/server/adapter 之後才釋放。
    _pairing_client: RemotePairingClient<RpPairingSocket<tokio::net::TcpStream>>,
}

// Session 只在全域 Mutex 保護下、且只在 tokio runtime 的 block_on 內使用。
unsafe impl Send for Session {}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);
// 錯誤字串刻意 leak 成 'static：fw_last_error 回傳的指標永遠有效，
// 不會因下一次 set_error 釋放舊緩衝而讓 Swift 端讀到懸空指標。
// 錯誤發生頻率低，leak 的量可忽略。
static LAST_ERROR: Mutex<Option<&'static CStr>> = Mutex::new(None);
static STEP_LOG_PATH: Mutex<Option<PathBuf>> = Mutex::new(None);

/// Mutex 中毒回復：持鎖期間 panic 過，鎖會中毒；直接取回內部值繼續用，
/// 不要讓後續每次呼叫都失敗（或 unwrap 再 panic 一次）。
fn lock_recover<'a, T>(mutex: &'a Mutex<T>) -> MutexGuard<'a, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// 步驟 log：同步 append + flush，程序閃退也留得下來。
/// 路徑由 Swift 端 fw_set_step_log_path 設定；未設定就跳過。
fn log_step(message: &str) {
    let path = lock_recover(&STEP_LOG_PATH).clone();
    if let Some(path) = path {
        // 路線每 tick 送座標都會寫一行；檔案過大先截斷，避免無限成長。
        if let Ok(meta) = std::fs::metadata(&path) {
            if meta.len() > 64 * 1024 {
                let _ = std::fs::write(&path, "");
            }
        }
        if let Ok(mut file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
        {
            let _ = writeln!(file, "{message}");
            let _ = file.sync_all();
        }
    }
}

/// panic 時先把訊息寫進步驟 log，再由 catch_unwind 攔截回傳錯誤。
fn install_panic_hook() {
    static ONCE: OnceLock<()> = OnceLock::new();
    ONCE.get_or_init(|| {
        std::panic::set_hook(Box::new(|info| {
            let payload = if let Some(s) = info.payload().downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = info.payload().downcast_ref::<String>() {
                s.clone()
            } else {
                "（未知 panic 內容）".to_string()
            };
            let location = info
                .location()
                .map(|l| format!("{}:{}", l.file(), l.line()))
                .unwrap_or_else(|| "未知位置".to_string());
            log_step(&format!("✗ Rust panic（已攔截）：{payload} @ {location}"));
        }));
    });
}

fn runtime() -> Result<&'static tokio::runtime::Runtime, String> {
    static RT: OnceLock<Result<tokio::runtime::Runtime, String>> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|e| format!("建立 tokio runtime 失敗：{e}"))
    })
    .as_ref()
    .map_err(|e| e.clone())
}

fn set_error(msg: String) -> c_int {
    // 錯誤訊息可能含內嵌 NUL（來自伺服器回應），CString::new 會失敗；
    // 先清掉 NUL，保證 fw_last_error 永遠拿得到可讀字串。
    let sanitized: String = msg.chars().filter(|c| *c != '\0').collect();
    let c_string = CString::new(sanitized)
        .unwrap_or_else(|_| CString::new("未知錯誤").expect("static string"));
    *lock_recover(&LAST_ERROR) = Some(Box::leak(c_string.into_boxed_c_str()));
    -1
}

/// 回收 session：先 drop channel，再回收 leak 的 RemoteServerClient，
/// 之後 adapter handle、最後 remotepairing 控制連線隨 session 欄位
/// 宣告順序 drop。呼叫端須已從 SESSION 取出。
fn drop_session(session: Session) {
    // channel/adapter handle 的 drop 可能觸碰 tokio 物件（背景 I/O task
    // 清理），在 runtime context 內 drop，避免 no-reactor panic。
    let _enter = runtime().ok().map(|rt| rt.enter());
    let server = session.server;
    drop(session.client);
    if !server.is_null() {
        unsafe {
            drop(Box::from_raw(server));
        }
    }
    // _adapter_handle 在 session 其餘欄位 drop 時釋放。
}

/// 清掉現有 session（panic 後狀態可能不一致，一律丟棄重連）。
fn clear_session() {
    let taken = lock_recover(&SESSION).take();
    if let Some(session) = taken {
        // drop 本身也可能 panic，包起來不要連鎖。
        let _ = catch_unwind(AssertUnwindSafe(|| drop_session(session)));
    }
}

/// FFI 入口統一防護：panic 攔截成錯誤字串，清掉可能損壞的 session。
fn ffi_guard<F: FnOnce() -> c_int>(name: &str, body: F) -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(code) => code,
        Err(payload) => {
            let detail = if let Some(s) = payload.downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = payload.downcast_ref::<String>() {
                s.clone()
            } else {
                "未知內部錯誤".to_string()
            };
            log_step(&format!("✗ {name} 內部錯誤（panic 已攔截）：{detail}"));
            clear_session();
            set_error(format!(
                "定位後端內部錯誤（{name}）：{detail}。連線已重置，請再按一次定位；若重複發生，請到設定→手機與連線截圖連線診斷回報。"
            ))
        }
    }
}

async fn connect_inner(
    host: &str,
    port: u16,
    pairing_bytes: &[u8],
) -> Result<Session, IdeviceError> {
    log_step("Rust 步驟 1/6：解析配對檔");
    let mut pairing_file = RpPairingFile::from_bytes(pairing_bytes).map_err(|e| {
        IdeviceError::InternalError(format!("配對檔解析失敗（不是 Remote pairing 檔？）：{e}"))
    })?;

    // 1–2. remotepairing pair-verify
    log_step(&format!("Rust 步驟 2/6：TCP 連線 {host}:{port}"));
    let stream = tokio::time::timeout(
        Duration::from_secs(8),
        tokio::net::TcpStream::connect((host, port)),
    )
    .await
    .map_err(|_| {
        IdeviceError::InternalError(format!(
            "連不到 {host}:{port}，請確認 LocalDevVPN 已開啟連線"
        ))
    })??;
    let socket = RpPairingSocket::new(stream);
    let mut client_pairing = RemotePairingClient::new(socket, "FreeWay");
    log_step("Rust 步驟 3/6：pair verify（配對驗證）");
    client_pairing.attempt_pair_verify().await.map_err(|e| {
        IdeviceError::InternalError(format!(
            "配對驗證失敗（pair verify）：{e}。請確認開發者模式已開啟、配對檔是這支手機的 Remote pairing 檔"
        ))
    })?;
    client_pairing.validate_pairing(&mut pairing_file).await.map_err(|e| {
        IdeviceError::InternalError(format!(
            "配對檔驗證失敗（validate pairing）：{e}。配對檔可能不是這支手機的，請重新產生 Remote pairing 檔匯入"
        ))
    })?;

    // 3. TLS-PSK tunnel
    log_step("Rust 步驟 4/6：建立 TLS-PSK tunnel");
    let tunnel_port = client_pairing.create_tcp_listener().await.map_err(|e| {
        IdeviceError::InternalError(format!("建立 tunnel listener 失敗：{e}"))
    })?;
    if tunnel_port == 0 {
        return Err(IdeviceError::InternalError(
            "tunnel listener 回傳 port 0，無法連線".into(),
        ));
    }
    let key = client_pairing.encryption_key().to_vec();
    if key.is_empty() {
        return Err(IdeviceError::InternalError(
            "配對驗證後未取得 tunnel 金鑰，請重新匯入配對檔再試".into(),
        ));
    }
    let tunnel_stream = tokio::time::timeout(
        Duration::from_secs(8),
        tokio::net::TcpStream::connect((host, tunnel_port)),
    )
    .await
    .map_err(|_| IdeviceError::InternalError("tunnel 連線逾時".into()))??;
    let tunnel = connect_tls_psk_tunnel_native(tunnel_stream, &key)
        .await
        .map_err(|e| {
            IdeviceError::InternalError(format!("TLS-PSK tunnel 建立失敗：{e}"))
        })?;
    let info = tunnel.info.clone();

    // 4. 軟體 TCP stack → RSD
    log_step("Rust 步驟 5/6：tunnel 內連 RSD");
    // idevice 在 CDTunnel 回應缺 serverRSDPort 時給 0（tunnel.rs
    // unwrap_or(0)）；連 port 0 只會 SYN 逾時 8 秒才失敗，先擋下講清楚。
    if info.server_rsd_port == 0 {
        return Err(IdeviceError::InternalError(
            "tunnel 回傳的 RSD port 為 0，無法連開發者服務".into(),
        ));
    }
    // MTU 若為 0 或小於 IP+TCP header，MSS 會變 0，jktcp 永遠送不出
    // 資料（write_buffer_flush 直接 break），只會 stall 到總逾時。
    if info.mtu <= 60 {
        return Err(IdeviceError::InternalError(format!(
            "tunnel 回傳的 MTU 異常（{}），無法建立 TCP stack",
            info.mtu
        )));
    }
    let our_ip: IpAddr = info.client_address.parse().map_err(|e| {
        IdeviceError::InternalError(format!(
            "tunnel 回傳的 client 位址無法解析（{}）：{e}",
            info.client_address
        ))
    })?;
    let their_ip: IpAddr = info.server_address.parse().map_err(|e| {
        IdeviceError::InternalError(format!(
            "tunnel 回傳的 server 位址無法解析（{}）：{e}",
            info.server_address
        ))
    })?;
    let inner: Box<dyn ReadWrite> = Box::new(tunnel.into_inner());
    let mut adapter = idevice::tcp::adapter::Adapter::new(Box::new(inner), our_ip, their_ip);
    adapter.set_mss((info.mtu as usize).min(8192).saturating_sub(60));
    let mut handle = adapter.to_async_handle();
    let rsd_stream = handle.connect(info.server_rsd_port).await.map_err(|e| {
        IdeviceError::InternalError(format!("tunnel 內連 RSD 失敗：{e}"))
    })?;
    let mut handshake = RsdHandshake::new(rsd_stream).await.map_err(|e| {
        IdeviceError::InternalError(format!("RSD handshake 失敗：{e}"))
    })?;

    // 5–6. DVT location simulation channel
    log_step("Rust 步驟 6/6：連開發者定位服務（dtservicehub）");
    let mut server =
        RemoteServerClient::<Box<dyn ReadWrite>>::connect_rsd(&mut handle, &mut handshake)
            .await
            .map_err(|e| {
                IdeviceError::InternalError(format!(
                    "連開發者定位服務（dtservicehub）失敗：{e}。請確認開發者模式已開啟"
                ))
            })?;
    // tools/location_simulation.rs 在開 channel 前先讀一則訊息；
    // 加逾時，沒訊息也不能卡住整條連線。
    let _ = tokio::time::timeout(Duration::from_secs(5), server.read_message(0)).await;
    let server_ptr = Box::into_raw(Box::new(server));
    // 回收 guard：LocationSimulationClient::new 失敗、panic 或被外層
    // 30 秒 timeout 取消時，都要回收 leak 的 server。舊版只在 Err 時
    // 回收，取消/panic 時 server 與其 reader task、tunnel stream
    // 永久 leak，舊 DTX 連線還活著干擾下一次重連。
    struct ServerReclaim(*mut RemoteServerClient<Box<dyn ReadWrite>>);
    impl Drop for ServerReclaim {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { drop(Box::from_raw(self.0)) };
            }
        }
    }
    let mut reclaim = ServerReclaim(server_ptr);
    let server_ref: &'static mut RemoteServerClient<Box<dyn ReadWrite>> =
        unsafe { &mut *server_ptr };
    let client = LocationSimulationClient::new(server_ref)
        .await
        .map_err(|e| {
            IdeviceError::InternalError(format!("開啟定位模擬 channel 失敗：{e}"))
        })?;
    // channel 已開啟，server 所有權移交 Session，guard 解除。
    reclaim.0 = std::ptr::null_mut();
    log_step("✓ Rust 連線完成（定位模擬 channel 已開啟）");
    Ok(Session {
        client,
        server: server_ptr,
        _adapter_handle: handle,
        _pairing_client: client_pairing,
    })
}

/// 設定步驟 log 檔路徑（Swift 端傳入 App 容器內路徑）。
/// 之後每步連線進度同步寫入，閃退重開後設定頁可讀。
#[no_mangle]
pub extern "C" fn fw_set_step_log_path(path: *const c_char) -> c_int {
    ffi_guard("fw_set_step_log_path", || {
        if path.is_null() {
            *lock_recover(&STEP_LOG_PATH) = None;
            return 0;
        }
        match unsafe { CStr::from_ptr(path) }.to_str() {
            Ok(p) if !p.is_empty() => {
                *lock_recover(&STEP_LOG_PATH) = Some(PathBuf::from(p));
                0
            }
            _ => set_error("步驟 log 路徑無效".into()),
        }
    })
}

/// 連線到 remotepairing 服務並開啟定位模擬 channel。
/// host/port：LocalDevVPN 開啟時為 "10.7.0.1" / Bonjour 找到的 port。
/// pairing：Remote pairing plist 原始 bytes。
#[no_mangle]
pub extern "C" fn fw_connect(
    host: *const c_char,
    port: u16,
    pairing: *const u8,
    pairing_len: usize,
) -> c_int {
    ffi_guard("fw_connect", || {
        if host.is_null() || pairing.is_null() || pairing_len == 0 {
            return set_error("參數錯誤：host 或配對檔為空".into());
        }
        if port == 0 {
            return set_error("參數錯誤：port 為 0".into());
        }
        // 配對檔是小型 plist；異常大的長度代表傳遞錯誤，拒絕避免越界讀取。
        if pairing_len > 1_000_000 {
            return set_error("參數錯誤：配對檔大小異常".into());
        }
        let host = match unsafe { CStr::from_ptr(host) }.to_str() {
            Ok(h) if !h.is_empty() => h.to_string(),
            _ => return set_error("host 不是有效 UTF-8 或為空".into()),
        };
        let pairing_bytes =
            unsafe { std::slice::from_raw_parts(pairing, pairing_len) }.to_vec();

        // 已連線先斷開，避免兩條 channel 互相干擾。
        clear_session();

        let rt = match runtime() {
            Ok(rt) => rt,
            Err(e) => return set_error(e),
        };
        log_step(&format!("Rust fw_connect 開始（FWBUILD-20261221E，{host}:{port}）"));
        // 整條連線流程加總逾時：任一步 stall 都不能讓 UI 永遠卡在連線中。
        // timeout/Sleep 必須在 runtime context 內建立，否則 panic
        // （there is no reactor running），故包進 async block。
        let connect_result = rt.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(30),
                connect_inner(&host, port, &pairing_bytes),
            )
            .await
        });
        match connect_result {
            Err(_) => {
                log_step("✗ Rust 連線逾時（30 秒）");
                set_error(
                    "連線逾時：請確認 LocalDevVPN 已連線、開發者模式已開啟、配對檔正確"
                        .into(),
                )
            }
            Ok(Err(e)) => {
                log_step(&format!("✗ Rust 連線失敗：{e}"));
                set_error(format!("連線失敗：{e}"))
            }
            Ok(Ok(session)) => {
                *lock_recover(&SESSION) = Some(session);
                0
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn fw_set_location(latitude: c_double, longitude: c_double) -> c_int {
    ffi_guard("fw_set_location", || {
        if !latitude.is_finite()
            || !longitude.is_finite()
            || !(-90.0..=90.0).contains(&latitude)
            || !(-180.0..=180.0).contains(&longitude)
        {
            return set_error(format!(
                "座標超出範圍：{latitude}, {longitude}"
            ));
        }
        let rt = match runtime() {
            Ok(rt) => rt,
            Err(e) => return set_error(e),
        };
        let mut slot = lock_recover(&SESSION);
        match slot.as_mut() {
            Some(session) => {
                log_step(&format!("Rust 送出座標 {latitude}, {longitude}"));
                match rt.block_on(async {
                    tokio::time::timeout(
                        Duration::from_secs(10),
                        session.client.set(latitude, longitude),
                    )
                    .await
                }) {
                    Ok(Ok(())) => {
                        log_step("✓ Rust 座標已送出");
                        0
                    }
                    Ok(Err(e)) => {
                        log_step(&format!("✗ Rust 送出座標失敗：{e}"));
                        set_error(format!("送出座標失敗：{e}"))
                    }
                    Err(_) => {
                        log_step("✗ Rust 送出座標逾時");
                        set_error("送出座標逾時，連線可能已中斷".into())
                    }
                }
            }
            None => set_error("尚未連線到定位服務".into()),
        }
    })
}

#[no_mangle]
pub extern "C" fn fw_clear_location() -> c_int {
    ffi_guard("fw_clear_location", || {
        let rt = match runtime() {
            Ok(rt) => rt,
            Err(e) => return set_error(e),
        };
        let mut slot = lock_recover(&SESSION);
        match slot.as_mut() {
            Some(session) => match rt.block_on(async {
                tokio::time::timeout(Duration::from_secs(10), session.client.clear()).await
            }) {
                Ok(Ok(())) => 0,
                Ok(Err(e)) => set_error(format!("清除模擬定位失敗：{e}")),
                Err(_) => set_error("清除模擬定位逾時，連線可能已中斷".into()),
            },
            None => set_error("尚未連線到定位服務".into()),
        }
    })
}

#[no_mangle]
pub extern "C" fn fw_disconnect() -> c_int {
    ffi_guard("fw_disconnect", || {
        clear_session();
        log_step("Rust 已斷線");
        0
    })
}

#[no_mangle]
pub extern "C" fn fw_is_connected() -> c_int {
    // 不包 ffi_guard：查詢不該清 session；panic 時回 0。
    match catch_unwind(AssertUnwindSafe(|| lock_recover(&SESSION).is_some())) {
        Ok(true) => 1,
        _ => 0,
    }
}

/// 最近一次錯誤訊息（UTF-8 C 字串，指向內部緩衝，不要 free）。
#[no_mangle]
pub extern "C" fn fw_last_error() -> *const c_char {
    // 指標在下一次 set_error 前有效；Swift 端立即複製成 String。
    match catch_unwind(AssertUnwindSafe(|| {
        let slot = lock_recover(&LAST_ERROR);
        match slot.as_ref() {
            Some(s) => s.as_ptr(),
            None => b"\0".as_ptr() as *const c_char,
        }
    })) {
        Ok(ptr) => ptr,
        Err(_) => b"\0".as_ptr() as *const c_char,
    }
}
