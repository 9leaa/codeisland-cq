use crate::models::{ProviderSnapshot, ResetGrant, UsageWindow};
use serde_json::Value;

fn failure(status: &str, message: &str) -> ProviderSnapshot {
    ProviderSnapshot {
        provider: "claude".into(),
        display_name: "CLAUDE".into(),
        ..ProviderSnapshot::failure(status, message)
    }
}

fn window(value: &Value, key: &str, seconds: u64) -> Option<UsageWindow> {
    let item = value.get(key)?;
    let used = item.get("utilization")?.as_f64()?;
    if !(0.0..=100.0).contains(&used) {
        return None;
    }
    Some(UsageWindow {
        remaining_percent: 100.0 - used,
        resets_at: item
            .get("resets_at")
            .and_then(Value::as_str)
            .map(str::to_owned),
        window_seconds: seconds,
    })
}

fn parse_reset_grants(
    value: &Value,
    now: chrono::DateTime<chrono::Utc>,
) -> Option<Vec<ResetGrant>> {
    let offer = value.get("cedar_ember")?;
    if !offer.get("eligible")?.as_bool()? {
        return (offer.get("ineligible_reason").and_then(Value::as_str) != Some("surface"))
            .then(Vec::new);
    }

    let mut seen = std::collections::HashSet::new();
    let grants = offer.get("grants")?.as_array()?;
    Some(
        grants
            .iter()
            .filter_map(|grant| {
                let id = grant.get("id")?.as_str()?;
                let count = grant
                    .get("resets_left")?
                    .as_u64()?
                    .min(grant.get("resets_total")?.as_u64()?);
                let expires_at = grant.get("ends_at")?.as_str()?;
                let end = chrono::DateTime::parse_from_rfc3339(expires_at).ok()?;
                if count == 0
                    || end <= now
                    || grant.get("paused").and_then(Value::as_bool) == Some(true)
                {
                    return None;
                }
                if !seen.insert(id) {
                    return None;
                }
                let clears = |window: &str| {
                    grant
                        .get("clears")
                        .and_then(Value::as_array)
                        .is_some_and(|items| items.iter().any(|item| item.as_str() == Some(window)))
                };
                let kind = if clears("five_hour") && clears("seven_day") {
                    "full"
                } else if clears("seven_day") {
                    "weekly"
                } else if clears("five_hour")
                    && !grant
                        .get("gives_back_weekly")
                        .and_then(Value::as_bool)
                        .unwrap_or(false)
                {
                    "fiveHour"
                } else {
                    "other"
                };
                Some(ResetGrant {
                    count,
                    expires_at: expires_at.to_owned(),
                    kind,
                })
            })
            .collect(),
    )
}

fn parse_usage(value: &Value) -> ProviderSnapshot {
    let short_window = window(value, "five_hour", 18_000);
    let weekly_window = window(value, "seven_day", 604_800);
    if short_window.is_none() && weekly_window.is_none() {
        return failure("unavailable", "Claude 未返回可用额度窗口。");
    }
    ProviderSnapshot {
        short_window,
        weekly_window,
        reset_grants: parse_reset_grants(value, chrono::Utc::now()),
        status: "ok".into(),
        message: None,
        ..failure("ok", "")
    }
}

fn load_oauth() -> Option<String> {
    let home = dirs::home_dir()?;
    let config = std::env::var_os("CLAUDE_CONFIG_DIR")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| home.join(".claude"));
    let raw = std::fs::read(config.join(".credentials.json"))
        .ok()
        .or_else(|| {
            // Read only Claude Code's own credential item; never log or persist its contents.
            #[cfg(target_os = "macos")]
            {
                let output = std::process::Command::new("/usr/bin/security")
                    .args([
                        "find-generic-password",
                        "-s",
                        "Claude Code-credentials",
                        "-w",
                    ])
                    .output()
                    .ok()?;
                output.status.success().then_some(output.stdout)
            }
            #[cfg(not(target_os = "macos"))]
            {
                None
            }
        })?;
    let value: Value = serde_json::from_slice(&raw).ok()?;
    value
        .get("claudeAiOauth")?
        .get("accessToken")?
        .as_str()
        .map(str::to_owned)
}

