//! Wire types for the in-app QA driver, a debug-build side channel. They are
//! deliberately not `Msg` variants: the main protocol is additive-only, so
//! anything added there would be permanent.

use crate::Channel;
use crate::channel::resolve;
use serde::{Deserialize, Serialize};
use std::ffi::{OsStr, OsString};
use std::path::PathBuf;

/// Tagged like `Msg`: `"t"` names the verb in snake_case.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(tag = "t", rename_all = "snake_case")]
pub enum DevRequest {
    Snapshot {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        until: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        timeout_ms: Option<u32>,
    },
    Zoom {
        z: f64,
    },
    /// Screen points the board's content travels, as a wheel pan moves it: the
    /// viewport centre moves by `-dx / zoom`, `-dy / zoom`.
    Pan {
        dx: f64,
        dy: f64,
    },
    /// `card: None` is the board background, which is what blurs a focused
    /// terminal. Card ids are never the literal "board" (they are term ids or
    /// absolute paths), so the absence carries the meaning with no sentinel.
    Focus {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        card: Option<String>,
    },
    /// `handle` names the one to drag (`top-left` … `left`); absent is the
    /// bottom-right one. The app parses it, as it does a `press` combo.
    Resize {
        card: String,
        w: f64,
        h: f64,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        handle: Option<String>,
    },
    Type {
        card: String,
        text: String,
    },
    Key {
        card: String,
        combo: String,
    },
    /// A native ⌘ chord, posted in-process. The app parses `combo`; the CLI only
    /// checks the flags' ranges.
    Press {
        combo: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        hold_ms: Option<u32>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        age_ms: Option<u32>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        busy_ms: Option<u32>,
        /// Spec 2611.0015 (#380): keyDowns with `isARepeat` after the press, as a
        /// held key's autorepeat.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        repeats: Option<u32>,
    },
    /// `board_id: None` makes a new board; `Some` switches to that one. Both
    /// answer once the app's active board has changed.
    Board {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        board_id: Option<String>,
    },
    /// Spec 2611.0015: click a named control of a card. The app owns the set
    /// of names, and refuses an absent `card` (2612.0003); the key stays
    /// optional on the wire.
    Click {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        card: Option<String>,
        control: String,
    },
    /// Decoding an unknown verb to a value rather than an error lets the app
    /// answer "unsupported" instead of dropping the frame.
    #[serde(other)]
    Unknown,
}

/// The only definition of `press`'s flag ranges: `--hold` is `1..=HOLD_MS_MAX`,
/// `--age` is `0..=AGE_MS_MAX`, `--busy` is `1..=BUSY_MS_MAX`, `--repeat` is
/// `1..=REPEATS_MAX`. `BUSY_MS_MAX` sits
/// below the guard's 2000 ms freshness bound: past it a frozen page's ⌘Q routes
/// `terminate` and really quits.
pub const HOLD_MS_MAX: u32 = 10_000;
pub const AGE_MS_MAX: u32 = 60_000;
pub const BUSY_MS_MAX: u32 = 1_800;
pub const REPEATS_MAX: u32 = 100;
/// How long the app waits for the active board to change after `board`.
pub const BOARD_WAIT_MS: u32 = 5_000;

impl DevRequest {
    /// The caller's own wait budget, where the verb has one: `snapshot` carries
    /// its `--timeout`, `press` its `--busy` (the page answers only once the
    /// freeze ends), `board` the fixed `BOARD_WAIT_MS` (the wait for the active
    /// board to change). Every other wait fits in the backend's fixed slack. It lives
    /// on the type because both ends of the socket need the rule.
    pub fn timeout_ms(&self) -> Option<u32> {
        match self {
            DevRequest::Snapshot { timeout_ms, .. } => *timeout_ms,
            DevRequest::Press { busy_ms, .. } => *busy_ms,
            DevRequest::Board { .. } => Some(BOARD_WAIT_MS),
            _ => None,
        }
    }
}

/// `body` is an opaque string the CLI prints verbatim and never parses.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct DevReply {
    pub ok: bool,
    pub body: String,
}

// to_vec_named, as in the main codec: plain to_vec emits structs as arrays.
pub fn encode_request(req: &DevRequest) -> Result<Vec<u8>, rmp_serde::encode::Error> {
    rmp_serde::to_vec_named(req)
}

