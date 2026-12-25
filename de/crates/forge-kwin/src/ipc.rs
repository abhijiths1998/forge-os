//! forge.sock, as forge-comp serves it: framed MessagePack (forge-ipc).

use std::{io::ErrorKind, path::Path};

use forge_ipc::{ClientMsg, FrameDecoder, PROTOCOL_VERSION, ServerMsg, encode};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{UnixListener, UnixStream},
    sync::mpsc,
};

use crate::app::Shared;

pub fn bind(path: &Path) -> std::io::Result<UnixListener> {
    // Never take the socket from a compositor that is still answering on it.
    if std::os::unix::net::UnixStream::connect(path).is_ok() {
        return Err(std::io::Error::new(ErrorKind::AddrInUse, "another compositor is serving it"));
    }
    let _ = std::fs::remove_file(path);
    UnixListener::bind(path)
}

pub async fn serve(app: Shared, listener: UnixListener) {
    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                tokio::spawn(client(app.clone(), stream));
            }
            Err(e) => {
                tracing::warn!("IPC accept: {e}");
                tokio::time::sleep(std::time::Duration::from_secs(1)).await;
            }
        }
    }
}

async fn client(app: Shared, stream: UnixStream) {
    let (mut reader, mut writer) = stream.into_split();
    // Replies and events share one queue; the writer ends once nobody holds it.
    let (tx, mut rx) = mpsc::channel::<Vec<u8>>(256);
    tokio::spawn(async move {
        while let Some(frame) = rx.recv().await {
            if writer.write_all(&frame).await.is_err() {
                break;
            }
        }
    });
    let mut decoder = FrameDecoder::default();
    let mut chunk = [0u8; 4096];
    // Requests that arrived before a half-close are still answered.
    loop {
        match reader.read(&mut chunk).await {
            Ok(0) | Err(_) => return,
            Ok(n) => decoder.push(&chunk[..n]),
        }
        while let Some(msg) = decoder.next::<ClientMsg>() {
            let reply = match msg {
                Ok(ClientMsg::Hello { .. }) => ServerMsg::Welcome { server: "forge-kwin".into(), version: PROTOCOL_VERSION },
                Ok(ClientMsg::Subscribe) => {
                    app.subscribe(tx.clone());
                    continue;
                }
                Ok(ClientMsg::Request { id, req }) => ServerMsg::Reply { id, result: app.request(req).await },
                Err(e) => {
                    tracing::debug!("bad IPC frame: {e}");
                    return;
                }
            };
            let Ok(frame) = encode(&reply) else { return };
            if tx.send(frame).await.is_err() {
                return;
            }
        }
    }
}
