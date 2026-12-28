// Screen sharing with one question and one system picker.
//
// Qt WebEngine's own getDisplayMedia() builds a list of screens and a list of
// windows before the browser hears of the request, and on Wayland each list is
// a system picker of its own, as is the capture that follows. Chromium's older
// form of the request, which names the kind of source, goes straight to the
// capture: one picker. So the browser asks its question (naming the site, which
// the system picker can't), and only the picker starts anything.
//
// The engine refuses that older form unless the page's ScreenCaptureEnabled
// setting is on. It is off, on for the one request the user has just said yes
// to (see WebPage::javaScriptPrompt), and off again once that is checked.
//
// The word in ask() is what tells the browser a question is from us. Only this
// outer function holds it: never put it in one a page can reach, which
// toString() would read it out of.
(() => {
  'use strict';
  // Secure pages only: elsewhere there is no mediaDevices.
  if (!window.MediaDevices || !window.UserActivation) return;
  const apply = Reflect.apply;
  const Refusal = DOMException;
  const getUserMedia = MediaDevices.prototype.getUserMedia;
  const BadType = TypeError;
  const prompt = window.prompt;
  const ask = (what) => apply(prompt, window, ['{{TOKEN}}' + what]);
  const activation = navigator.userActivation;
  const isActive = Object.getOwnPropertyDescriptor(UserActivation.prototype, 'isActive').get;
  const policy = document.featurePolicy;
  const allows = policy && policy.allowsFeature;
  const refused = () => new Refusal('Permission denied', 'NotAllowedError');
  const Frames = window.MediaStreamTrackProcessor;

  // This form of the request hands the stream over before the picker is
  // answered, and ends it if the answer is no. Wait to see which: a picture,
  // or the end.
  const picked = async (stream) => {
    const [track] = stream.getVideoTracks();
    const probe = track.clone();
    const reader = new Frames({ track: probe }).readable.getReader();
    const { value, done } = await reader.read();
    if (value) value.close();
    await reader.cancel();
    probe.stop();
    if (done || track.readyState !== 'live') {
      track.stop();
      throw refused();
    }
    return stream;
  };

  const shim = {
    async getDisplayMedia(options) {
      // The rules the engine's getDisplayMedia() would have applied.
      if (!apply(isActive, activation, [])) {
        throw new Refusal('getDisplayMedia() needs a click or a key press', 'InvalidStateError');
      }
      if (options && options.video === false) throw new BadType('video cannot be false');
      if (allows && !apply(allows, policy, ['display-capture'])) throw refused();
      const kind = ask('');
      if (kind !== 'screen' && kind !== 'window') throw refused();
      // Never sound: whatever was asked for, only the picture.
      try {
        let stream;
        try {
          stream = await apply(getUserMedia, this, [{
            audio: false,
            video: { mandatory: { chromeMediaSource: 'desktop', chromeMediaSourceId: kind + ':0:0',
                                  maxWidth: 7680, maxHeight: 4320 } },
          }]);
        } finally {
          // Checked by now: shut it again, without waiting for the picker.
          ask(' done');
        }
        return await picked(stream);
      } catch {
        throw refused();
      }
    },
  };
  Object.defineProperty(MediaDevices.prototype, 'getDisplayMedia', {
    value: shim.getDisplayMedia, writable: true, configurable: true, enumerable: true,
  });
})();
