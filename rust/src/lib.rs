// FreeWay 定位模擬後端 FFI（idevice 0.1.68）。
//
// 連線流程（依 idevice 原始碼與 tools/location_simulation.rs 查證）：
//   1. TCP 連到 remotepairing 服務（LocalDevVPN 開啟時 10.7.0.1:49152；
//      iOS 不允許 App 直接連自己裝置的服務位址，必須經 LocalDevVPN 的
//      packet tunnel 把封包繞回本機，免費簽名拿不到 packet-tunnel
//      entitlement，所以不能內建 tunnel，改用外部 LocalDevVPN App）
//   2. RemotePairingClient::attempt_pair_verify + validate_pairing（配對檔）
//   3. create_tcp_listener 取得 tunnel port，連過去做 TLS-PSK + CDTunnel
//   4. jktcp 軟體 TCP stack（tunnel_tcp_stack）連 RSD port
//   5. RsdHandshake → RemoteServerClient（com.apple.instruments.dtservicehub）
//   6. LocationSimulationClient set/clear（連線必須保持，斷線即還原定位）

use std::ffi::{CStr, CString};
use std::net::IpAddr;
use std::os::raw::{c_char, c_double, c_int};
use std::sync::Mutex;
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
    // 'static 參照，disconnect 時回收（見 fw_disconnect）。
    client: LocationSimulationClient<'static, Box<dyn ReadWrite>>,
    server: *mut RemoteServerClient<Box<dyn ReadWrite>>,
    // jktcp AdapterHandle 必須跟 session 同壽命：它的背景 I/O task
    // 在最後一個 handle drop 時結束，tunnel 封包就沒人處理，
    // 座標送不出去。舊版 handle 在 connect_inner 結束就 drop。
    _adapter_handle: idevice::tcp::handle::AdapterHandle,
}

// Session 只在全域 Mutex 保護下、且只在 tokio runtime 的 block_on 內使用。
unsafe impl Send for Session {}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);
static LAST_ERROR: Mutex<Option<CString>> = Mutex::new(None);

fn runtime() -> &'static tokio::runtime::Runtime {
    use std::sync::OnceLock;
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("tokio runtime")
    })
}

fn set_error(msg: String) -> c_int {
    if let Ok(mut slot) = LAST_ERROR.lock() {
        *slot = CString::new(msg).ok();
    }
    -1
}

async fn connect_inner(
    host: &str,
    port: u16,
    pairing_bytes: &[u8],
) -> Result<Session, IdeviceError> {
    let mut pairing_file = RpPairingFile::from_bytes(pairing_bytes).map_err(|e| {
        IdeviceError::InternalError(format!("配對檔解析失敗（不是 Remote pairing 檔？）：{e}"))
    })?;

    // 1–2. remotepairing pair-verify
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
    let mut client = RemotePairingClient::new(socket, "FreeWay");
    client.attempt_pair_verify().await.map_err(|e| {
        IdeviceError::InternalError(format!(
            "配對驗證失敗（pair verify）：{e}。請確認開發者模式已開啟、配對檔是這支手機的 Remote pairing 檔"
        ))
    })?;
    client.validate_pairing(&mut pairing_file).await.map_err(|e| {
        IdeviceError::InternalError(format!(
            "配對檔驗證失敗（validate pairing）：{e}。配對檔可能不是這支手機的，請重新產生 Remote pairing 檔匯入"
        ))
    })?;

    // 3. TLS-PSK tunnel
    let tunnel_port = client.create_tcp_listener().await.map_err(|e| {
        IdeviceError::InternalError(format!("建立 tunnel listener 失敗：{e}"))
    })?;
    let key = client.encryption_key().to_vec();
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
    let our_ip: IpAddr = info.client_address.parse()?;
    let their_ip: IpAddr = info.server_address.parse()?;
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
    let server_ref: &'static mut RemoteServerClient<Box<dyn ReadWrite>> =
        unsafe { &mut *server_ptr };
    let client = match LocationSimulationClient::new(server_ref).await {
        Ok(c) => c,
        Err(e) => {
            // channel 開啟失敗要回收 leak 的 server，避免舊連線干擾重連。
            unsafe { drop(Box::from_raw(server_ptr)) };
            return Err(IdeviceError::InternalError(format!(
                "開啟定位模擬 channel 失敗：{e}"
            )));
        }
    };
    Ok(Session {
        client,
        server: server_ptr,
        _adapter_handle: handle,
    })
}

