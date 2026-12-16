//! 捐赠内容的设备端加密（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）。
//!
//! 捐赠内容（卡片的词 + 查词事件，gzip 压缩的列存 JSON，Dart 侧 `encodeSrsDonationContent` 生成）在上传前
//! 加密成标准 age 文件（`age-encryption.org/v1`，二进制、不 armor），收件人是训练账户生成的原生后量子混合公钥
//! （`age1pq1…`，ML-KEM-768 + X25519，app 内常量）。Worker 与 R2 只见密文，私钥只在训练账户的 DPAPI 下（spec「D」）。
//!
//! 只有加密：设备端从不解密捐赠内容，库里也就不带任何解密入口（测试里用 age 的 `Identity` 解回来对拍）。
//!
//! 收件人只认一种：`age::pq::Recipient`（C2SP age 规范的 `mlkem768x25519` stanza，age >= 1.3 的 Go 参考实现、
//! `age-keygen` 默认生成的就是它；与 age v1.4.0 CLI 的互通由 `#[ignore]` 测试 `decrypts_with_the_age_cli` 实测）。
//! X25519（`age1…`）、tag / tagpq、ssh、插件收件人一律拒收：捐赠内容是长期存放的数据，经典收件人会被「先存后解」，
//! 而接受第二种收件人就等于留一条降级路径。Cargo.toml 关掉了 age 的 `legacy` 特性，经典收件人的加密在编译期就不存在。

use std::io::Write;
use std::iter;
use std::str::FromStr;

/// 加密失败的原因（C 入口的状态码见 `lib.rs` `ffsrs_age_encrypt`）。
#[derive(Debug, PartialEq, Eq)]
pub enum SealError {
    /// 收件人不是合法的原生后量子 age 公钥（`age1pq1…`）。
    BadRecipient(String),
    /// age 加密本身失败（写入内存缓冲，实际不会发生；照实报出，不吞）。
    Encrypt(String),
}

impl std::fmt::Display for SealError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SealError::BadRecipient(e) => write!(
                f,
                "bad age recipient (need a post-quantum age1pq1… key): {e}"
            ),
            SealError::Encrypt(e) => write!(f, "age encryption failed: {e}"),
        }
    }
}

/// 解析后量子收件人（`age1pq1…`，前后空白不算；HRP 必须小写，与 age 参考实现一致）。
pub fn parse_recipient(recipient: &str) -> Result<age::pq::Recipient, SealError> {
    age::pq::Recipient::from_str(recipient.trim())
        .map_err(|e| SealError::BadRecipient(e.to_string()))
}

