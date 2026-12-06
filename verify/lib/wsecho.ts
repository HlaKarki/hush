// A WebSocket server that sends each message back, closes with 4001 when asked, and keeps each connection's origin, subprotocols and close code.
export function serveEcho() {
  const asks: { origin: string | null; protocols: string | null }[] = [];
  const opened: string[] = [];
  const closed: string[] = [];
  const codes: string[] = [];
  const server = Bun.serve<{ protocol: string; path: string }, never>({
    port: 0,
    hostname: "127.0.0.1",
    fetch(req, server) {
      const protocols = req.headers.get("sec-websocket-protocol");
      asks.push({ origin: req.headers.get("origin"), protocols });
      const protocol = protocols?.split(",").map(p => p.trim())[0] ?? "";
      const headers = protocol ? { "Sec-WebSocket-Protocol": protocol } : undefined;
      if (server.upgrade(req, { data: { protocol, path: new URL(req.url).pathname }, headers })) return undefined;
      return new Response("a WebSocket server", { status: 426 });
    },
    websocket: {
      message(ws, message) {
        if (message === "close-me") return ws.close(4001, "bye");
        ws.send(message);
      },
      open(ws) {
        opened.push(ws.data.path);
      },
      close(ws, code) {
        closed.push(ws.data.path);
        codes.push(`${ws.data.path} ${code}`);
      },
    },
  });
  return { url: (path = "/") => `ws://127.0.0.1:${server.port}${path}`, asks: () => [...asks], opened: () => [...opened], closed: () => [...closed], codes: () => [...codes], stop: () => server.stop(true) };
}
