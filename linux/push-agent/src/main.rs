// cmkagent-rust: push agent Linux berbasis local check repo checkmk-cabang.
// Tanpa crate eksternal; HTTPS memakai curl sistem.
use std::env; use std::fs; use std::path::{Path,PathBuf};
use std::process::Command; use std::time::{Duration,SystemTime,UNIX_EPOCH};
fn cfg(k:&str,d:&str)->String{env::var(k).unwrap_or_else(|_|d.to_string())}
fn hostname()->String{fs::read_to_string("/etc/hostname").map(|s|s.trim().to_string()).unwrap_or_else(|_|"UNKNOWN".into())}
fn collect(dir:&Path)->String{
 let mut out=format!("<<<check_mk>>>\nVersion: cmkagent-rust 0.1.0\nAgentOS: linux\nHostname: {}\n<<<local:sep(0)>>>\n",hostname());
 let mut files:Vec<PathBuf>=fs::read_dir(dir).map(|r|r.filter_map(|e|e.ok().map(|e|e.path())).filter(|p|p.extension().map(|e|e=="sh").unwrap_or(false)).collect()).unwrap_or_default();
 files.sort();
 for f in files{ if let Ok(o)=Command::new("timeout").arg("15").arg(&f).output(){ out.push_str(&String::from_utf8_lossy(&o.stdout)); if !out.ends_with('\n'){out.push('\n');} } }
 out
}
fn push(url:&str,token:&str,payload:&str)->bool{
 let mut c=Command::new("curl"); c.args(["-fsS","-m","20","-X","POST","-H","Content-Type: text/plain; charset=utf-8"])
  .arg("-H").arg(format!("X-CMK-Hostname: {}",hostname()))
  .arg("-H").arg("X-CMK-Agent-Version: cmkagent-rust/0.1.0")
  .arg("-H").arg("X-CMK-Transport: push");
 if !token.is_empty(){c.arg("-H").arg(format!("Authorization: Bearer {}",token));}
 c.arg("--data-binary").arg("@-").arg(url);
 use std::io::Write; use std::process::Stdio; c.stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::null());
 if let Ok(mut ch)=c.spawn(){ if let Some(mut s)=ch.stdin.take(){let _=s.write_all(payload.as_bytes());} return ch.wait().map(|s|s.success()).unwrap_or(false); }
 false
}
fn main(){
 let args:Vec<String>=env::args().collect();
 let dir=PathBuf::from(cfg("CMK_CHECKS_DIR","./local_checks"));
 let url=cfg("CMK_PUSH_URL",""); let token=cfg("CMK_PUSH_TOKEN","");
 let queue=PathBuf::from(cfg("CMK_QUEUE_FILE","/tmp/cmkagent-queue.agent"));
 let interval:u64=cfg("CMK_INTERVAL_SECS","60").parse().unwrap_or(60);
 loop{
  let payload=collect(&dir);
  if args.iter().any(|a|a=="--print"){print!("{}",payload);return;}
  if url.is_empty(){eprintln!("CMK_PUSH_URL belum diisi");return;}
  // kirim antrean lama dulu
  if let Ok(old)=fs::read_to_string(&queue){ if push(&url,&token,&old){let _=fs::remove_file(&queue);} }
  if push(&url,&token,&payload){println!("[{}] push ok {} byte",SystemTime::now().duration_since(UNIX_EPOCH).map(|d|d.as_secs()).unwrap_or(0),payload.len());}
  else{let _=fs::write(&queue,&payload);eprintln!("push gagal, disimpan ke antrean {}",queue.display());}
  if args.iter().any(|a|a=="--once"){return;}
  std::thread::sleep(Duration::from_secs(interval));
 }
}
