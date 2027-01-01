use std::ffi::{CStr, CString};
use std::mem::ManuallyDrop;
use std::os::raw::c_char;
use std::path::Path;
use std::sync::Arc;
use tinyasr::{Event, Models, Options, Session, Word, DEFAULT_CONTEXT_SCORE};

pub struct YappAsrModels {
    inner: Arc<Models>,
}

pub struct YappAsrSession {
    // Dropped before `_models` in Drop so the borrowed reference stays valid for the session's lifetime.
    session: ManuallyDrop<Session<'static>>,
    _models: Arc<Models>,
    committed: Vec<Word>,
    partial_open: Vec<Word>,
    partial_tail: Vec<Word>,
    last_text: String,
    finished: bool,
}

impl Drop for YappAsrSession {
    fn drop(&mut self) {
        unsafe {
            ManuallyDrop::drop(&mut self.session);
        }
    }
}

fn c_str_opt<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(p) }.to_str().ok().filter(|s| !s.is_empty())
}

fn write_err(err_out: *mut *mut c_char, msg: &str) {
    if err_out.is_null() {
        return;
    }
    let clean = if msg.as_bytes().contains(&0) {
        msg.replace('\0', "")
    } else {
        msg.to_string()
    };
    if let Ok(cs) = CString::new(clean) {
        unsafe {
            *err_out = cs.into_raw();
        }
    }
}

fn into_c_string(s: String) -> *mut c_char {
    let clean = if s.as_bytes().contains(&0) {
        s.replace('\0', "")
    } else {
        s
    };
    CString::new(clean)
        .unwrap_or_else(|_| CString::new("").unwrap())
        .into_raw()
}

pub(crate) fn format_words<'a>(words: impl Iterator<Item = &'a Word>) -> String {
    let mut out = String::new();
    for w in words {
        if w.text.is_empty() {
            continue;
        }
        if !out.is_empty() && !w.join && !out.ends_with('\n') && !w.text.starts_with('\n') {
            out.push(' ');
        }
        out.push_str(&w.text);
    }
    out
}

impl YappAsrSession {
    fn apply_events(&mut self, events: Vec<Event>) {
        for ev in events {
            match ev {
                Event::Commit(words) => {
                    self.committed.extend(words);
                    self.partial_open.clear();
                    self.partial_tail.clear();
                }
                Event::Replace(words) => {
                    self.committed = words;
                    self.partial_open.clear();
                    self.partial_tail.clear();
                }
                Event::Partial { open, tail } => {
                    self.partial_open = open;
                    self.partial_tail = tail;
                }
                Event::Eou { .. } => {}
            }
        }
    }

    fn current_text(&self) -> String {
        format_words(
            self.committed
                .iter()
                .chain(self.partial_open.iter())
                .chain(self.partial_tail.iter()),
        )
    }
}

#[no_mangle]
pub unsafe extern "C" fn yapp_asr_load(
    asr_path: *const c_char,
    vad_path: *const c_char,
    para_path: *const c_char,
    threads: u32,
    err_out: *mut *mut c_char,
) -> *mut YappAsrModels {
    if !err_out.is_null() {
        *err_out = std::ptr::null_mut();
    }
    let Some(asr) = c_str_opt(asr_path) else {
        write_err(err_out, "missing TinyASR model path");
        return std::ptr::null_mut();
    };
    let Some(vad) = c_str_opt(vad_path) else {
        write_err(err_out, "missing Silero VAD path");
        return std::ptr::null_mut();
    };

    let mut models = match Models::load_file(asr, vad) {
        Ok(m) => m,
        Err(e) => {
            write_err(err_out, e);
            return std::ptr::null_mut();
        }
    };
    if let Some(para) = c_str_opt(para_path) {
        let p = Path::new(para);
        if p.is_file() {
            if let Err(e) = models.set_para_file(Some(p)) {
                write_err(err_out, e);
                return std::ptr::null_mut();
            }
        }
    }
    if threads > 1 {
        models.set_threads(threads as usize);
    }

    Box::into_raw(Box::new(YappAsrModels {
        inner: Arc::new(models),
    }))
}

#[no_mangle]
pub unsafe extern "C" fn yapp_asr_free(models: *mut YappAsrModels) {
    if !models.is_null() {
        drop(Box::from_raw(models));
    }
}

#[no_mangle]
pub unsafe extern "C" fn yapp_asr_session_new(
    models: *const YappAsrModels,
    lang: *const c_char,
    context_phrases: *const c_char,
    err_out: *mut *mut c_char,
) -> *mut YappAsrSession {
    if !err_out.is_null() {
        *err_out = std::ptr::null_mut();
    }
    let Some(holder) = models.as_ref() else {
        write_err(err_out, "TinyASR models not loaded");
        return std::ptr::null_mut();
    };
    let lang_str = c_str_opt(lang).unwrap_or("en");
    let arc = Arc::clone(&holder.inner);
    // Safe: `arc` stays alive inside `YappAsrSession._models` and `session` is dropped first in `Drop`.
    let static_ref: &'static Models = &*(Arc::as_ptr(&arc));
    let mut session = match Session::new(static_ref, lang_str, Options::default()) {
        Ok(s) => s,
        Err(e) => {
            write_err(err_out, &e);
            return std::ptr::null_mut();
        }
    };
    if let Some(raw_phrases) = c_str_opt(context_phrases) {
        let phrases: Vec<&str> = raw_phrases
            .lines()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        if !phrases.is_empty() {
            session.set_context_phrases(&phrases, DEFAULT_CONTEXT_SCORE);
        }
    }

    Box::into_raw(Box::new(YappAsrSession {
        session: ManuallyDrop::new(session),
        _models: arc,
        committed: Vec::new(),
        partial_open: Vec::new(),
        partial_tail: Vec::new(),
        last_text: String::new(),
        finished: false,
    }))
}

