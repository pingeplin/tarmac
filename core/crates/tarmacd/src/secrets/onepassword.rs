//! The 1Password backend (spec 2612.0004): its references, the `op` calls
//! that resolve them, and what is read from their output. Pure, except for
//! the calls, which the helper makes (`Call`).

use std::ffi::OsString;
use std::path::PathBuf;

use serde_json::Value;
use tarmac_protocol::SecretValue;

use super::{Call, CallError, SecretBackend, Verb};

/// What a reference names, by its form and the verb (spec, *References*).
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum OpRef {
    /// `op://<vault>/<item>/<field>` and longer: 1Password's own reference.
    Full(String),
    /// An item whose field Tarmac chooses.
    Item {
        vault: Option<String>,
        item: String,
    },
    Vaults,
    Vault(String),
    Fields {
        vault: String,
        item: String,
    },
}

pub(crate) struct OnePassword;

/// The places `op` is looked for: the daemon's `TARMAC_OP` alone when it is
/// set, else the two folders Homebrew uses. Never a path from a request.
pub(crate) fn op_candidates(tarmac_op: Option<OsString>) -> Vec<PathBuf> {
    match tarmac_op.filter(|v| !v.is_empty()) {
        Some(path) => vec![PathBuf::from(path)],
        None => FIXED_OP_PATHS.iter().map(PathBuf::from).collect(),
    }
}

const FIXED_OP_PATHS: [&str; 2] = ["/opt/homebrew/bin/op", "/usr/local/bin/op"];

/// The characters that `op inject`'s template or a shell would read: a
/// reference with one is refused before any call.
fn refused_char(c: char) -> bool {
    matches!(c, '{' | '}' | '"' | '\'' | '`' | '$' | '\\') || c.is_control()
}

/// `reference` for `verb`, or the refusal the caller gets.
pub(crate) fn parse(verb: Verb, reference: Option<&str>) -> Result<OpRef, String> {
    let Some(reference) = reference else {
        return if verb == Verb::List { Ok(OpRef::Vaults) } else { Err("no op:// reference".into()) };
    };
    let refuse = || format!("{reference}: not a reference that Tarmac takes");
    let path = reference.strip_prefix("op://").ok_or_else(refuse)?;
    let parts: Vec<&str> = path.split('/').collect();
    // A part that starts with `-` would reach `op item get` as a flag.
    if parts.iter().any(|p| p.is_empty() || p.starts_with('-')) || path.chars().any(refused_char) {
        return Err(refuse());
    }
    let owned = |i: usize| parts[i].to_string();
    match (verb, parts.len()) {
        (Verb::Run, 1) => Ok(OpRef::Item { vault: None, item: owned(0) }),
        (Verb::Run, 2) => Ok(OpRef::Item { vault: Some(owned(0)), item: owned(1) }),
        (Verb::Run, 3 | 4) => Ok(OpRef::Full(reference.to_string())),
        (Verb::List, 1) => Ok(OpRef::Vault(owned(0))),
        (Verb::List, 2) => Ok(OpRef::Fields { vault: owned(0), item: owned(1) }),
        _ => Err(refuse()),
    }
}

/// The value of the field Tarmac chooses in an item's `op item get` JSON.
pub(crate) fn chosen_value(item: &Value) -> Result<SecretValue, String> {
    let fields = secret_fields(item);
    let id = text(item, "id");
    let chosen = match fields.iter().find(|f| f["purpose"] == "PASSWORD") {
        Some(field) => *field,
        None => only_concealed(item, &fields)?,
    };
    let value =
        chosen["value"].as_str().ok_or_else(|| format!("item {id} gave no value for {}", text(chosen, "label")))?;
    Ok(SecretValue(value.as_bytes().to_vec()))
}

