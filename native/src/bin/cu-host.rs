#![windows_subsystem = "windows"]

use std::{
    env, io,
    os::windows::process::CommandExt,
    process::{self, Command, Stdio},
};

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

fn serve() -> io::Result<i32> {
    let mut args = env::args_os().skip(1);
    let installation = args.next().filter(|argument| !argument.is_empty());
    let Some(installation) = installation.filter(|_| args.next().is_none()) else {
        return Ok(2);
    };
    let mut executable = env::current_exe()?;
    executable.pop(); // bin
    executable.pop(); // installation root
    executable.push("cu.exe");

    // Stay alive until cu.exe exits so Task Scheduler tracks the actual host lifetime.
    let status = Command::new(executable)
        .args(["host", "serve", "--installation"])
        .arg(installation)
        .creation_flags(CREATE_NO_WINDOW)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()?;
    Ok(status.code().unwrap_or(1))
}

fn main() {
    process::exit(serve().unwrap_or(1));
}
