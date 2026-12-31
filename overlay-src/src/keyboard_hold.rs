use std::{fs, io, mem, path::Path, thread, time::Duration};
use windows_sys::Win32::{
    System::StationsAndDesktops::{
        CloseDesktop, GetUserObjectInformationW, OpenInputDesktop, DESKTOP_READOBJECTS, UOI_NAME,
    },
    UI::{
        Input::KeyboardAndMouse::{
            MapVirtualKeyW, SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT,
            KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP, MAPVK_VK_TO_VSC,
        },
        WindowsAndMessaging::GetForegroundWindow,
    },
};

fn foreground_window() -> usize {
    unsafe {
        let desktop = OpenInputDesktop(0, 0, DESKTOP_READOBJECTS);
        if desktop.is_null() {
            return 0;
        }
        let mut name = [0u16; 32];
        let mut needed = 0;
        let read = GetUserObjectInformationW(
            desktop,
            UOI_NAME,
            name.as_mut_ptr().cast(),
            mem::size_of_val(&name) as u32,
            &mut needed,
        );
        CloseDesktop(desktop);
        if read != 0
            && name[7] == 0
            && String::from_utf16_lossy(&name[..7]).eq_ignore_ascii_case("default")
        {
            return GetForegroundWindow() as usize;
        }
        0
    }
}

pub fn release_keys(folder: &Path, release_all: bool, exiting: bool) -> io::Result<()> {
    let lock = match fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(folder.join("keyboard.lock"))
    {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error),
    };
    for attempt in 0..=10 {
        match lock.try_lock() {
            Ok(()) => break,
            Err(_) if exiting && attempt < 10 => thread::sleep(Duration::from_millis(10)),
            Err(_) => return Ok(()),
        }
    }
    let mut foreground = None;
    for entry in fs::read_dir(folder)? {
        let entry = entry?;
        let name = entry.file_name();
        let Some(vk) = name
            .to_str()
            .and_then(|name| name.strip_prefix("held-key-"))
            .filter(|code| code.len() == 3)
            .and_then(|code| code.parse::<u8>().ok())
        else {
            continue;
        };
        let marker = fs::read_to_string(entry.path())?;
        let Some((window, extended)) = marker.split_once(' ') else {
            continue;
        };
        if !release_all
            && window.parse::<usize>().ok()
                == Some(*foreground.get_or_insert_with(foreground_window))
        {
            continue;
        }
        let mut flags = KEYEVENTF_KEYUP;
        if extended == "1" {
            flags |= KEYEVENTF_EXTENDEDKEY;
        }
        let released = unsafe {
            let event = INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: u16::from(vk),
                        wScan: MapVirtualKeyW(u32::from(vk), MAPVK_VK_TO_VSC) as u16,
                        dwFlags: flags,
                        time: 0,
                        dwExtraInfo: 0,
                    },
                },
            };
            SendInput(1, &event, mem::size_of::<INPUT>() as i32) == 1
        };
        if released {
            fs::remove_file(entry.path())?;
        }
    }
    Ok(())
}