/// The one `CONCEALED` field of an item with no `PASSWORD` field.
fn only_concealed<'a>(item: &Value, fields: &[&'a Value]) -> Result<&'a Value, String> {
    let id = text(item, "id");
    let concealed: Vec<&Value> = fields.iter().copied().filter(|f| f["type"] == "CONCEALED").collect();
    match concealed.as_slice() {
        [only] => Ok(only),
        [] => Err(format!("item {id} has no secret field")),
        several => {
            let labels: Vec<&str> = several.iter().map(|f| text(f, "label")).collect();
            Err(format!(
                "item {id} has {} secret fields: {}\nname one, as in op://{}/{id}/{}",
                labels.len(),
                labels.join(", "),
                text(&item["vault"], "id"),
                labels[0]
            ))
        }
    }
}

/// The fields that `secret run` can choose from: `CONCEALED`, or `PASSWORD`
/// by purpose.
fn secret_fields(item: &Value) -> Vec<&Value> {
    item["fields"]
        .as_array()
        .map(|fields| fields.iter().filter(|f| f["type"] == "CONCEALED" || f["purpose"] == "PASSWORD").collect())
        .unwrap_or_default()
}

fn text<'a>(value: &'a Value, key: &str) -> &'a str {
    value[key].as_str().unwrap_or_default()
}

/// `text` on one line: a tab, a line break or another control character is
/// a space.
fn cell(value: &Value, key: &str) -> String {
    text(value, key).chars().map(|c| if c.is_control() { ' ' } else { c }).collect()
}

/// The rows of a listing: `op vault list`, `op item list` or an item's
/// secret fields, each cell on one line.
pub(crate) fn rows(listing: &OpRef, json: &Value) -> Vec<Vec<String>> {
    let keys: &[&str] = match listing {
        OpRef::Vaults => &["id", "name"],
        OpRef::Vault(_) => &["id", "category", "title"],
        OpRef::Fields { .. } => &["id", "type", "label"],
        OpRef::Full(_) | OpRef::Item { .. } => &[],
    };
    let entries = match listing {
        OpRef::Fields { .. } => secret_fields(json),
        _ => json.as_array().map(|a| a.iter().collect()).unwrap_or_default(),
    };
    entries.into_iter().map(|entry| keys.iter().map(|k| cell(entry, k)).collect()).collect()
}

impl SecretBackend for OnePassword {
    fn name(&self) -> &'static str {
        NAME
    }

    fn check(&self, verb: Verb, refs: &[String]) -> Result<(), String> {
        refs.iter().try_for_each(|r| parse(verb, Some(r)).map(drop))
    }

    /// Every full reference in one `op inject` call, its values split on a
    /// random marker; each item reference in one `op item get` call.
    fn get(&self, refs: &[String], op: &mut dyn Call) -> Result<Vec<SecretValue>, String> {
        let parsed = refs.iter().map(|r| parse(Verb::Run, Some(r))).collect::<Result<Vec<_>, _>>()?;
        let full: Vec<&str> = parsed
            .iter()
            .filter_map(|p| match p {
                OpRef::Full(r) => Some(r.as_str()),
                _ => None,
            })
            .collect();
        let mut injected = inject(&full, op)?.into_iter();
        parsed
            .iter()
            .map(|p| match p {
                OpRef::Item { vault, item } => chosen_value(&item_json(vault.as_deref(), item, op)?),
                _ => injected.next().ok_or_else(|| format!("{NAME} gave fewer values than asked")),
            })
            .collect()
    }

    fn list(&self, reference: Option<&str>, op: &mut dyn Call) -> Result<Vec<Vec<String>>, String> {
        let listing = parse(Verb::List, reference)?;
        let json = match &listing {
            OpRef::Vaults => json_of(&op.call(&["vault", "list", "--format", "json"], None).map_err(message)?)?,
            OpRef::Vault(vault) => {
                json_of(&op.call(&["item", "list", "--vault", vault, "--format", "json"], None).map_err(message)?)?
            }
            OpRef::Fields { vault, item } => item_json(Some(vault), item, op)?,
            OpRef::Full(_) | OpRef::Item { .. } => return Err(format!("{}: not a listing", reference.unwrap_or(""))),
        };
        Ok(rows(&listing, &json))
    }
}

