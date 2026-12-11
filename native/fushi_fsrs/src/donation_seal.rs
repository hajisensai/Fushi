//! 捐赠内容的设备端加密（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）。
//!
//! 捐赠内容（卡片的词 + 查词事件，gzip 压缩的列存 JSON，Dart 侧 `encodeSrsDonationContent` 生成）在上传前
//! 加密成标准 age 文件（`age-encryption.org/v1`，二进制、不 armor），收件人是训练账户生成的 X25519 公钥
//! （`age1…`，app 内常量）。Worker 与 R2 只见密文，私钥只在训练账户的 DPAPI 下（spec「D」），训练端用 pyrage 解。
//!
//! 只有加密：设备端从不解密捐赠内容，库里也就不带任何解密入口（测试里用 age 的 `Identity` 解回来对拍）。
//! 收件人只认 X25519（`age1` + bech32）：后量子混合收件人 / ssh / 插件都不开（Cargo.toml 只开 `legacy` 特性），
//! 训练端的 pyrage 与 age 参考实现都能解这种文件。
//!
//! age 0.13 把经典 X25519 收件人标成 deprecated（建议换后量子混合收件人 `age::pq`）。这里刻意仍用 X25519：
//! 收件人格式是 spec「C」与训练端（tool/rwkv_train 的 identity.py / pyrage）共同的契约，换后量子要两边同改、
//! 重新生成训练账户的密钥，属于格式升级，不在这里悄悄换。所以本模块整体放行 deprecated。
#![allow(deprecated)]

use std::io::Write;
use std::iter;
use std::str::FromStr;

/// 加密失败的原因（C 入口的状态码见 `lib.rs` `ffsrs_age_encrypt`）。
#[derive(Debug, PartialEq, Eq)]
pub enum SealError {
    /// 收件人不是合法的 X25519 age 公钥（`age1…`）。
    BadRecipient(String),
    /// age 加密本身失败（写入内存缓冲，实际不会发生；照实报出，不吞）。
    Encrypt(String),
}

impl std::fmt::Display for SealError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SealError::BadRecipient(e) => write!(f, "bad age recipient: {e}"),
            SealError::Encrypt(e) => write!(f, "age encryption failed: {e}"),
        }
    }
}

/// 解析 X25519 收件人（`age1…`，前后空白不算）。
pub fn parse_recipient(recipient: &str) -> Result<age::x25519::Recipient, SealError> {
    age::x25519::Recipient::from_str(recipient.trim()).map_err(|e| SealError::BadRecipient(e.to_string()))
}

/// 把 [plain] 加密给 [recipient]，回完整的 age 文件字节（头 + 载荷）。每次调用随机生成文件密钥与临时密钥对，
/// 同一份明文两次加密的密文不同。
pub fn seal(recipient: &str, plain: &[u8]) -> Result<Vec<u8>, SealError> {
    let r = parse_recipient(recipient)?;
    let encryptor = age::Encryptor::with_recipients(iter::once(&r as &dyn age::Recipient))
        .map_err(|e| SealError::Encrypt(e.to_string()))?;
    // 头约 200 字节，载荷每 64 KiB 一块多 16 字节标签。
    let mut out = Vec::with_capacity(plain.len() + plain.len() / 4096 + 512);
    let mut w = encryptor.wrap_output(&mut out).map_err(|e| SealError::Encrypt(e.to_string()))?;
    w.write_all(plain).map_err(|e| SealError::Encrypt(e.to_string()))?;
    w.finish().map_err(|e| SealError::Encrypt(e.to_string()))?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Read;

    fn open(identity: &age::x25519::Identity, sealed: &[u8]) -> Vec<u8> {
        let d = age::Decryptor::new(sealed).expect("age header");
        let mut r = d.decrypt(iter::once(identity as &dyn age::Identity)).expect("decrypt");
        let mut out = Vec::new();
        r.read_to_end(&mut out).expect("payload");
        out
    }

    #[test]
    fn round_trips_through_the_matching_identity() {
        let id = age::x25519::Identity::generate();
        let recipient = id.to_public().to_string();
        assert!(recipient.starts_with("age1"));
        // 跨越多个 64 KiB 载荷块，最后一块不满。
        let plain: Vec<u8> = (0..200_003u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8).collect();
        let sealed = seal(&recipient, &plain).unwrap();
        assert!(sealed.starts_with(b"age-encryption.org/v1\n"));
        assert!(sealed.len() > plain.len());
        assert_eq!(open(&id, &sealed), plain);
        // 空明文也是合法的 age 文件。
        assert_eq!(open(&id, &seal(&recipient, b"").unwrap()), Vec::<u8>::new());
    }

    #[test]
    fn surrounding_whitespace_in_the_recipient_is_ignored() {
        let id = age::x25519::Identity::generate();
        let recipient = format!("  {}\n", id.to_public());
        assert_eq!(open(&id, &seal(&recipient, b"x").unwrap()), b"x");
    }

    #[test]
    fn each_seal_uses_fresh_keys() {
        let id = age::x25519::Identity::generate();
        let r = id.to_public().to_string();
        assert_ne!(seal(&r, b"same").unwrap(), seal(&r, b"same").unwrap());
    }

    #[test]
    fn another_identity_cannot_open_it() {
        let id = age::x25519::Identity::generate();
        let other = age::x25519::Identity::generate();
        let sealed = seal(&id.to_public().to_string(), b"secret").unwrap();
        let d = age::Decryptor::new(&sealed[..]).unwrap();
        assert!(d.decrypt(iter::once(&other as &dyn age::Identity)).is_err());
    }

    #[test]
    fn rejects_anything_but_an_x25519_recipient() {
        for bad in ["", "age1", "AGE-SECRET-KEY-1QQQ", "ssh-ed25519 AAAA", "age1notbech32!!"] {
            assert!(matches!(seal(bad, b"x"), Err(SealError::BadRecipient(_))), "{bad}");
        }
        // 私钥串不能当收件人用（防止误把私钥写进 app 常量还照常加密）。
        let secret = age::x25519::Identity::generate().to_string();
        use age::secrecy::ExposeSecret;
        assert!(matches!(seal(secret.expose_secret(), b"x"), Err(SealError::BadRecipient(_))));
    }
}