// Claude Desktop stores the Code login in an Electron safeStorage cache.
// Decrypt only in memory, using the active account and a usage-capable token.
fn load_desktop_oauth() -> Option<String> {
    use aes::cipher::{block_padding::Pkcs7, BlockDecryptMut, KeyIvInit};
    use base64::Engine;
    static KEY: std::sync::OnceLock<[u8; 16]> = std::sync::OnceLock::new();
    let path = dirs::home_dir()?.join("Library/Application Support/Claude/config.json");
    let config: Value = serde_json::from_slice(&std::fs::read(path).ok()?).ok()?;
    let active = config.get("lastKnownAccountUuid")?.as_str()?;
    let raw = base64::engine::general_purpose::STANDARD
        .decode(config.get("oauth:tokenCacheV2")?.as_str()?)
        .ok()?;
    if !raw.starts_with(b"v10") {
        return None;
    }
    let key = if let Some(key) = KEY.get() {
        *key
    } else {
        let output = std::process::Command::new("/usr/bin/security")
            .args(["find-generic-password", "-s", "Claude Safe Storage", "-w"])
            .output()
            .ok()?;
        if !output.status.success() {
            return None;
        }
        let password = std::str::from_utf8(&output.stdout)
            .ok()?
            .trim_end_matches('\n');
        let mut key = [0u8; 16];
        pbkdf2::pbkdf2_hmac::<sha1::Sha1>(password.as_bytes(), b"saltysalt", 1003, &mut key);
        let _ = KEY.set(key);
        key
    };
    let plaintext = cbc::Decryptor::<aes::Aes128>::new(&key.into(), &[32u8; 16].into())
        .decrypt_padded_vec_mut::<Pkcs7>(&raw[3..])
        .ok()?;
    let tokens: Value = serde_json::from_slice(&plaintext).ok()?;
    select_desktop_token(&tokens, active, chrono::Utc::now().timestamp_millis())
}

fn select_desktop_token(tokens: &Value, active: &str, now: i64) -> Option<String> {
    let prefix = format!("acct:{active}|");
    tokens
        .as_object()?
        .iter()
        .find(|(scope, token)| {
            scope.starts_with(&prefix)
                && scope.contains(":https://api.anthropic.com:")
                && scope
                    .split_once(":https://api.anthropic.com:")
                    .is_some_and(|(_, scopes)| {
                        scopes.split_whitespace().any(|s| s == "user:profile")
                    })
                && token
                    .get("expiresAt")
                    .and_then(Value::as_i64)
                    .is_some_and(|expiry| expiry > now)
        })
        .and_then(|(_, token)| token.get("token")?.as_str().map(str::to_owned))
}

async fn response_value(
    response: Result<reqwest::Response, reqwest::Error>,
) -> Result<Value, ProviderSnapshot> {
    let response =
        response.map_err(|_| failure("unavailable", "Claude 网络连接失败，请稍后刷新。"))?;
    match response.status().as_u16() {
        200 => response
            .json()
            .await
            .map_err(|_| failure("unavailable", "Claude 额度响应格式异常。")),
        401 | 403 => Err(failure(
            "signed_out",
            "请登录 Claude 官方订阅账号，或重新登录后刷新。",
        )),
        429 => Err(failure("unavailable", "Claude 请求过于频繁，请稍后刷新。")),
        _ => Err(failure("unavailable", "Claude 额度服务暂时不可用。")),
    }
}

