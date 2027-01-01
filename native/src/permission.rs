use super::*;
use windows_sys::Win32::Security::{GetTokenInformation, TokenElevation, TOKEN_ELEVATION, TOKEN_QUERY};

pub fn elevated() -> R<bool> {
    unsafe {
        let mut token = null_mut();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
            return err("token_unavailable");
        }
        let mut value = TOKEN_ELEVATION::default();
        let mut size = 0;
        let ok = GetTokenInformation(token, TokenElevation, (&mut value as *mut TOKEN_ELEVATION).cast(),
            std::mem::size_of_val(&value) as u32, &mut size);
        CloseHandle(token);
        if ok == 0 { return err("token_unavailable"); }
        Ok(value.TokenIsElevated != 0)
    }
}

pub fn validate(mode: &str) -> R<()> {
    match mode {
        "standard" | "low" | "turbo" => Ok(()),
        _ => err("invalid_permission"),
    }
}

fn allow(mode: &str, elevated: bool, a: &Args) -> R<()> {
    validate(mode)?;
    if mode == "turbo" && !elevated { return err("admin_required"); }
    if mode != "turbo" && elevated { return err("unelevated_required"); }
    if mode == "low" && !(matches!(a.cmd.as_str(), "session" | "batch")
        || (matches!(a.cmd.as_str(), "snapshot" | "state") && !a.may_activate())) {
        return err("read_only");
    }
    Ok(())
}

impl App {
    pub fn check_permission(&self, a: &Args) -> R<()> {
        if a.cmd == "config" || (a.cmd == "session" && a.op != "start") {
            return Ok(());
        }
        let mode = self.cfg["permission"].as_str().ok_or("invalid_permission")?;
        allow(mode, elevated()?, a)
    }
    pub fn check_session_permission(&self, record: &V) -> R<()> {
        let mode = record.get("permission").map_or(Some("standard"), V::as_str);
        if mode != self.cfg["permission"].as_str() || record["elevated"].as_bool().unwrap_or(false) != (mode == Some("turbo")) {
            return err("session_permission_changed");
        }
        Ok(())
    }
}

#[test]
fn permission_matrix() {
    let parse = |args: &[&str]| Args::parse(&args.iter().map(|s| s.to_string()).collect::<Vec<_>>()).unwrap();
    for name in ["launch","click","type","perform","set-value","key-down","drag","scroll","state"] {
        let a = parse(&[name]);
        assert!(allow("low",false,&a).is_err());
        assert!(allow("standard",false,&a).is_ok());
        assert!(allow("standard",true,&a).is_err());
        assert!(allow("turbo",false,&a).is_err());
        assert!(allow("turbo",true,&a).is_ok());
    }
    assert!(allow("low",false,&parse(&["snapshot"])).is_ok());
    assert!(allow("low",false,&parse(&["snapshot","--activate"])).is_err());
    assert!(allow("invalid",false,&parse(&["snapshot"])).is_err());
}
