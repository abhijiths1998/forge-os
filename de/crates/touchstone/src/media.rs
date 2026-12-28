//! Who is using the microphone or a camera, read from the PipeWire graph, so
//! that the dot shows full-access programs too. `pw-dump --monitor` says
//! what changed; nothing is polled.
//!
//! What can't be seen: a program that opens /dev/video* or a sound device
//! itself, without PipeWire.

use std::collections::{BTreeSet, HashMap};

use serde_json::Value;

use crate::types::Permission;

/// Who the graph says is recording.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum User {
    /// An app that came through a portal's connection.
    App(String),
    Pid(i32),
}

#[derive(Default)]
pub struct Graph {
    /// Read and not yet a whole value.
    pending: Vec<u8>,
    objects: HashMap<u64, Value>,
}

/// A message this long without being whole is not from `pw-dump`.
const MAX: usize = 16 << 20;

impl Graph {
    /// Takes what `pw-dump` wrote; who is recording now, if anything whole
    /// arrived.
    pub fn feed(&mut self, bytes: &[u8]) -> Option<BTreeSet<(User, Permission)>> {
        self.pending.extend_from_slice(bytes);
        let mut changed = false;
        let mut done = 0;
        let mut values = serde_json::Deserializer::from_slice(&self.pending).into_iter::<Value>();
        loop {
            match values.next() {
                Some(Ok(Value::Array(list))) => {
                    done = values.byte_offset();
                    changed = true;
                    for object in list {
                        let Some(id) = object["id"].as_u64() else { continue };
                        if object["info"].is_null() {
                            self.objects.remove(&id);
                        } else {
                            self.objects.insert(id, object);
                        }
                    }
                }
                Some(Ok(_)) => done = values.byte_offset(),
                // The rest of it hasn't arrived.
                Some(Err(e)) if e.is_eof() => break,
                Some(Err(_)) => {
                    done = self.pending.len();
                    break;
                }
                None => break,
            }
        }
        self.pending.drain(..done);
        if self.pending.len() > MAX {
            self.pending.clear();
        }
        changed.then(|| self.recording())
    }

    fn recording(&self) -> BTreeSet<(User, Permission)> {
        let mut found = BTreeSet::new();
        for link in self.objects.values().filter(|o| o["type"] == "PipeWire:Interface:Link") {
            let end = |key: &str| link["info"][key].as_u64().and_then(|id| self.objects.get(&id));
            let (Some(from), Some(to)) = (end("output-node-id"), end("input-node-id")) else { continue };
            let (source, stream) = (&from["info"]["props"], &to["info"]["props"]);
            // A meter watching what plays is not listening to anyone.
            if to["info"]["state"] != "running" || truthy(&stream["stream.monitor"]) || truthy(&stream["stream.capture.sink"]) {
                continue;
            }
            let class = |p: &Value| p["media.class"].as_str().unwrap_or_default().to_string();
            let permission = match class(stream).as_str() {
                "Stream/Input/Audio" if class(source).starts_with("Audio/Source") => Permission::Microphone,
                // A screen share is a video source too, but no device's.
                "Stream/Input/Video" if matches!(source["device.api"].as_str(), Some("v4l2" | "libcamera")) => Permission::Camera,
                _ => continue,
            };
            if let Some(user) = self.user(stream) {
                found.insert((user, permission));
            }
        }
        found
    }

    /// The program behind a stream: what the server says of its connection
    /// before what the program says of itself.
    fn user(&self, stream: &Value) -> Option<User> {
        let client = stream["client.id"].as_u64().and_then(|id| self.objects.get(&id)).map(|c| &c["info"]["props"]);
        let of = |key: &str| client.map(|c| &c[key]).filter(|v| !v.is_null()).unwrap_or(&stream[key]);
        if let Some(app) = of("pipewire.access.portal.app_id").as_str().filter(|a| !a.is_empty()) {
            return Some(User::App(app.to_string()));
        }
        // A PulseAudio client's connection is pipewire-pulse's; its own
        // number is what it says it is. (A box's, through the launcher's
        // filter, says none, and the launcher reports it.)
        let keys: &[&str] = if of("client.api") == "pipewire-pulse" { &["application.process.id"] } else { &["pipewire.sec.pid", "application.process.id"] };
        let number = |v: &Value| v.as_i64().or_else(|| v.as_str()?.parse().ok()).and_then(|n| i32::try_from(n).ok());
        keys.iter()
            .find_map(|key| number(of(key)))
            // One that says nothing is filled in with the server's own.
            .filter(|pid| of("client.api") != "pipewire-pulse" || number(of("pipewire.sec.pid")) != Some(*pid))
            .map(User::Pid)
    }
}

fn truthy(v: &Value) -> bool {
    v.as_bool() == Some(true) || v == "true"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_running_linked_capture_is_use_and_nothing_else_is() {
        let graph = r#"[
          {"id":3,"type":"PipeWire:Interface:Client","info":{"props":{"pipewire.sec.pid":42,"client.api":"pipewire-pulse","application.process.id":"77"}}},
          {"id":24,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Stream/Input/Audio","client.id":3}}},
          {"id":34,"type":"PipeWire:Interface:Link","info":{"output-node-id":10,"input-node-id":24}},
          {"id":1,"type":"PipeWire:Interface:Client","info":{"props":{"pipewire.sec.pid":4321}}},
          {"id":2,"type":"PipeWire:Interface:Client","info":{"props":{"pipewire.access.portal.app_id":"org.x.cam","pipewire.sec.pid":9}}},
          {"id":10,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Audio/Source"}}},
          {"id":11,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Video/Source","device.api":"v4l2"}}},
          {"id":12,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Audio/Sink"}}},
          {"id":13,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Video/Source"}}},
          {"id":20,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Stream/Input/Audio","client.id":1}}},
          {"id":21,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Stream/Input/Video","client.id":2}}},
          {"id":22,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Stream/Input/Audio","application.process.id":"5","stream.monitor":"true"}}},
          {"id":23,"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Stream/Input/Video","application.process.id":"6"}}},
          {"id":30,"type":"PipeWire:Interface:Link","info":{"output-node-id":10,"input-node-id":20}},
          {"id":31,"type":"PipeWire:Interface:Link","info":{"output-node-id":11,"input-node-id":21}},
          {"id":32,"type":"PipeWire:Interface:Link","info":{"output-node-id":12,"input-node-id":22}},
          {"id":33,"type":"PipeWire:Interface:Link","info":{"output-node-id":13,"input-node-id":23}}
        ]"#;
        let mut g = Graph::default();
        let (first, rest) = graph.split_at(200);
        assert_eq!(g.feed(first.as_bytes()), None, "half a message");
        let using = g.feed(rest.as_bytes()).unwrap();
        let want = [(User::App("org.x.cam".into()), Permission::Camera), (User::Pid(4321), Permission::Microphone), (User::Pid(77), Permission::Microphone)];
        assert_eq!(using.into_iter().collect::<BTreeSet<_>>(), want.into_iter().collect());
        // The microphone's link goes, the camera's stream stops.
        let change = br#"[{"id":30,"info":null},{"id":21,"type":"PipeWire:Interface:Node","info":{"state":"idle","props":{"media.class":"Stream/Input/Video","client.id":2}}}]"#;
        assert_eq!(g.feed(change), Some([(User::Pid(77), Permission::Microphone)].into_iter().collect()));
    }
}
