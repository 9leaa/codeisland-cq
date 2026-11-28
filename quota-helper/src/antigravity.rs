use crate::models::{ProviderSnapshot, UsageWindow};
use serde::Deserialize;
use serde_json::Value;

fn snapshot(status: &str, message: &str) -> ProviderSnapshot {
    ProviderSnapshot {
        provider: "gemini".into(),
        display_name: "GEMINI".into(),
        ..ProviderSnapshot::failure(status, message)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Daemon {
    pid: u32,
    http_port: u16,
    csrf_token: String,
}

fn active_daemons() -> Vec<Daemon> {
    let Some(home) = dirs::home_dir() else {
        return Vec::new();
    };
    let Ok(entries) = std::fs::read_dir(home.join(".gemini/antigravity/daemon")) else {
        return Vec::new();
    };
    entries
        .flatten()
        .filter(|entry| {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            name.starts_with("hub_") && name.ends_with(".json")
        })
        .filter_map(|entry| {
            serde_json::from_slice::<Daemon>(&std::fs::read(entry.path()).ok()?).ok()
        })
        .filter(|daemon| {
            std::process::Command::new("/bin/ps")
                .args(["-p", &daemon.pid.to_string(), "-o", "comm="])
                .output()
                .is_ok_and(|output| {
                    String::from_utf8_lossy(&output.stdout)
                        .trim()
                        .ends_with("/Antigravity.app/Contents/Resources/bin/language_server")
                })
        })
        .collect()
}

fn parse_quota(value: &Value) -> Option<ProviderSnapshot> {
    let groups = value
        .get("response")
        .unwrap_or(value)
        .get("groups")?
        .as_array()?;
    let window = |id: &str, seconds| {
        let bucket = groups
            .iter()
            .filter_map(|group| group.get("buckets")?.as_array())
            .flatten()
            .find(|bucket| bucket.get("bucketId").and_then(Value::as_str) == Some(id))?;
        let fraction = bucket.get("remainingFraction")?.as_f64()?;
        (0.0..=1.0).contains(&fraction).then(|| UsageWindow {
            remaining_percent: fraction * 100.0,
            resets_at: bucket
                .get("resetTime")
                .and_then(Value::as_str)
                .map(str::to_owned),
            window_seconds: seconds,
        })
    };
    let short_window = window("gemini-5h", 18_000);
    let weekly_window = window("gemini-weekly", 604_800);
    if short_window.is_none() && weekly_window.is_none() {
        return None;
    }
    Some(ProviderSnapshot {
        short_window,
        weekly_window,
        message: None,
        ..snapshot("ok", "")
    })
}

pub async fn fetch_snapshot() -> ProviderSnapshot {
    let daemons = tokio::task::spawn_blocking(active_daemons)
        .await
        .unwrap_or_default();
    if daemons.is_empty() {
        return snapshot(
            "unavailable",
            "请打开 Antigravity 并登录后刷新 Gemini 额度。",
        );
    }
    let Ok(client) = reqwest::Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(std::time::Duration::from_secs(6))
        .build()
    else {
        return snapshot("unavailable", "无法连接 Antigravity 本地服务。");
    };
    for daemon in daemons {
        let url = format!(
            "http://127.0.0.1:{}/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary",
            daemon.http_port
        );
        let result = client
            .post(url)
            .header("X-Codeium-Csrf-Token", daemon.csrf_token)
            .header("Connect-Protocol-Version", "1")
            .json(&serde_json::json!({}))
            .send()
            .await
            .and_then(reqwest::Response::error_for_status);
        if let Ok(response) = result {
            if let Ok(value) = response.json::<Value>().await {
                if let Some(quota) = parse_quota(&value) {
                    return quota;
                }
            }
        }
    }
    snapshot(
        "unavailable",
        "Antigravity 暂未返回 Gemini 额度，请稍后刷新。",
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_only_gemini_windows() {
        let value = serde_json::json!({"response":{"groups":[
            {"buckets":[{"bucketId":"3p-5h","remainingFraction":0.9}]},
            {"buckets":[
                {"bucketId":"gemini-weekly","remainingFraction":0.42,"resetTime":"2026-12-01T00:00:00Z"},
                {"bucketId":"gemini-5h","remainingFraction":0.0}
            ]}
        ]}});
        let quota = parse_quota(&value).unwrap();
        assert_eq!(quota.short_window.unwrap().remaining_percent, 0.0);
        let weekly = quota.weekly_window.unwrap();
        assert_eq!(weekly.remaining_percent, 42.0);
        assert_eq!(weekly.resets_at.as_deref(), Some("2026-12-01T00:00:00Z"));
        assert!(parse_quota(&serde_json::json!({"groups":[{"buckets":[
            {"bucketId":"3p-weekly","remainingFraction":1.0}
        ]}]}))
        .is_none());
    }

    #[tokio::test]
    #[ignore = "requires a running and signed-in Antigravity app"]
    async fn live_antigravity_quota() {
        let quota = fetch_snapshot().await;
        assert!(
            quota.short_window.is_some() && quota.weekly_window.is_some(),
            "{quota:?}"
        );
        println!("{}", serde_json::to_string(&quota).unwrap());
    }
}
