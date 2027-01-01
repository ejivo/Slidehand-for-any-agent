#![allow(dead_code)]
include!("main.rs");

struct Cleanup;
impl Drop for Cleanup {
    fn drop(&mut self) {
        access::close();
        vision::close();
        gpu::close();
    }
}

// The caller owns all buffers, the exclusive input lock and the cancellation signal.
// A zero return is a pre-dispatch decline. Never return zero after starting execution.
#[no_mangle]
pub unsafe extern "C" fn slidehand_execute_v1(
    data: *const u8,
    len: usize,
    ctx: usize,
    check: extern "C" fn(usize) -> bool,
    emit: extern "C" fn(usize, *const u8, usize),
) -> i32 {
    std::panic::catch_unwind(|| {
        let request = std::slice::from_raw_parts(data, len);
        let Ok(v) = serde_json::from_slice::<V>(request) else {
            return -1;
        };
        let Some(cmd) = v["cmd"].as_str() else {
            return -1;
        };
        if !matches!(
            cmd,
            "move"
                | "click"
                | "scroll"
                | "hold"
                | "drag"
                | "type"
                | "select"
                | "perform"
                | "set-value"
                | "key"
                | "key-down"
                | "key-up"
                | "click-label"
                | "expect-text"
                | "launch"
                | "invoke-button"
                | "expect-button"
                | "button-delta"
        ) {
            return 0;
        }
        let _cleanup = Cleanup;
        let result = (|| -> R<V> {
            let args = Args {
                cmd: cmd.into(),
                op: serde_json::from_value(v["op"].clone())?,
                list: serde_json::from_value(v["list"].clone())?,
                v: serde_json::from_value(v["options"].clone())?,
            };
            let mut app = App::new()?;
            app.owner_guard = Some((check, ctx));
            app.continuing_editor = serde_json::from_value(v["editor"].clone())?;
            if v["batch"] == true {
                app.end = Some(Instant::now() + Duration::from_secs(60));
            }
            app.execute(&args)
        })();
        let response = match result {
            Ok(value) => json!({"result":value}),
            Err(e)
                if e.to_string() == "lab_declined_before_input"
                    && matches!(cmd, "click" | "move" | "hold" | "drag" | "scroll") =>
            {
                return 0
            }
            Err(e) => error(&*e),
        };
        let Ok(bytes) = serde_json::to_vec(&response) else {
            return -1;
        };
        emit(ctx, bytes.as_ptr(), bytes.len());
        1
    })
    .unwrap_or(-1)
}
