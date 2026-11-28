mod antigravity;
mod claude;
mod codex;
mod models;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(12))
        .redirect(reqwest::redirect::Policy::none())
        .user_agent("CQ-Meter/0.1")
        .build()?;
    let (codex, claude, gemini) = tokio::join!(
        codex::fetch_snapshot(&client),
        claude::fetch_snapshot(&client),
        antigravity::fetch_snapshot(),
    );
    println!("{}", serde_json::to_string(&[codex, claude, gemini])?);
    Ok(())
}
