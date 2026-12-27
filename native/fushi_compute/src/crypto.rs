//! `ffc_crypto_*`：AES 解密内核（AACS 蓝光内容解密 / HLS AES-128 分片解密）。
//!
//! 取代原先 pointycastle 的纯 Dart 实现（Dart 侧已删，不保留回退）。AES 用 RustCrypto
//! `aes`（x86 运行时检测 AES-NI，aarch64 用 ARMv8 AES 指令，其它退回常数时间软件实现），
//! CBC 用 `cbc`。输出与原 Dart 实现逐字节一致，由
//! packages/fushi_compute/test/crypto/ 的固定向量钉死。
//!
//! 子模块：`aacs`（蓝光 AACS 内容解密，cargo 特性 `aacs`，iOS 伞形库不编）、[sync_xor]（云同步「防扫盘」XOR 混淆）、[ecdsa]（P-256 ECDSA/SHA-256，
//! RFC 6979 确定性 k）。
//!
//! 返回码在 [crate::status] 之外另有本域的：
//! - [status::P256_SIGNATURE_INVALID]：验签不通过。

#[cfg(feature = "aacs")]
pub mod aacs;
pub mod ecdsa;
pub mod sync_xor;

use aes::cipher::{
    BlockDecrypt, BlockDecryptMut, BlockEncrypt, KeyInit, KeyIvInit,
    block_padding::{NoPadding, Pkcs7},
};
use aes::{Aes128, Aes192, Aes256};

use crate::{guard, status};

// aes 0.8 在 aarch64 上只有带 `--cfg aes_armv8` 才编进 ARMv8 AES 指令，否则静默退回软件实现
// （A55 实测 655 → 54 MB/s，AACS 蓝光直放跟不上码率）。cfg 由 .cargo/config.toml 按工作目录
// 生效，从别的目录构建或设了 RUSTFLAGS / CARGO_ENCODED_RUSTFLAGS 就丢——这里把丢 cfg 变成
// 构建失败，不让它静默变慢。确实要软件实现时显式传 `--cfg aes_force_soft`。
#[cfg(all(target_arch = "aarch64", not(aes_armv8), not(aes_force_soft)))]
compile_error!(concat!(
    "fushi_compute: aarch64 build without `--cfg aes_armv8` would silently fall back to ",
    "software AES. Build from native/fushi_compute (or native/fushi_ios_umbrella) so its ",
    ".cargo/config.toml applies, or add `--cfg aes_armv8` to RUSTFLAGS / ",
    "CARGO_ENCODED_RUSTFLAGS (or `--cfg aes_force_soft` to opt into software AES)."
));

/// AES-128 ECB 原地解 `len` 字节（16 的倍数）。AACS unit key 表解密用。
///
/// # Safety
/// `key` 16 字节可读；`data` 至少 `len` 字节可读写。
#[no_mangle]
pub unsafe extern "C" fn ffc_crypto_aes128_ecb_decrypt(
    key: *const u8,
    data: *mut u8,
    len: usize,
) -> i32 {
    guard(|| {
        if key.is_null() || (data.is_null() && len != 0) {
            return status::NULL_ARGUMENT;
        }
        if len % 16 != 0 {
            return status::INVALID_ARGUMENT;
        }
        let key: &[u8; 16] = &*(key as *const [u8; 16]);
        let aes = Aes128::new(key.into());
        if len > 0 {
            for block in std::slice::from_raw_parts_mut(data, len).chunks_exact_mut(16) {
                aes.decrypt_block(block.into());
            }
        }
        status::OK
    })
}

/// AES-128 ECB 原地加 `len` 字节（16 的倍数，填充由调用方做）。AniDB UDP API 的
/// `ENCRYPT` 会话用它加密每个请求包（key = MD5(UDP API Key + salt)）。
///
/// # Safety
/// `key` 16 字节可读；`data` 至少 `len` 字节可读写。
#[no_mangle]
pub unsafe extern "C" fn ffc_crypto_aes128_ecb_encrypt(
    key: *const u8,
    data: *mut u8,
    len: usize,
) -> i32 {
    guard(|| {
        if key.is_null() || (data.is_null() && len != 0) {
            return status::NULL_ARGUMENT;
        }
        if len % 16 != 0 {
            return status::INVALID_ARGUMENT;
        }
        let key: &[u8; 16] = &*(key as *const [u8; 16]);
        let aes = Aes128::new(key.into());
        if len > 0 {
            for block in std::slice::from_raw_parts_mut(data, len).chunks_exact_mut(16) {
                aes.encrypt_block(block.into());
            }
        }
        status::OK
    })
}

macro_rules! cbc_pkcs7 {
    ($cipher:ty, $key:expr, $iv:expr, $data:expr) => {
        cbc::Decryptor::<$cipher>::new_from_slices($key, $iv)
            .ok()
            .and_then(|d| d.decrypt_padded_mut::<Pkcs7>($data).ok())
            .map(|plain| plain.len())
    };
}

