// FreeWay idevice FFI — 手寫 C header，與 rust/src/lib.rs 對應。
// 所有函式回傳 0 成功、非 0 失敗；失敗原因用 fw_last_error() 取得（UTF-8，
// 指向內部緩衝，下一次呼叫前有效，不要 free）。
#ifndef FREEWAY_IDEVICE_H
#define FREEWAY_IDEVICE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// 連線：host/port 為 remotepairing 服務位址（LocalDevVPN 開啟時
// 10.7.0.1:49152）；pairing 為 Remote pairing plist 的原始 bytes。
int32_t fw_connect(const char *host, uint16_t port,
                   const uint8_t *pairing, uintptr_t pairing_len);
int32_t fw_set_location(double latitude, double longitude);
int32_t fw_clear_location(void);
int32_t fw_disconnect(void);
int32_t fw_is_connected(void);
// 設定步驟 log 檔路徑：Rust 每步連線進度同步寫入，閃退重開後可讀。
// path 為 NULL 時停用。回傳 0 成功。
int32_t fw_set_step_log_path(const char *path);
const char *fw_last_error(void);

#ifdef __cplusplus
}
#endif
#endif