/// 把 [plain] 加密给 [recipient]，回完整的 age 文件字节（头 + 载荷）。每次调用随机生成文件密钥与封装密钥，
/// 同一份明文两次加密的密文不同。
pub fn seal(recipient: &str, plain: &[u8]) -> Result<Vec<u8>, SealError> {
    let r = parse_recipient(recipient)?;
    let encryptor = age::Encryptor::with_recipients(iter::once(&r as &dyn age::Recipient))
        .map_err(|e| SealError::Encrypt(e.to_string()))?;
    // 头约 1.6 KB（ML-KEM-768 封装 1088 字节，base64 后），载荷每 64 KiB 一块多 16 字节标签。
    let mut out = Vec::with_capacity(plain.len() + plain.len() / 4096 + 2048);
    let mut w = encryptor
        .wrap_output(&mut out)
        .map_err(|e| SealError::Encrypt(e.to_string()))?;
    w.write_all(plain)
        .map_err(|e| SealError::Encrypt(e.to_string()))?;
    w.finish().map_err(|e| SealError::Encrypt(e.to_string()))?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use age::secrecy::ExposeSecret;
    use std::io::Read;

    /// age 规范示例里的 X25519 收件人（合法的经典公钥）。
    const X25519_RECIPIENT: &str = "age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p";
    /// 插件收件人形状（`age1<插件名>1…`，这里是 yubikey 插件）。
    const PLUGIN_RECIPIENT: &str =
        "age1yubikey1q2w7u3vpya839jxxuq8g0sedh3d740d4xvn639sqhr95ejj8vu3hyfumptt";

    fn open(identity: &age::pq::Identity, sealed: &[u8]) -> Vec<u8> {
        let d = age::Decryptor::new(sealed).expect("age header");
        let mut r = d
            .decrypt(iter::once(identity as &dyn age::Identity))
            .expect("decrypt");
        let mut out = Vec::new();
        r.read_to_end(&mut out).expect("payload");
        out
    }

    /// 文件头里的 stanza 行（`-> <类型> …`）。
    fn stanza_lines(sealed: &[u8]) -> Vec<String> {
        let head_end = sealed
            .windows(4)
            .position(|w| w == b"\n---")
            .expect("header MAC line");
        String::from_utf8(sealed[..head_end].to_vec())
            .unwrap()
            .lines()
            .filter(|l| l.starts_with("-> "))
            .map(str::to_owned)
            .collect()
    }

    #[test]
    fn round_trips_through_the_matching_identity() {
        let id = age::pq::Identity::generate();
        let recipient = id.to_public().to_string();
        assert!(recipient.starts_with("age1pq1"));
        // 跨越多个 64 KiB 载荷块，最后一块不满。
        let plain: Vec<u8> = (0..200_003u32)
            .map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8)
            .collect();
        let sealed = seal(&recipient, &plain).unwrap();
        assert!(sealed.starts_with(b"age-encryption.org/v1\n"));
        assert!(sealed.len() > plain.len());
        assert_eq!(open(&id, &sealed), plain);
        // 恰好一个原生后量子混合 stanza（C2SP age 规范名），没有经典 X25519 stanza 混进来（age 另会随机加
        // grease stanza，类型名随机，不计）。
        let stanzas = stanza_lines(&sealed);
        assert_eq!(
            stanzas
                .iter()
                .filter(|l| l.starts_with("-> mlkem768x25519 "))
                .count(),
            1,
            "{stanzas:?}"
        );
        assert!(
            !stanzas.iter().any(|l| l.starts_with("-> X25519 ")),
            "{stanzas:?}"
        );
        // 空明文也是合法的 age 文件。
        assert_eq!(open(&id, &seal(&recipient, b"").unwrap()), Vec::<u8>::new());
    }

    #[test]
    fn surrounding_whitespace_in_the_recipient_is_ignored() {
        let id = age::pq::Identity::generate();
        let recipient = format!("  {}\n", id.to_public());
        assert_eq!(open(&id, &seal(&recipient, b"x").unwrap()), b"x");
    }

    #[test]
    fn each_seal_uses_fresh_keys() {
        let id = age::pq::Identity::generate();
        let r = id.to_public().to_string();
        assert_ne!(seal(&r, b"same").unwrap(), seal(&r, b"same").unwrap());
    }

    #[test]
    fn another_identity_cannot_open_it() {
        let id = age::pq::Identity::generate();
        let other = age::pq::Identity::generate();
        let sealed = seal(&id.to_public().to_string(), b"secret").unwrap();
        let d = age::Decryptor::new(&sealed[..]).unwrap();
        assert!(d.decrypt(iter::once(&other as &dyn age::Identity)).is_err());
    }

    #[test]
    fn rejects_anything_but_a_post_quantum_recipient() {
        for bad in [
            "",
            "age1",
            "age1pq1",
            "age1pq1notbech32!!",
            "AGE-SECRET-KEY-1QQQ",
            "ssh-ed25519 AAAA",
            "age1notbech32!!",
            // 经典 X25519：合法的 age 公钥，但不是后量子——拒收，不降级。
            X25519_RECIPIENT,
            // 插件收件人：设备端不调外部插件。
            PLUGIN_RECIPIENT,
        ] {
            assert!(
                matches!(seal(bad, b"x"), Err(SealError::BadRecipient(_))),
                "{bad}"
            );
        }
        // 大写 HRP 不是规范的收件人写法（age 参考实现同样拒收）。
        let upper = age::pq::Identity::generate()
            .to_public()
            .to_string()
            .to_uppercase();
        assert!(matches!(
            seal(&upper, b"x"),
            Err(SealError::BadRecipient(_))
        ));
        // 私钥串不能当收件人用（防止误把私钥写进 app 常量还照常加密）。
        let secret = age::pq::Identity::generate().to_string();
        assert!(secret.expose_secret().starts_with("AGE-SECRET-KEY-PQ-1"));
        assert!(matches!(
            seal(secret.expose_secret(), b"x"),
            Err(SealError::BadRecipient(_))
        ));
        assert!(matches!(
            seal(&secret.expose_secret().to_lowercase(), b"x"),
            Err(SealError::BadRecipient(_))
        ));
    }

    /// 互通：内核产出的密文由真实的 age v1.4.0 Go CLI 解开。默认不跑（要外部二进制），显式跑：
    ///
    /// ```text
    /// FUSHI_AGE_CLI_DIR=<解压后含 age.exe / age-keygen.exe 的目录> \
    ///   cargo test --profile quick --lib -- --ignored decrypts_with_the_age_cli
    /// ```
    ///
    /// 两个方向都验：CLI（`age-keygen` 默认的后量子密钥）生成的收件人交给内核加密，CLI 解；内核生成的身份
    /// 序列化后写成 identity 文件，CLI 也能解（身份编码同一格式）。
    #[test]
    #[ignore = "needs the age v1.4.0 CLI; set FUSHI_AGE_CLI_DIR"]
    fn decrypts_with_the_age_cli() {
        use std::path::PathBuf;
        use std::process::Command;
        let dir = PathBuf::from(std::env::var("FUSHI_AGE_CLI_DIR").expect("FUSHI_AGE_CLI_DIR"));
        let exe = |n: &str| {
            dir.join(if cfg!(windows) {
                format!("{n}.exe")
            } else {
                n.to_owned()
            })
        };
        let ver = Command::new(exe("age"))
            .arg("--version")
            .output()
            .expect("age --version");
        assert_eq!(String::from_utf8_lossy(&ver.stdout).trim(), "v1.4.0");

        let tmp = std::env::temp_dir().join(format!("fushi_age_interop_{}", std::process::id()));
        std::fs::create_dir_all(&tmp).unwrap();
        let plain: Vec<u8> = (0..150_001u32)
            .map(|i| (i.wrapping_mul(2_246_822_519) >> 11) as u8)
            .collect();
        let decrypt_with_cli =
            |identity_file: &std::path::Path, sealed: &[u8], tag: &str| -> Vec<u8> {
                let input = tmp.join(format!("{tag}.age"));
                std::fs::write(&input, sealed).unwrap();
                let out = Command::new(exe("age"))
                    .arg("--decrypt")
                    .arg("-i")
                    .arg(identity_file)
                    .arg(&input)
                    .output()
                    .expect("age --decrypt");
                assert!(
                    out.status.success(),
                    "{tag}: {}",
                    String::from_utf8_lossy(&out.stderr)
                );
                out.stdout
            };

        // ① CLI 生成的后量子密钥（age-keygen 默认）→ 内核加密 → CLI 解。
        let cli_key = tmp.join("cli_key.txt");
        let _ = std::fs::remove_file(&cli_key);
        let gen = Command::new(exe("age-keygen"))
            .arg("-o")
            .arg(&cli_key)
            .output()
            .expect("age-keygen");
        assert!(
            gen.status.success(),
            "{}",
            String::from_utf8_lossy(&gen.stderr)
        );
        let y = Command::new(exe("age-keygen"))
            .arg("-y")
            .arg(&cli_key)
            .output()
            .expect("age-keygen -y");
        let cli_recipient = String::from_utf8(y.stdout).unwrap().trim().to_owned();
        assert!(cli_recipient.starts_with("age1pq1"), "{cli_recipient}");
        assert_eq!(
            decrypt_with_cli(&cli_key, &seal(&cli_recipient, &plain).unwrap(), "cli_key"),
            plain
        );

        // ② 内核（age crate）生成的身份 → 内核加密 → CLI 用同一身份串解。
        let id = age::pq::Identity::generate();
        let crate_key = tmp.join("crate_key.txt");
        std::fs::write(&crate_key, format!("{}\n", id.to_string().expose_secret())).unwrap();
        let sealed = seal(&id.to_public().to_string(), &plain).unwrap();
        assert_eq!(decrypt_with_cli(&crate_key, &sealed, "crate_key"), plain);

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