const NAME: &str = "1Password";

fn unreadable() -> String {
    format!("{NAME} gave an answer that Tarmac cannot read")
}

/// The line the client gets for a call that gave no output.
fn message(error: CallError) -> String {
    match error {
        CallError::NotFound(paths) => {
            let paths: Vec<String> = paths.iter().map(|p| p.display().to_string()).collect();
            format!("{NAME} CLI not found (looked in {})", paths.join(", "))
        }
        CallError::Failed(line) => format!("{NAME}: {line}"),
        CallError::TimedOut(limit) => format!("{NAME} did not answer in {} s", limit.as_secs()),
        CallError::Cancelled => "the request was cancelled".into(),
    }
}

/// The values of `refs`, in order, from one `op inject` call; none for none.
fn inject(refs: &[&str], op: &mut dyn Call) -> Result<Vec<SecretValue>, String> {
    if refs.is_empty() {
        return Ok(Vec::new());
    }
    let marker = random_marker()?;
    let template: String = refs.iter().map(|r| format!("{{{{ {r} }}}}{marker}")).collect();
    let out = op.call(&["inject"], Some(template.as_bytes())).map_err(message)?;
    // What follows the last marker (a line break `op` may add) is not a value.
    let mut parts: Vec<&[u8]> = split(&out, marker.as_bytes());
    parts.pop();
    if parts.len() != refs.len() {
        return Err(unreadable());
    }
    Ok(parts.into_iter().map(|p| SecretValue(p.to_vec())).collect())
}

fn split<'a>(bytes: &'a [u8], marker: &[u8]) -> Vec<&'a [u8]> {
    let mut parts = Vec::new();
    let mut rest = bytes;
    while let Some(at) = rest.windows(marker.len()).position(|w| w == marker) {
        parts.push(&rest[..at]);
        rest = &rest[at + marker.len()..];
    }
    parts.push(rest);
    parts
}

