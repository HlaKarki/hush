// The sockets an extension's worker opens, run in a hidden page of the extension, which Hush tells each news by its relay number.
(() => {
  const sockets = new Map();
  const post = news => webkit.messageHandlers.hushFaceRelay.postMessage(news);
  const b64 = bytes => {
    let text = '';
    for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(text);
  };
  const unb64 = text => Uint8Array.from(atob(text), c => c.charCodeAt(0));

  globalThis.__relayOpen = (rid, url, protocols) => {
    let socket;
    try {
      socket = new WebSocket(url, protocols);
    } catch {
      post({ rid, type: 'error' });
      post({ rid, type: 'close', code: 1006, reason: '', wasClean: false });
      return;
    }
    socket.binaryType = 'arraybuffer';
    sockets.set(rid, socket);
    socket.onopen = () => post({ rid, type: 'open', protocol: socket.protocol, extensions: socket.extensions });
    socket.onmessage = event => post(typeof event.data === 'string'
      ? { rid, type: 'message', text: event.data }
      : { rid, type: 'message', b64: b64(new Uint8Array(event.data)) });
    socket.onerror = () => post({ rid, type: 'error' });
    socket.onclose = event => {
      sockets.delete(rid);
      post({ rid, type: 'close', code: event.code, reason: event.reason, wasClean: event.wasClean });
    };
  };

  globalThis.__relaySend = (rid, text, data) => {
    const socket = sockets.get(rid);
    if (!socket || socket.readyState !== 1) return;
    socket.send(data === null ? text : unb64(data));
  };

  globalThis.__relayClose = (rid, code, reason) => {
    const socket = sockets.get(rid);
    if (!socket) return;
    try {
      if (code === null) socket.close();
      else socket.close(code, reason === null ? undefined : reason);
    } catch {
      socket.close();
    }
  };
})();