/// AES-CBC + PKCS7 原地解一个 HLS 分片：`data`（`len` 字节，16 的正整数倍）解完后前
/// `*out_len` 字节是明文。key 长度 16 / 24 / 32（AES-128/192/256）。
///
/// 返回 [status::INVALID_ARGUMENT]：key / 长度非法；[status::BAD_INPUT]：填充非法
/// （此时 `data` 内容未定义）。
///
/// # Safety
/// `key` `key_len` 字节、`iv` 16 字节可读；`data` `len` 字节可读写；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn ffc_crypto_aes_cbc_pkcs7_decrypt(
    key: *const u8,
    key_len: usize,
    iv: *const u8,
    data: *mut u8,
    len: usize,
    out_len: *mut usize,
) -> i32 {
    guard(|| {
        if key.is_null() || iv.is_null() || data.is_null() || out_len.is_null() {
            return status::NULL_ARGUMENT;
        }
        *out_len = 0;
        if len == 0 || len % 16 != 0 {
            return status::INVALID_ARGUMENT;
        }
        let key = std::slice::from_raw_parts(key, key_len);
        let iv: &[u8; 16] = &*(iv as *const [u8; 16]);
        let data = std::slice::from_raw_parts_mut(data, len);
        let plain = match key_len {
            16 => cbc_pkcs7!(Aes128, key, iv, data),
            24 => cbc_pkcs7!(Aes192, key, iv, data),
            32 => cbc_pkcs7!(Aes256, key, iv, data),
            _ => return status::INVALID_ARGUMENT,
        };
        match plain {
            Some(n) => {
                *out_len = n;
                status::OK
            }
            None => status::BAD_INPUT,
        }
    })
}

/// AES-CBC 原地加密（不填充；`len` 为 16 的倍数，key 16 / 24 / 32 字节）。
/// 生产路径只解密；这个给测试造密文（仓库不再依赖 pointycastle）。
///
/// # Safety
/// `key` `key_len` 字节、`iv` 16 字节可读；`data` `len` 字节可读写。
#[no_mangle]
pub unsafe extern "C" fn ffc_crypto_aes_cbc_encrypt(
    key: *const u8,
    key_len: usize,
    iv: *const u8,
    data: *mut u8,
    len: usize,
) -> i32 {
    guard(|| {
        use aes::cipher::BlockEncryptMut;

        if key.is_null() || iv.is_null() || (data.is_null() && len != 0) {
            return status::NULL_ARGUMENT;
        }
        if len % 16 != 0 {
            return status::INVALID_ARGUMENT;
        }
        if len == 0 {
            return status::OK;
        }
        let key = std::slice::from_raw_parts(key, key_len);
        let iv = std::slice::from_raw_parts(iv, 16);
        let data = std::slice::from_raw_parts_mut(data, len);
        macro_rules! enc {
            ($c:ty) => {
                cbc::Encryptor::<$c>::new_from_slices(key, iv)
                    .map(|e| {
                        let _ = e.encrypt_padded_mut::<NoPadding>(data, len);
                    })
                    .is_ok()
            };
        }
        let ok = match key_len {
            16 => enc!(Aes128),
            24 => enc!(Aes192),
            32 => enc!(Aes256),
            _ => false,
        };
        if ok {
            status::OK
        } else {
            status::INVALID_ARGUMENT
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use aes::cipher::BlockEncryptMut;

    /// FIPS-197 附录 C.1 的 AES-128 向量；加密后再用既有的解密入口解回原文。
    #[test]
    fn ecb_encrypt_matches_fips197_and_round_trips() {
        let key: [u8; 16] = std::array::from_fn(|i| i as u8);
        let plain: [u8; 16] = std::array::from_fn(|i| (i as u8) * 0x11);
        let mut data = [plain, plain].concat();
        let code = unsafe { ffc_crypto_aes128_ecb_encrypt(key.as_ptr(), data.as_mut_ptr(), 32) };
        assert_eq!(code, status::OK);
        let expected: [u8; 16] = [
            0x69, 0xc4, 0xe0, 0xd8, 0x6a, 0x7b, 0x04, 0x30, 0xd8, 0xcd, 0xb7, 0x80, 0x70, 0xb4,
            0xc5, 0x5a,
        ];
        assert_eq!(data[..16], expected);
        assert_eq!(data[16..], expected, "ECB：相同明文块得相同密文块");
        let code = unsafe { ffc_crypto_aes128_ecb_decrypt(key.as_ptr(), data.as_mut_ptr(), 32) };
        assert_eq!(code, status::OK);
        assert_eq!(data, [plain, plain].concat());
        let mut odd = [0u8; 15];
        let code = unsafe { ffc_crypto_aes128_ecb_encrypt(key.as_ptr(), odd.as_mut_ptr(), 15) };
        assert_eq!(code, status::INVALID_ARGUMENT);
    }

    #[test]
    fn hls_rejects_bad_padding() {
        let key = [5u8; 16];
        let iv = [6u8; 16];
        let mut data = vec![0u8; 32];
        cbc::Encryptor::<Aes128>::new((&key).into(), (&iv).into())
            .encrypt_padded_mut::<NoPadding>(&mut data, 32)
            .unwrap();
        let mut n = 0usize;
        let code = unsafe {
            ffc_crypto_aes_cbc_pkcs7_decrypt(
                key.as_ptr(),
                16,
                iv.as_ptr(),
                data.as_mut_ptr(),
                32,
                &mut n,
            )
        };
        assert_eq!(code, status::BAD_INPUT);
    }
}