/// 連線到 remotepairing 服務並開啟定位模擬 channel。
/// host/port：LocalDevVPN 開啟時為 "10.7.0.1" / 49152。
/// pairing：Remote pairing plist 原始 bytes。
#[no_mangle]
pub extern "C" fn fw_connect(
    host: *const c_char,
    port: u16,
    pairing: *const u8,
    pairing_len: usize,
) -> c_int {
    if host.is_null() || pairing.is_null() || pairing_len == 0 {
        return set_error("參數錯誤：host 或配對檔為空".into());
    }
    let host = match unsafe { CStr::from_ptr(host) }.to_str() {
        Ok(h) => h.to_string(),
        Err(_) => return set_error("host 不是有效 UTF-8".into()),
    };
    let pairing_bytes = unsafe { std::slice::from_raw_parts(pairing, pairing_len) }.to_vec();

    // 已連線先斷開，避免兩條 channel 互相干擾。
    let _ = fw_disconnect();

    // 整條連線流程加總逾時：任一步 stall 都不能讓 UI 永遠卡在連線中。
    let connect_result = runtime().block_on(tokio::time::timeout(
        Duration::from_secs(30),
        connect_inner(&host, port, &pairing_bytes),
    ));
    match connect_result {
        Err(_) => set_error(
            "連線逾時：請確認 LocalDevVPN 已連線、開發者模式已開啟、配對檔正確"
                .into(),
        ),
        Ok(Err(e)) => set_error(format!("連線失敗：{e}")),
        Ok(Ok(session)) => {
            if let Ok(mut slot) = SESSION.lock() {
                *slot = Some(session);
            }
            0
        }
    }
}

#[no_mangle]
pub extern "C" fn fw_set_location(latitude: c_double, longitude: c_double) -> c_int {
    let mut slot = match SESSION.lock() {
        Ok(s) => s,
        Err(_) => return set_error("內部狀態鎖定失敗".into()),
    };
    match slot.as_mut() {
        Some(session) => match runtime().block_on(tokio::time::timeout(
            Duration::from_secs(10),
            session.client.set(latitude, longitude),
        )) {
            Ok(Ok(())) => 0,
            Ok(Err(e)) => set_error(format!("送出座標失敗：{e}")),
            Err(_) => set_error("送出座標逾時，連線可能已中斷".into()),
        },
        None => set_error("尚未連線到定位服務".into()),
    }
}

#[no_mangle]
pub extern "C" fn fw_clear_location() -> c_int {
    let mut slot = match SESSION.lock() {
        Ok(s) => s,
        Err(_) => return set_error("內部狀態鎖定失敗".into()),
    };
    match slot.as_mut() {
        Some(session) => match runtime().block_on(tokio::time::timeout(
            Duration::from_secs(10),
            session.client.clear(),
        )) {
            Ok(Ok(())) => 0,
            Ok(Err(e)) => set_error(format!("清除模擬定位失敗：{e}")),
            Err(_) => set_error("清除模擬定位逾時，連線可能已中斷".into()),
        },
        None => set_error("尚未連線到定位服務".into()),
    }
}

#[no_mangle]
pub extern "C" fn fw_disconnect() -> c_int {
    if let Ok(mut slot) = SESSION.lock() {
        if let Some(session) = slot.take() {
            // 先 drop channel，再回收 leak 的 RemoteServerClient。
            let server = session.server;
            drop(session.client);
            unsafe {
                drop(Box::from_raw(server));
            }
        }
    }
    0
}

#[no_mangle]
pub extern "C" fn fw_is_connected() -> c_int {
    match SESSION.lock() {
        Ok(slot) => {
            if slot.is_some() {
                1
            } else {
                0
            }
        }
        Err(_) => 0,
    }
}

/// 最近一次錯誤訊息（UTF-8 C 字串，指向內部緩衝，不要 free）。
#[no_mangle]
pub extern "C" fn fw_last_error() -> *const c_char {
    match LAST_ERROR.lock() {
        Ok(slot) => match slot.as_ref() {
            Some(s) => s.as_ptr(),
            None => b"\0".as_ptr() as *const c_char,
        },
        Err(_) => b"\0".as_ptr() as *const c_char,
    }
}