/// 32 hex digits from the system's random source: a value cannot hold it by
/// chance.
fn random_marker() -> Result<String, String> {
    let mut bytes = [0u8; 16];
    std::fs::File::open("/dev/urandom")
        .and_then(|mut f| std::io::Read::read_exact(&mut f, &mut bytes))
        .map_err(|e| format!("cannot read /dev/urandom: {e}"))?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

fn item_json(vault: Option<&str>, item: &str, op: &mut dyn Call) -> Result<Value, String> {
    let mut args = vec!["item", "get", item];
    if let Some(vault) = vault {
        args.extend(["--vault", vault]);
    }
    args.extend(["--format", "json"]);
    json_of(&op.call(&args, None).map_err(message)?)
}

fn json_of(out: &[u8]) -> Result<Value, String> {
    serde_json::from_slice(out).map_err(|_| unreadable())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    /// Answers each call from `answers` by its first argument, and records
    /// every call's arguments and stdin.
    struct FakeOp {
        answers: Vec<(&'static str, Result<Vec<u8>, CallError>)>,
        calls: Vec<(Vec<String>, Option<Vec<u8>>)>,
    }

    impl Call for FakeOp {
        fn call(&mut self, args: &[&str], stdin: Option<&[u8]>) -> Result<Vec<u8>, CallError> {
            self.calls.push((args.iter().map(ToString::to_string).collect(), stdin.map(<[u8]>::to_vec)));
            let template = stdin.map(|b| String::from_utf8_lossy(b).into_owned());
            match (args[0], template) {
                ("inject", Some(t)) => Ok(t
                    .replace("{{ op://v/i/a }}", "va")
                    .replace("{{ op://v/i/b }}", "line1\nline2 ")
                    .into_bytes()
                    .into_iter()
                    .chain(*b"\n")
                    .collect()),
                (first, _) => {
                    self.answers.iter().find(|(k, _)| *k == first).map(|(_, a)| a.clone()).expect("an answer")
                }
            }
        }
    }

    fn fake(answers: Vec<(&'static str, Result<Vec<u8>, CallError>)>) -> FakeOp {
        FakeOp { answers, calls: Vec::new() }
    }

    fn backend() -> OnePassword {
        OnePassword
    }

    fn values(v: &[&[u8]]) -> Vec<SecretValue> {
        v.iter().map(|b| SecretValue(b.to_vec())).collect()
    }

    /// "Several references take one op call", "Values keep their exact bytes".
    #[test]
    fn full_references_take_one_inject_call_and_keep_their_bytes() {
        let mut op = fake(vec![]);
        let got = backend().get(&["op://v/i/a".into(), "op://v/i/b".into()], &mut op);
        assert_eq!(got, Ok(values(&[b"va", b"line1\nline2 "])));
        assert_eq!(op.calls.len(), 1);
        assert_eq!(op.calls[0].0, vec!["inject"]);
    }

    /// "Full and field-less references mix in order".
    #[test]
    fn item_and_full_references_mix_in_order() {
        let item = json!({"id": "i1", "vault": {"id": "v9"}, "fields": [
            {"id": "pw", "label": "pw", "type": "CONCEALED", "purpose": "PASSWORD", "value": "pv"}]});
        let mut op = fake(vec![("item", Ok(item.to_string().into_bytes()))]);
        let got = backend().get(&["op://v/i/a".into(), "op://i1".into(), "op://v/i/b".into()], &mut op);
        assert_eq!(got, Ok(values(&[b"va", b"pv", b"line1\nline2 "])));
        let item_call = op.calls.iter().find(|c| c.0[0] == "item").expect("an item call");
        assert_eq!(item_call.0, vec!["item", "get", "i1", "--format", "json"]);
    }

    /// "Run chooses the only concealed field" with a vault.
    #[test]
    fn an_item_in_a_vault_is_read_from_that_vault() {
        let item = json!({"id": "i1", "vault": {"id": "v1"}, "fields": [
            {"id": "k", "label": "k", "type": "CONCEALED", "value": "kv"}]});
        let mut op = fake(vec![("item", Ok(item.to_string().into_bytes()))]);
        assert_eq!(backend().get(&["op://v1/i1".into()], &mut op), Ok(values(&[b"kv"])));
        assert_eq!(op.calls[0].0, vec!["item", "get", "i1", "--vault", "v1", "--format", "json"]);
    }

    /// "Op failure is passed on".
    #[test]
    fn a_failed_call_is_the_answer() {
        let mut op = fake(vec![("item", Err(CallError::Failed("[ERROR] denied".into())))]);
        assert_eq!(backend().get(&["op://i1".into()], &mut op), Err("1Password: [ERROR] denied".into()));
    }

    #[test]
    fn an_answer_that_is_not_json_is_refused() {
        let mut op = fake(vec![("item", Ok(b"<html>".to_vec()))]);
        assert_eq!(
            backend().get(&["op://i1".into()], &mut op),
            Err("1Password gave an answer that Tarmac cannot read".into())
        );
    }

    /// "Missing op is reported", "Op that never answers is ended": each
    /// call error is its line of *Messages*.
    #[test]
    fn each_call_error_is_its_message() {
        let cases = [
            (
                CallError::NotFound(vec!["/a/op".into(), "/b/op".into()]),
                "1Password CLI not found (looked in /a/op, /b/op)",
            ),
            (CallError::TimedOut(std::time::Duration::from_secs(85)), "1Password did not answer in 85 s"),
            (CallError::Cancelled, "the request was cancelled"),
        ];
        for (error, want) in cases {
            let mut op = fake(vec![("vault", Err(error))]);
            assert_eq!(backend().list(None, &mut op), Err(want.to_string()));
        }
    }

    /// "Reference forms parse to their meaning for each verb", through the
    /// check the daemon makes before any call.
    #[test]
    fn check_refuses_the_first_bad_reference() {
        let refs = |r: &[&str]| r.iter().map(ToString::to_string).collect::<Vec<_>>();
        assert_eq!(backend().check(Verb::Run, &refs(&["op://v/i/f", "op://i"])), Ok(()));
        assert_eq!(
            backend().check(Verb::Run, &refs(&["op://v/i/f", "op://v/i}}/f"])),
            Err("op://v/i}}/f: not a reference that Tarmac takes".into())
        );
        assert_eq!(backend().check(Verb::List, &[]), Ok(()));
        assert_eq!(
            backend().check(Verb::List, &refs(&["op://a/b/c"])),
            Err("op://a/b/c: not a reference that Tarmac takes".into())
        );
    }

    /// A field with no `value` key is refused, never an empty secret.
    #[test]
    fn a_field_with_no_value_is_refused() {
        let i = item(&json!([{"id": "pw", "label": "pw", "type": "CONCEALED", "purpose": "PASSWORD"}]));
        assert_eq!(chosen_value(&i), Err("item i1 gave no value for pw".into()));
    }

    /// "List shows vaults items and fields": one call for each listing.
    #[test]
    fn each_listing_is_one_call() {
        let mut op = fake(vec![
            ("vault", Ok(br#"[{"id":"v1","name":"Dev"}]"#.to_vec())),
            ("item", Ok(br#"[{"id":"i1","category":"LOGIN","title":"t"}]"#.to_vec())),
        ]);
        assert_eq!(backend().list(None, &mut op), Ok(vec![vec!["v1".to_string(), "Dev".into()]]));
        assert_eq!(op.calls[0].0, vec!["vault", "list", "--format", "json"]);
        assert_eq!(
            backend().list(Some("op://v1"), &mut op),
            Ok(vec![vec!["i1".to_string(), "LOGIN".into(), "t".into()]])
        );
        assert_eq!(op.calls[1].0, vec!["item", "list", "--vault", "v1", "--format", "json"]);
        assert_eq!(op.calls.len(), 2);
    }

    fn run(r: &str) -> Result<OpRef, String> {
        parse(Verb::Run, Some(r))
    }

    fn list(r: Option<&str>) -> Result<OpRef, String> {
        parse(Verb::List, r)
    }

    fn refused(r: &str) -> Result<OpRef, String> {
        Err(format!("{r}: not a reference that Tarmac takes"))
    }

    /// "Reference forms parse to their meaning for each verb".
    #[test]
    fn reference_forms_parse_to_their_meaning_for_each_verb() {
        assert_eq!(run("op://i1"), Ok(OpRef::Item { vault: None, item: "i1".into() }));
        assert_eq!(run("op://v1/i1"), Ok(OpRef::Item { vault: Some("v1".into()), item: "i1".into() }));
        assert_eq!(run("op://v1/i 1/f"), Ok(OpRef::Full("op://v1/i 1/f".into())));
        assert_eq!(run("op://v1/i1/s/f"), Ok(OpRef::Full("op://v1/i1/s/f".into())));
        assert_eq!(list(None), Ok(OpRef::Vaults));
        assert_eq!(list(Some("op://v1")), Ok(OpRef::Vault("v1".into())));
        assert_eq!(list(Some("op://v1/i1")), Ok(OpRef::Fields { vault: "v1".into(), item: "i1".into() }));
        for bad in ["op://", "op://a/b/c/d/e", "op://v//f", "op://v/i/", "op:///i"] {
            assert_eq!(run(bad), refused(bad), "{bad}");
        }
        assert_eq!(list(Some("op://v/i/f")), refused("op://v/i/f"));
        for c in ['{', '}', '"', '\'', '`', '$', '\\', '\n', '\u{7}'] {
            let bad = format!("op://v/i{c}/f");
            assert_eq!(run(&bad), refused(&bad), "{c:?}");
        }
        assert_eq!(run("https://v/i/f"), refused("https://v/i/f"));
        for flag in ["op://-x", "op://v/-i", "op://-v/i/f"] {
            assert_eq!(run(flag), refused(flag), "{flag}: a part that `op` would read as a flag");
        }
        assert_eq!(list(Some("op://--vault")), refused("op://--vault"));
    }

    /// "Op path comes from TARMAC_OP alone when it is set".
    #[test]
    fn op_path_comes_from_tarmac_op_alone_when_it_is_set() {
        assert_eq!(op_candidates(Some("/t/op".into())), vec![PathBuf::from("/t/op")]);
        assert_eq!(
            op_candidates(None),
            vec![PathBuf::from("/opt/homebrew/bin/op"), PathBuf::from("/usr/local/bin/op")]
        );
        assert_eq!(op_candidates(Some("".into())).len(), 2, "an empty value is unset");
    }

    fn item(fields: &Value) -> Value {
        json!({"id": "i1", "vault": {"id": "v9", "name": "V"}, "fields": fields})
    }

    fn field(id: &str, kind: &str, purpose: Option<&str>, value: &str) -> Value {
        let mut f = json!({"id": id, "label": id, "type": kind, "value": value});
        if let Some(p) = purpose {
            f["purpose"] = json!(p);
        }
        f
    }

    /// "Run chooses the password field".
    #[test]
    fn the_password_field_wins() {
        let i = item(&json!([field("k", "CONCEALED", None, "kv"), field("pw", "CONCEALED", Some("PASSWORD"), "pv")]));
        assert_eq!(chosen_value(&i), Ok(SecretValue(b"pv".to_vec())));
    }

    /// "Run chooses the only concealed field".
    #[test]
    fn the_only_concealed_field_is_chosen() {
        let i = item(&json!([field("u", "STRING", Some("USERNAME"), "me"), field("k", "CONCEALED", None, "a b\n")]));
        assert_eq!(chosen_value(&i), Ok(SecretValue(b"a b\n".to_vec())));
    }

    /// "Several secret fields are refused".
    #[test]
    fn several_secret_fields_are_refused_with_their_labels() {
        let i = item(&json!([field("a", "CONCEALED", None, "x1"), field("b", "CONCEALED", None, "x2")]));
        assert_eq!(chosen_value(&i), Err("item i1 has 2 secret fields: a, b\nname one, as in op://v9/i1/a".into()));
    }

    /// "Item with no secret field is refused".
    #[test]
    fn an_item_with_no_secret_field_is_refused() {
        let i = item(&json!([field("u", "STRING", None, "me")]));
        assert_eq!(chosen_value(&i), Err("item i1 has no secret field".into()));
    }

    /// "List shows vaults items and fields", "List rows stay one line".
    #[test]
    fn rows_hold_no_value_and_stay_on_one_line() {
        let vaults = json!([{"id": "v1", "name": "Dev"}]);
        assert_eq!(rows(&OpRef::Vaults, &vaults), vec![vec!["v1", "Dev"]]);
        let items = json!([{"id": "i1", "category": "LOGIN", "title": "a\tb\nc"}]);
        assert_eq!(rows(&OpRef::Vault("v1".into()), &items), vec![vec!["i1", "LOGIN", "a b c"]]);
        let i = item(&json!([
            field("pw", "CONCEALED", Some("PASSWORD"), "secret-1"),
            field("k", "CONCEALED", None, "secret-2"),
            field("u", "STRING", None, "secret-3"),
        ]));
        let fields = rows(&OpRef::Fields { vault: "v1".into(), item: "i1".into() }, &i);
        assert_eq!(fields, vec![vec!["pw", "CONCEALED", "pw"], vec!["k", "CONCEALED", "k"]]);
    }

    #[test]
    fn each_marker_is_new_random_hex() {
        let (a, b) = (random_marker().unwrap(), random_marker().unwrap());
        assert_eq!(a.len(), 32);
        assert!(a.bytes().all(|c| c.is_ascii_hexdigit()));
        assert_ne!(a, b);
    }
}
