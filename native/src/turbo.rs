use super::*;
use std::os::windows::{fs::OpenOptionsExt, io::AsRawHandle};
use windows_sys::Win32::{
    Storage::FileSystem::{SECURITY_IDENTIFICATION, SECURITY_SQOS_PRESENT},
    System::{Console::*, Pipes::GetNamedPipeServerProcessId},
};

pub fn is_worker() -> bool {
    env::current_exe().ok().and_then(|p| p.file_name().map(|s| s.eq_ignore_ascii_case("turbo-cu.exe"))).unwrap_or(false)
}

fn endpoint(args: &[String]) -> R<(u32, &str)> {
    let [pid, nonce] = args else {return err("invalid_connection")};
    let pid = pid.parse::<u32>()?;
    if pid == 0 || nonce.len() != 32 || !nonce.bytes().all(|c|c.is_ascii_hexdigit()) {
        return err("invalid_connection");
    }
    Ok((pid, nonce))
}

pub fn serve(args: &[String]) -> R<()> {
    let (pid, nonce) = endpoint(args)?;
    if !permission::elevated()? || App::new()?.cfg["permission"] != "turbo" {
        return err("admin_required");
    }
    let open = |input: bool| -> R<fs::File> {
        let suffix = if input {"in"} else {"out"};
        let file = fs::OpenOptions::new().read(input).write(!input)
            .custom_flags(SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION)
            .open(format!(r"\\.\pipe\Slidehand-{nonce}-{suffix}"))?;
        let mut peer = 0;
        if unsafe {GetNamedPipeServerProcessId(file.as_raw_handle(), &mut peer)} == 0 || peer != pid {
            return err("wrong_owner");
        }
        Ok(file)
    };
    let input = open(true)?;
    let output = open(false)?;
    unsafe {
        if SetStdHandle(STD_INPUT_HANDLE,input.as_raw_handle()) == 0 ||
            SetStdHandle(STD_OUTPUT_HANDLE,output.as_raw_handle()) == 0 {
            return err("stdio_unavailable");
        }
    }
    let result = mcp::serve();
    access::close();
    vision::close();
    gpu::close();
    result
}

#[test]
fn rejects_unbound_workers() {
    assert!(endpoint(&[]).is_err());
    assert!(endpoint(&["1".into(), "../path".into()]).is_err());
    assert!(endpoint(&["0".into(), "a".repeat(32)]).is_err());
    assert!(endpoint(&["1".into(), "a".repeat(32)]).is_ok());
}
