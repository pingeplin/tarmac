//! `tarmac capture`: a PNG of an open doc card, as the app draws it
//! (spec 2612.0002). The app takes the picture; the cli writes the file.

use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Instant;

use serde::Serialize;
use tarmac_protocol::{CAPTURE_CLI_WAIT, Msg};

use crate::daemon::{late_or_lost, time_out_at};

const USAGE: &str = "usage: tarmac capture <path> [-o <file>]";

pub(crate) fn run(args: &[String]) -> i32 {
    let Some((raw_path, out)) = parse(args) else {
        eprintln!("tarmac: {USAGE}");
        return 2;
    };
    match targets(raw_path, out).and_then(|(path, file)| capture(path, &file)) {
        Ok(line) => {
            println!("{line}");
            0
        }
        Err(why) => {
            eprintln!("tarmac: {why}");
            1
        }
    }
}

/// `<path> [-o <file>]`, in any order. `None` is a usage error.
fn parse(args: &[String]) -> Option<(&str, Option<&str>)> {
    let (mut path, mut out) = (None, None);
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "-o" if out.is_none() => out = Some(args.next()?.as_str()),
            flag if flag.starts_with('-') => return None,
            given if path.is_none() => path = Some(given),
            _ => return None,
        }
    }
    Some((path?, out))
}

/// The doc's path and the file to write, absolute against this process's
/// folder with no file-system call: a volume that does not answer cannot
/// hold the cli. With no `-o`, the file is `<doc file name>.png` here.
fn targets(raw_path: &str, out: Option<&str>) -> Result<(String, PathBuf), String> {
    let cannot = |e: std::io::Error| format!("cannot capture {raw_path}: {e}");
    let path = std::path::absolute(raw_path).map_err(cannot)?;
    let file = match (out, path.file_name()) {
        (Some(out), _) => PathBuf::from(out),
        (None, Some(name)) => PathBuf::from(format!("{}.png", name.to_string_lossy())),
        (None, None) => return Err(format!("cannot capture {raw_path}: no file name")),
    };
    let file = std::path::absolute(file).map_err(cannot)?;
    Ok((path.to_string_lossy().into_owned(), file))
}

/// One `capture` and its answer, and the picture written to `file`: the
/// JSON line, or the line the cli prints.
fn capture(path: String, file: &Path) -> Result<String, String> {
    let until = Instant::now() + CAPTURE_CLI_WAIT;
    let no_answer = format!("no answer from the daemon in {} s (an older daemon)", CAPTURE_CLI_WAIT.as_secs());
    let mut stream = crate::daemon::connect_until(until).map_err(|e| e.worded(&no_answer))?;
    let msg = Msg::Capture { req_id: None, board_ids: None, path, budget_ms: None };
    time_out_at(&stream, until).map_err(|e| late_or_lost(e, &no_answer))?;
    crate::daemon::send(&mut stream, &msg, &no_answer)?;
    let picture = answer(&mut stream, until, &no_answer)?;
    write(file, &picture.png)?;
    let line = Line {
        file: &file.to_string_lossy(),
        board: &picture.board_id,
        width: picture.width,
        height: picture.height,
        scale: picture.scale,
        animating: picture.animating,
    };
    Ok(serde_json::to_string(&line).unwrap_or_default())
}

struct Picture {
    board_id: String,
    png: Vec<u8>,
    width: u32,
    height: u32,
    scale: u32,
    animating: bool,
}

/// The daemon's `capture_ok`, or its `err` as the line the cli prints.
fn answer(stream: &mut UnixStream, until: Instant, no_answer: &str) -> Result<Picture, String> {
    loop {
        time_out_at(stream, until).map_err(|e| late_or_lost(e, no_answer))?;
        match crate::daemon::recv_or(stream, |e| late_or_lost(e, no_answer))? {
            Msg::CaptureOk { board_id, png, width, height, scale, animating, .. } => {
                return Ok(Picture { board_id, png, width, height, scale, animating });
            }
            Msg::Err { msg } => return Err(msg),
            _ => {}
        }
    }
}

/// `png` to `file` through a temporary file beside it, so a failure leaves
/// neither a file nor a part of one.
fn write(file: &Path, png: &[u8]) -> Result<(), String> {
    let mut tmp = file.as_os_str().to_owned();
    tmp.push(format!(".tmp-{}", std::process::id()));
    let tmp = PathBuf::from(tmp);
    std::fs::write(&tmp, png).and_then(|()| std::fs::rename(&tmp, file)).map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        format!("cannot write {}: {e}", file.display())
    })
}

/// The one line on stdout.
#[derive(Serialize)]
struct Line<'a> {
    file: &'a str,
    board: &'a str,
    width: u32,
    height: u32,
    scale: u32,
    animating: bool,
}
