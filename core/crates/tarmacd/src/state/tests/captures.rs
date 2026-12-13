//! Spec 2612.0002: `capture`, as one cli connection makes it, with the
//! daemon's bound set short.

use super::*;
use tarmac_protocol::MAX_FRAME_LEN;

/// `capture` of `doc` with the bound `wait`, on a task of its own.
fn ask(r: &Rig, doc: &Path, wait: Duration) -> tokio::task::JoinHandle<Result<Msg, String>> {
    let (daemon, doc) = (r.daemon.clone(), doc.to_str().unwrap().to_owned());
    tokio::spawn(async move { daemon.capture(&mut HashMap::new(), &doc, wait).await })
}

/// The `req_id` of the `capture` the app gets.
async fn forwarded(app: &mut mpsc::Receiver<Msg>) -> u64 {
    let wait = async {
        loop {
            if let Some(Msg::Capture { req_id: Some(req_id), .. }) = app.recv().await {
                return req_id;
            }
        }
    };
    tokio::time::timeout(Duration::from_secs(5), wait).await.expect("the app gets the capture")
}

fn picture(png: Vec<u8>) -> Msg {
    Msg::CaptureOk {
        req_id: None,
        board_id: "board-1".into(),
        png,
        width: 1196,
        height: 736,
        scale: 2,
        animating: false,
    }
}

async fn open_card(r: &Rig) -> PathBuf {
    let doc = write_doc(r.dir.join("doc.html"));
    open_doc(&r.daemon, None, &doc).await;
    doc
}

// "Silent app times out at the daemon deadline": the daemon's own bound, set short; the spec's 9 s is CAPTURE_DAEMON_WAIT.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn an_app_that_never_answers_is_no_answer_at_the_bound_and_a_late_answer_is_dropped() {
    let mut r = rig("capture-wait").await;
    let doc = open_card(&r).await;
    let asked = ask(&r, &doc, Duration::from_millis(200));
    let req_id = forwarded(&mut r.app).await;

    assert_eq!(within(asked).await, Err("the app did not answer".to_string()));

    assert!(r.daemon.captures.take(req_id).is_none(), "the request is gone at the bound");
    r.daemon.capture_answered(req_id, Ok(picture(b"late".to_vec())));
    let again = ask(&r, &doc, Duration::from_secs(5));
    let next = forwarded(&mut r.app).await;
    r.daemon.capture_answered(next, Ok(picture(b"now".to_vec())));
    assert_eq!(within(again).await, Ok(picture(b"now".to_vec())), "the daemon goes on serving");
    r.end().await;
}

// "Blocked forward counts against the deadline"
#[tokio::test]
async fn a_forward_that_cannot_be_sent_ends_at_the_bound_from_the_arrival() {
    let mut r = rig("capture-blocked").await;
    let doc = open_card(&r).await;
    let tx = r.daemon.app.lock().await.as_ref().expect("the rig's app").tx.clone();
    while tx.try_send(Msg::Ack).is_ok() {}
    let bound = Duration::from_millis(200);
    r.pause();

    let capture = {
        let (daemon, doc) = (r.daemon.clone(), doc.to_str().unwrap().to_owned());
        async move { daemon.capture(&mut HashMap::new(), &doc, bound).await }
    };
    let answer = r.paused().ends_at(bound, || r.daemon.captures.waiting() == 1, capture).await;

    assert_eq!(answer, Err("the app did not answer".to_string()));
    r.end().await;
}

/// A cli-leg `capture_ok` whose payload is `len` bytes.
fn picture_of_payload(len: usize) -> Msg {
    let empty = tarmac_protocol::encode(&picture(Vec::new())).unwrap().len();
    // An empty `png` is `c4 00`; one of 64 KiB or more has a 5-byte head.
    let msg = picture(vec![0; len - empty - 3]);
    assert_eq!(tarmac_protocol::encode(&msg).unwrap().len(), len);
    msg
}

/// `capture_reply`'s payload, decoded.
fn reply(answer: Result<Msg, String>, limit: usize) -> Msg {
    tarmac_protocol::decode(&capture_reply(answer, limit).unwrap()).unwrap()
}

// "Daemon refuses an oversized reply"
#[test]
fn a_picture_over_the_frame_limit_is_refused_and_one_at_the_limit_is_sent() {
    let limit = MAX_FRAME_LEN as usize;

    let at = picture_of_payload(limit);
    assert!(reply(Ok(at.clone()), limit) == at, "the picture at the limit is sent");

    let over = picture_of_payload(limit + 1);
    assert_eq!(reply(Ok(over), limit), Msg::Err { msg: "the picture is too large (1196x736 px)".into() });
}

#[test]
fn a_refusal_is_the_clis_err() {
    assert_eq!(reply(Err("m".into()), 64), Msg::Err { msg: "m".into() });
}