#[no_mangle]
pub unsafe extern "C" fn yapp_asr_session_push(
    session: *mut YappAsrSession,
    samples: *const f32,
    len: usize,
) -> *mut c_char {
    let Some(s) = session.as_mut() else {
        return std::ptr::null_mut();
    };
    if s.finished || samples.is_null() || len == 0 {
        return std::ptr::null_mut();
    }
    let slice = std::slice::from_raw_parts(samples, len);
    let events = s.session.push(slice);
    if events.is_empty() {
        return std::ptr::null_mut();
    }
    s.apply_events(events);
    let text = s.current_text();
    if text == s.last_text {
        return std::ptr::null_mut();
    }
    s.last_text = text.clone();
    into_c_string(text)
}

#[no_mangle]
pub unsafe extern "C" fn yapp_asr_session_finish(session: *mut YappAsrSession) -> *mut c_char {
    let Some(s) = session.as_mut() else {
        return into_c_string(String::new());
    };
    if !s.finished {
        s.finished = true;
        let events = s.session.finish();
        s.apply_events(events);
        s.partial_open.clear();
        s.partial_tail.clear();
    }
    into_c_string(format_words(s.committed.iter()))
}

#[no_mangle]
pub unsafe extern "C" fn yapp_asr_session_free(session: *mut YappAsrSession) {
    if !session.is_null() {
        drop(Box::from_raw(session));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn word(text: &str, join: bool) -> Word {
        Word {
            text: text.to_string(),
            start: 0.0,
            end: 0.1,
            join,
        }
    }

    #[test]
    fn format_words_respects_join_and_newlines() {
        let ws = [
            word("Hello,", false),
            word("world!", false),
            word("\nNext", false),
            word("line", false),
            word("。", true),
        ];
        assert_eq!(format_words(ws.iter()), "Hello, world!\nNext line。");
    }

    #[test]
    fn load_missing_files_reports_error() {
        let mut err: *mut c_char = std::ptr::null_mut();
        let bad = CString::new("/tmp/nonexistent_tinyasr_model.tzf").unwrap();
        let vad = CString::new("/tmp/nonexistent_silero_vad.onnx").unwrap();
        let m = unsafe {
            yapp_asr_load(bad.as_ptr(), vad.as_ptr(), std::ptr::null(), 2, &mut err)
        };
        assert!(m.is_null());
        assert!(!err.is_null());
        unsafe {
            crate::yapp_free_string(err);
        }
    }

    #[test]
    fn live_model_transcribes_spoken_wav_if_installed() {
        let home = std::env::var("HOME").unwrap_or_default();
        let dir = Path::new(&home).join("Library/Application Support/Yapp/models/tinyasr");
        let asr_path = dir.join("en-es-it-pt.tzf");
        let vad_path = dir.join("silero_vad.onnx");
        if !asr_path.is_file() || !vad_path.is_file() {
            return;
        }
        let wav_path = format!("/tmp/yapp_tinyasr_smoke_{}.wav", std::process::id());
        let ok = std::process::Command::new("/usr/bin/say")
            .args([
                "-o",
                &wav_path,
                "--data-format=LEF32@16000",
                "--channels=1",
                "Hello world from Yapp using Rust and Swift.",
            ])
            .status()
            .map(|s| s.success())
            .unwrap_or(false);
        if !ok {
            let _ = std::fs::remove_file(&wav_path);
            return;
        }
        let raw = std::fs::read(&wav_path).unwrap_or_default();
        let _ = std::fs::remove_file(&wav_path);
        // Locate WAV "data" chunk and decode f32 samples.
        let Some(pos) = raw.windows(4).position(|w| w == b"data") else {
            return;
        };
        if pos + 8 > raw.len() {
            return;
        }
        let pcm_bytes = &raw[pos + 8..];
        let samples: Vec<f32> = pcm_bytes
            .as_chunks::<4>()
            .0
            .iter()
            .map(|c| f32::from_le_bytes(*c))
            .collect();

        let asr_c = CString::new(asr_path.to_str().unwrap()).unwrap();
        let vad_c = CString::new(vad_path.to_str().unwrap()).unwrap();
        let lang_c = CString::new("en").unwrap();
        let ctx_c = CString::new("Yapp\nRust\nSwift").unwrap();
        let mut err: *mut c_char = std::ptr::null_mut();

        unsafe {
            let models = yapp_asr_load(asr_c.as_ptr(), vad_c.as_ptr(), std::ptr::null(), 4, &mut err);
            assert!(!models.is_null(), "load failed");
            let session = yapp_asr_session_new(models, lang_c.as_ptr(), ctx_c.as_ptr(), &mut err);
            assert!(!session.is_null(), "session failed");

            let mut partial_updates = 0usize;
            for chunk in samples.chunks(1600) {
                let p = yapp_asr_session_push(session, chunk.as_ptr(), chunk.len());
                if !p.is_null() {
                    partial_updates += 1;
                    crate::yapp_free_string(p);
                }
            }
            let fin = yapp_asr_session_finish(session);
            let transcript = CStr::from_ptr(fin).to_string_lossy().into_owned();
            crate::yapp_free_string(fin);
            yapp_asr_session_free(session);
            yapp_asr_free(models);

            let lower = transcript.to_lowercase();
            assert!(
                lower.contains("hello") && lower.contains("world") && lower.contains("rust"),
                "unexpected transcript: {transcript:?} (partials={partial_updates})"
            );
            assert!(partial_updates > 0, "expected live streaming partial updates");
        }
    }
}
