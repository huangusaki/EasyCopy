mod archive;
mod html;
mod images;

use serde_json::Value;
use std::ffi::{CStr, CString, c_char, c_void};
use std::sync::mpsc;

type Progress = extern "C" fn(usize, usize, *mut c_void);

// Dart's listener runs asynchronously on the UI isolate. Only the archive
// worker waits, so cancellation takes effect before the next file is opened.
fn report(callback: Progress, done: usize, total: usize) -> Result<(), String> {
    let (tx, rx) = mpsc::channel::<bool>();
    callback(done, total, Box::into_raw(Box::new(tx)).cast());
    match rx.recv() {
        Ok(true) => Ok(()),
        _ => Err("操作已取消".into()),
    }
}

/// # Safety
/// `ack` must be the token passed to the progress listener, used exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn easycopy_ack(ack: *mut c_void, proceed: bool) {
    let tx = unsafe { Box::from_raw(ack.cast::<mpsc::Sender<bool>>()) };
    let _ = tx.send(proceed);
}

fn dispatch(input: &[u8], bytes: &[u8], callback: Option<Progress>) -> Result<Value, String> {
    let (module, args): (&str, Value) = serde_json::from_slice(input).map_err(|e| e.to_string())?;
    match module {
        "html" => html::run(
            &args,
            std::str::from_utf8(bytes).map_err(|e| e.to_string())?,
        ),
        "images" => images::run(&args, bytes),
        "archive" => archive::run(&args, &mut |done, total| match callback {
            Some(f) => report(f, done, total),
            None => Ok(()),
        }),
        _ => Err(format!("未知操作：{module}")),
    }
}

/// # Safety
/// `request` is NUL-terminated UTF-8. The caller owns it, `len` readable
/// bytes (if nonempty), and the optional callback until this call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn easycopy_run(
    request: *const c_char,
    bytes: *const u8,
    len: usize,
    callback: Option<Progress>,
) -> *mut c_char {
    let request = unsafe { CStr::from_ptr(request) }.to_bytes();
    let bytes = if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(bytes, len) }
    };
    let result = std::panic::catch_unwind(|| dispatch(request, bytes, callback))
        .unwrap_or_else(|_| Err("无法处理此文件或页面".into()));
    // JSON escapes NUL, including embedded NUL in input filenames or HTML.
    CString::new(serde_json::to_vec(&result).unwrap())
        .unwrap()
        .into_raw()
}

/// # Safety
/// Free each string returned by `easycopy_run` exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn easycopy_free(output: *mut c_char) {
    drop(unsafe { CString::from_raw(output) });
}