pub async fn fetch_snapshot(client: &reqwest::Client) -> ProviderSnapshot {
    let token = tokio::task::spawn_blocking(|| load_oauth().or_else(load_desktop_oauth))
        .await
        .ok()
        .flatten();
    let Some(token) = token else {
        return failure("signed_out", "请登录 Claude 桌面版或 Claude Code 后刷新。");
    };
    match response_value(
        client
            .get("https://api.anthropic.com/api/oauth/usage")
            .query(&[("cedar_ember", "1"), ("skip_spend", "1")])
            .bearer_auth(token)
            .header("anthropic-beta", "oauth-2025-04-20")
            .send()
            .await,
    )
    .await
    {
        Ok(value) => parse_usage(&value),
        Err(error) => error,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn desktop_token_requires_active_account_profile_scope_and_valid_expiry() {
        let tokens = serde_json::json!({
            "acct:other|client:https://api.anthropic.com:user:profile": {"token":"wrong-account", "expiresAt":300},
            "acct:active|client:https://api.anthropic.com:user:inference": {"token":"wrong-scope", "expiresAt":300},
            "acct:active|old:https://api.anthropic.com:user:profile": {"token":"expired", "expiresAt":50},
            "acct:active|new:https://api.anthropic.com:user:inference user:profile": {"token":"expected", "expiresAt":300}
        });
        assert_eq!(
            select_desktop_token(&tokens, "active", 100).as_deref(),
            Some("expected")
        );
        assert!(select_desktop_token(&tokens, "absent", 100).is_none());
        assert!(select_desktop_token(&tokens, "active", 301).is_none());
    }
    #[tokio::test]
    #[ignore = "requires local Claude login and network"]
    async fn live_desktop_usage() {
        let token = load_desktop_oauth().expect("read current desktop OAuth credential");
        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(15))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .unwrap();
        let result = response_value(
            client
                .get("https://api.anthropic.com/api/oauth/usage")
                .query(&[("cedar_ember", "1"), ("skip_spend", "1")])
                .bearer_auth(token)
                .header("anthropic-beta", "oauth-2025-04-20")
                .send()
                .await,
        )
        .await;
        let snapshot = parse_usage(&result.expect("fetch official Claude usage"));
        println!("{}", serde_json::to_string(&snapshot).unwrap());
        assert_eq!(snapshot.status, "ok");
    }
    #[test]
    fn reads_active_reset_grants_from_the_usage_response() {
        let now = "2026-11-27T00:00:00Z".parse().unwrap();
        let response = serde_json::json!({"cedar_ember":{"eligible":true,"grants":[
            {"id":"full-reset","resets_total":1,"resets_left":1,
             "ends_at":"2026-12-10T22:00:00Z","clears":["five_hour","seven_day"]},
            {"id":"expired","resets_total":1,"resets_left":1,"ends_at":"2026-11-26T00:00:00Z"},
            {"id":"spent","resets_total":1,"resets_left":0,"ends_at":"2026-12-10T22:00:00Z"},
            {"id":"paused","resets_total":1,"resets_left":1,"ends_at":"2026-12-10T22:00:00Z","paused":true}
        ]}});
        let grants = parse_reset_grants(&response, now).unwrap();
        assert_eq!(grants.len(), 1);
        assert_eq!(grants[0].kind, "full");
        assert_eq!(grants[0].count, 1);
        assert_eq!(grants[0].expires_at, "2026-12-10T22:00:00Z");
        assert!(parse_reset_grants(&serde_json::json!({}), now).is_none());
        assert!(parse_reset_grants(
            &serde_json::json!({"cedar_ember":{"eligible":false,"ineligible_reason":"surface"}}),
            now
        )
        .is_none());
    }

    #[test]
    fn converts_used_to_remaining_and_preserves_reset() {
        let snapshot = parse_usage(
            &serde_json::json!({"five_hour":{"utilization":25.5,"resets_at":"2026-10-25T12:00:00Z"},"seven_day":{"utilization":100}}),
        );
        assert_eq!(snapshot.provider, "claude");
        assert_eq!(
            snapshot.short_window.as_ref().unwrap().remaining_percent,
            74.5
        );
        assert_eq!(
            snapshot.short_window.unwrap().resets_at.as_deref(),
            Some("2026-10-25T12:00:00Z")
        );
        assert_eq!(snapshot.weekly_window.unwrap().remaining_percent, 0.0);
    }
    #[test]
    fn missing_or_invalid_usage_is_not_full_quota() {
        for value in [
            serde_json::json!({}),
            serde_json::json!({"five_hour":{"utilization":null}}),
            serde_json::json!({"five_hour":{"utilization":101}}),
        ] {
            assert_eq!(parse_usage(&value).status, "unavailable");
        }
        let snapshot = parse_usage(&serde_json::json!({"seven_day":{"utilization":20}}));
        assert!(snapshot.short_window.is_none());
        assert_eq!(snapshot.weekly_window.unwrap().remaining_percent, 80.0);
    }
}