pub fn decode_request(bytes: &[u8]) -> Result<DevRequest, rmp_serde::decode::Error> {
    rmp_serde::from_slice(bytes)
}

pub fn encode_reply(reply: &DevReply) -> Result<Vec<u8>, rmp_serde::encode::Error> {
    rmp_serde::to_vec_named(reply)
}

pub fn decode_reply(bytes: &[u8]) -> Result<DevReply, rmp_serde::decode::Error> {
    rmp_serde::from_slice(bytes)
}

/// `over` is `TARMAC_DEV_SOCKET`.
pub fn resolve_dev_socket_path(over: Option<OsString>, home: &OsStr, channel: Channel) -> PathBuf {
    resolve(over, home, channel, "tarmac-dev.sock")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{channel_dir, resolve_socket_path};
    use std::path::Path;

    fn roundtrip(req: &DevRequest) -> DevRequest {
        decode_request(&encode_request(req).unwrap()).unwrap()
    }

    #[derive(serde::Deserialize)]
    struct Tag {
        t: String,
    }

    /// Every variant survives encode -> decode.
    #[test]
    fn every_dev_request_variant_roundtrips() {
        let all = [
            DevRequest::Snapshot { until: None, timeout_ms: None },
            DevRequest::Snapshot { until: Some("cards[t-1].term.cols != 80".into()), timeout_ms: Some(1500) },
            DevRequest::Zoom { z: 0.5 },
            DevRequest::Pan { dx: 120.0, dy: -40.5 },
            DevRequest::Focus { card: Some("t-1".into()) },
            DevRequest::Focus { card: None },
            DevRequest::Resize { card: "t-1".into(), w: 800.0, h: 600.0, handle: None },
            DevRequest::Resize { card: "t-1".into(), w: 800.0, h: 600.0, handle: Some("top-left".into()) },
            DevRequest::Type { card: "t-1".into(), text: "a\nb".into() },
            DevRequest::Key { card: "t-1".into(), combo: "ctrl+c".into() },
            DevRequest::Board { board_id: Some("board-1".into()) },
            DevRequest::Board { board_id: None },
            DevRequest::Click { card: Some("t-1".into()), control: "resume".into() },
            DevRequest::Click { card: None, control: "resume_all".into() },
        ];
        for req in all {
            assert_eq!(roundtrip(&req), req, "roundtrip changed {req:?}");
        }
    }

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect::<Vec<_>>().join(" ")
    }

    /// #380: the bytes `DevMessagesTests.testPress` pins the Swift codec to, so
    /// a renamed `repeats` key breaks here and not only on the wire.
    #[test]
    fn a_press_carries_its_repeats_under_that_key() {
        let held = DevRequest::Press {
            combo: "enter".into(),
            hold_ms: Some(1000),
            age_ms: None,
            busy_ms: None,
            repeats: Some(20),
        };
        assert_eq!(
            hex(&encode_request(&held).unwrap()),
            "84 a1 74 a5 70 72 65 73 73 a5 63 6f 6d 62 6f a5 65 6e 74 65 72 a7 68 6f \
             6c 64 5f 6d 73 cd 03 e8 a7 72 65 70 65 61 74 73 14"
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
        );
    }

    /// The bytes `DevMessagesTests` pins the Swift codec to. With no handle the
    /// key is omitted, so the request is today's.
    #[test]
    fn a_resize_carries_its_handle_only_when_one_is_named() {
        let bare = DevRequest::Resize { card: "t-1".into(), w: 800.0, h: 600.0, handle: None };
        assert_eq!(
            hex(&encode_request(&bare).unwrap()),
            "84 a1 74 a6 72 65 73 69 7a 65 a4 63 61 72 64 a3 74 2d 31 a1 77 cb 40 89 \
             00 00 00 00 00 00 a1 68 cb 40 82 c0 00 00 00 00 00"
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
        );
        let named = DevRequest::Resize { card: "t-1".into(), w: 800.0, h: 600.0, handle: Some("top-left".into()) };
        assert_eq!(
            hex(&encode_request(&named).unwrap()),
            "85 a1 74 a6 72 65 73 69 7a 65 a4 63 61 72 64 a3 74 2d 31 a1 77 cb 40 89 \
             00 00 00 00 00 00 a1 68 cb 40 82 c0 00 00 00 00 00 a6 68 61 6e 64 6c 65 \
             a8 74 6f 70 2d 6c 65 66 74"
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
        );
    }

    /// The bytes `DevMessagesTests` pins the Swift codec to. The sides differ and
    /// one is negative, so a swapped or sign-dropped side cannot match.
    #[test]
    fn pan_bytes_are_what_the_swift_codec_is_pinned_to() {
        let bytes = "83 a1 74 a3 70 61 6e a2 64 78 cb 40 5e 00 00 00 00 00 00 a2 64 79 cb c0 44 40 00 00 00 00 00";
        assert_eq!(hex(&encode_request(&DevRequest::Pan { dx: 120.0, dy: -40.5 }).unwrap()), bytes);
        let wire: Vec<u8> = bytes.split(' ').map(|b| u8::from_str_radix(b, 16).unwrap()).collect();
        assert_eq!(decode_request(&wire).unwrap(), DevRequest::Pan { dx: 120.0, dy: -40.5 });
        assert_eq!(DevRequest::Pan { dx: 1.0, dy: 1.0 }.timeout_ms(), None);
    }

    /// The encoding is a msgpack MAP, not an array. This is the one
    /// assertion that catches plain `to_vec`, which the wire contract forbids.
    #[test]
    fn dev_frames_encode_as_maps_not_arrays() {
        for bytes in [
            encode_request(&DevRequest::Zoom { z: 1.0 }).unwrap(),
            encode_request(&DevRequest::Focus { card: None }).unwrap(),
            encode_reply(&DevReply { ok: true, body: "{}".into() }).unwrap(),
        ] {
            let head = bytes[0];
            let is_map = (0x80..=0x8f).contains(&head) || head == 0xde || head == 0xdf;
            assert!(is_map, "expected a msgpack map, first byte was {head:#04x}");
        }
    }

    /// The tag key is "t" and the tag value is snake_case, mirroring `Msg`,
    /// so one reader convention covers both sockets.
    #[test]
    fn dev_requests_are_tagged_like_msg() {
        // Read the tag by KEY NAME. A substring check for "t" would be
        // satisfied by the tag *value* ("snapsho-t-") and could never fail;
        // this deserialize fails if the key is named anything but `t`.
        let tag_of = |req| rmp_serde::from_slice::<Tag>(&encode_request(&req).unwrap()).unwrap().t;
        assert_eq!(tag_of(DevRequest::Snapshot { until: None, timeout_ms: None }), "snapshot");
        assert_eq!(tag_of(DevRequest::Type { card: "t-1".into(), text: "x".into() }), "type");
        assert_eq!(tag_of(DevRequest::Focus { card: None }), "focus");
    }

    /// Additive-only: an unknown key on a known request is ignored.
    #[test]
    fn unknown_keys_are_ignored() {
        // A `zoom` request from a newer CLI that also sends an `anchor` key.
        #[derive(serde::Serialize)]
        struct Future<'a> {
            t: &'a str,
            z: f64,
            anchor: &'a str,
        }
        let bytes = rmp_serde::to_vec_named(&Future { t: "zoom", z: 0.5, anchor: "pointer" }).unwrap();
        assert_eq!(decode_request(&bytes).unwrap(), DevRequest::Zoom { z: 0.5 });
    }

    /// An unknown request TYPE decodes to `Unknown` rather than failing,
    /// so an older app can refuse a newer verb instead of dropping the frame.
    #[test]
    fn unknown_request_types_decode_to_unknown() {
        #[derive(serde::Serialize)]
        struct Future<'a> {
            t: &'a str,
        }
        let bytes = rmp_serde::to_vec_named(&Future { t: "teleport" }).unwrap();
        assert_eq!(decode_request(&bytes).unwrap(), DevRequest::Unknown);
    }

    /// Every `Press` shape round-trips under the `press` tag, and absent flags
    /// are absent keys, not nils.
    #[test]
    fn press_roundtrips_and_skips_absent_flags() {
        let bare =
            DevRequest::Press { combo: "cmd+q".into(), hold_ms: None, age_ms: None, busy_ms: None, repeats: None };
        let all = [
            bare.clone(),
            DevRequest::Press {
                combo: "cmd+q".into(),
                hold_ms: Some(1000),
                age_ms: None,
                busy_ms: None,
                repeats: None,
            },
            DevRequest::Press {
                combo: "cmd+q".into(),
                hold_ms: None,
                age_ms: Some(2500),
                busy_ms: None,
                repeats: None,
            },
            DevRequest::Press {
                combo: "alt+cmd+q".into(),
                hold_ms: Some(10000),
                age_ms: Some(0),
                busy_ms: None,
                repeats: None,
            },
            DevRequest::Press { combo: "nonsense".into(), hold_ms: None, age_ms: None, busy_ms: None, repeats: None },
            DevRequest::Press {
                combo: "cmd+q".into(),
                hold_ms: None,
                age_ms: None,
                busy_ms: Some(1000),
                repeats: None,
            },
            DevRequest::Press {
                combo: "enter".into(),
                hold_ms: Some(1000),
                age_ms: None,
                busy_ms: None,
                repeats: Some(20),
            },
        ];
        for req in all {
            assert_eq!(roundtrip(&req), req, "roundtrip changed {req:?}");
        }
        let bytes = encode_request(&bare).unwrap();
        assert_eq!(rmp_serde::from_slice::<Tag>(&bytes).unwrap().t, "press");
        let keys: std::collections::BTreeMap<String, serde::de::IgnoredAny> = rmp_serde::from_slice(&bytes).unwrap();
        assert_eq!(keys.keys().cloned().collect::<Vec<_>>(), ["combo", "t"]);
    }

    /// `snapshot` carries its `--timeout` as its budget.
    #[test]
    fn snapshot_budget_is_its_timeout() {
        let snapshot = |timeout_ms| DevRequest::Snapshot { until: None, timeout_ms };
        assert_eq!(snapshot(Some(1500)).timeout_ms(), Some(1500));
        assert_eq!(snapshot(None).timeout_ms(), None);
    }

    /// `press` carries its `--busy` as its budget, so both ends of the socket
    /// wait out the freeze.
    #[test]
    fn press_budget_is_its_busy_ms() {
        let press =
            |busy_ms| DevRequest::Press { combo: "cmd+q".into(), hold_ms: None, age_ms: None, busy_ms, repeats: None };
        assert_eq!(press(Some(1000)).timeout_ms(), Some(1000));
        assert_eq!(press(None).timeout_ms(), None);
    }

    /// `board` is tagged `board`, a new board is an absent key, and its budget is
    /// the fixed wait for the active board to change, which both ends size from.
    #[test]
    fn board_is_tagged_skips_an_absent_id_and_has_a_fixed_budget() {
        let bare = encode_request(&DevRequest::Board { board_id: None }).unwrap();
        assert_eq!(rmp_serde::from_slice::<Tag>(&bare).unwrap().t, "board");
        let keys: std::collections::BTreeMap<String, serde::de::IgnoredAny> = rmp_serde::from_slice(&bare).unwrap();
        assert_eq!(keys.keys().cloned().collect::<Vec<_>>(), ["t"]);
        assert_eq!(BOARD_WAIT_MS, 5_000);
        assert_eq!(DevRequest::Board { board_id: None }.timeout_ms(), Some(BOARD_WAIT_MS));
        assert_eq!(DevRequest::Board { board_id: Some("board-1".into()) }.timeout_ms(), Some(BOARD_WAIT_MS));
    }

    /// The bytes `DevMessagesTests` pins the Swift codec to.
    #[test]
    fn board_bytes_are_what_the_swift_codec_is_pinned_to() {
        assert_eq!(hex(&encode_request(&DevRequest::Board { board_id: None }).unwrap()), "81 a1 74 a5 62 6f 61 72 64");
        assert_eq!(
            hex(&encode_request(&DevRequest::Board { board_id: Some("board-1".into()) }).unwrap()),
            "82 a1 74 a5 62 6f 61 72 64 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31"
        );
    }

    /// Spec 2611.0015 "Dev click wire frames match in both codecs": `click` is tagged `click`, an absent `card` has
    /// no sentinel, and these are the bytes `DevMessagesTests` pins.
    #[test]
    fn click_bytes_are_what_the_swift_codec_is_pinned_to() {
        let on_card =
            encode_request(&DevRequest::Click { card: Some("t-1".into()), control: "resume".into() }).unwrap();
        assert_eq!(rmp_serde::from_slice::<Tag>(&on_card).unwrap().t, "click");
        assert_eq!(
            hex(&on_card),
            "83 a1 74 a5 63 6c 69 63 6b a4 63 61 72 64 a3 74 2d 31 a7 63 6f 6e 74 72 6f 6c a6 72 65 73 75 6d 65"
        );
        let restore = encode_request(&DevRequest::Click { card: None, control: "resume_all".into() }).unwrap();
        let keys: std::collections::BTreeMap<String, serde::de::IgnoredAny> = rmp_serde::from_slice(&restore).unwrap();
        assert_eq!(keys.keys().cloned().collect::<Vec<_>>(), ["control", "t"]);
        assert_eq!(
            hex(&restore),
            "82 a1 74 a5 63 6c 69 63 6b a7 63 6f 6e 74 72 6f 6c aa 72 65 73 75 6d 65 5f 61 6c 6c"
        );
    }

    #[test]
    fn a_click_with_no_control_does_not_decode() {
        #[derive(serde::Serialize)]
        struct Bare {
            t: &'static str,
            card: &'static str,
        }
        let bytes = rmp_serde::to_vec_named(&Bare { t: "click", card: "t-1" }).unwrap();
        assert!(decode_request(&bytes).is_err());
    }

    /// Additive-only holds for `press` too.
    #[test]
    fn unknown_keys_on_press_are_ignored() {
        #[derive(serde::Serialize)]
        struct Future<'a> {
            t: &'a str,
            combo: &'a str,
            hold_ms: u32,
            pressure: u32,
        }
        let bytes = rmp_serde::to_vec_named(&Future { t: "press", combo: "cmd+q", hold_ms: 1, pressure: 5 }).unwrap();
        assert_eq!(
            decode_request(&bytes).unwrap(),
            DevRequest::Press { combo: "cmd+q".into(), hold_ms: Some(1), age_ms: None, busy_ms: None, repeats: None },
        );
    }

    /// `body` is opaque: it survives byte-for-byte, JSON or not.
    #[test]
    fn reply_body_survives_verbatim() {
        for body in ["{\"v\":1}", "not json at all", "two\nlines", ""] {
            let reply = DevReply { ok: false, body: body.into() };
            let back = decode_reply(&encode_reply(&reply).unwrap()).unwrap();
            assert_eq!(back, reply);
        }
    }

    /// The default path per channel.
    #[test]
    fn dev_socket_defaults_per_channel() {
        let home = Path::new("/Users/x");
        assert_eq!(
            resolve_dev_socket_path(None, home.as_os_str(), Channel::Dev),
            Path::new("/Users/x/Library/Application Support/tarmac/dev/tarmac-dev.sock"),
        );
        assert_eq!(
            resolve_dev_socket_path(None, home.as_os_str(), Channel::Release),
            Path::new("/Users/x/Library/Application Support/tarmac/tarmac-dev.sock"),
        );
    }

    /// TARMAC_DEV_SOCKET wins verbatim in both channels; empty means unset.
    #[test]
    fn dev_socket_override_wins_and_empty_means_unset() {
        let home = OsStr::new("/Users/x");
        for channel in [Channel::Release, Channel::Dev] {
            assert_eq!(
                resolve_dev_socket_path(Some(OsString::from("/tmp/x.sock")), home, channel),
                Path::new("/tmp/x.sock"),
            );
            assert_eq!(
                resolve_dev_socket_path(Some(OsString::new()), home, channel),
                resolve_dev_socket_path(None, home, channel),
            );
        }
    }

    /// The dev socket shares `channel_dir` with the daemon socket, so the
    /// `dev` path literal cannot drift into a second definition.
    #[test]
    fn dev_socket_shares_the_channel_dir() {
        let home = OsStr::new("/Users/x");
        for channel in [Channel::Release, Channel::Dev] {
            let dev = resolve_dev_socket_path(None, home, channel);
            assert_eq!(dev.parent().unwrap(), channel_dir(Path::new(home), channel));
            assert_eq!(dev.parent(), resolve_socket_path(None, home, channel).parent(),);
            assert_eq!(dev.file_name().unwrap(), "tarmac-dev.sock");
        }
    }
}
