// Local approximation of the App Service Builder request path for sample testing.
// Usage: node builder-proxy-sim.mjs --target http://127.0.0.1:3000 [--port 9080] [--idle-seconds 100]
//
// Mirrors the behaviors that matter for framework compatibility:
// - Upstream Host is rewritten to an internal hostname (Builder's ADC proxy host), while the
//   client's public host is sent only as X-Forwarded-Host / X-Forwarded-Proto: https / X-Forwarded-For.
// - Client-supplied forwarding headers are stripped first (Builder sanitizes them).
// - Responses are piped without buffering; Cache-Control: no-store, no-transform is added when absent.
// - An upstream activity (idle) timeout closes the response after N seconds without bytes (Builder: 100s).
// - WebSocket upgrades are tunneled with the same header rules.
// Browsers/tests should send Origin: http://localhost:<port> (the public origin as seen by the client).
import http from 'node:http';
import net from 'node:net';

const args = Object.fromEntries(
  process.argv.slice(2).reduce((pairs, value, index, all) => {
    if (value.startsWith('--')) pairs.push([value.slice(2), all[index + 1]]);
    return pairs;
  }, []),
);
const target = new URL(args.target ?? 'http://127.0.0.1:3000');
const port = Number(args.port ?? 9080);
const idleMs = Number(args['idle-seconds'] ?? 100) * 1000;
const internalHost = `adc-internal.builder.invalid:${target.port || 80}`;

const stripped = ['x-forwarded-for', 'x-forwarded-host', 'x-forwarded-proto', 'x-forwarded-prefix', 'forwarded'];

function upstreamHeaders(req) {
  const headers = { ...req.headers };
  for (const name of stripped) delete headers[name];
  headers['x-forwarded-host'] = req.headers.host;
  headers['x-forwarded-proto'] = 'https';
  headers['x-forwarded-for'] = req.socket.remoteAddress ?? '127.0.0.1';
  headers.host = internalHost;
  return headers;
}

const server = http.createServer((req, res) => {
  const upstream = http.request(
    { host: target.hostname, port: target.port, method: req.method, path: req.url, headers: upstreamHeaders(req) },
    (upRes) => {
      const headers = { ...upRes.headers };
      if (!headers['cache-control']) headers['cache-control'] = 'no-store, no-transform';
      res.writeHead(upRes.statusCode ?? 502, headers);
      res.flushHeaders();
      let timer = setTimeout(onIdle, idleMs);
      function onIdle() {
        console.error(`[proxy-sim] idle ${idleMs / 1000}s exceeded for ${req.method} ${req.url}; closing`);
        upRes.destroy();
        res.destroy();
      }
      upRes.on('data', (chunk) => {
        clearTimeout(timer);
        timer = setTimeout(onIdle, idleMs);
        res.write(chunk);
      });
      upRes.on('end', () => {
        clearTimeout(timer);
        res.end();
      });
      upRes.on('error', () => res.destroy());
      res.on('close', () => clearTimeout(timer));
    },
  );
  upstream.on('error', (error) => {
    if (!res.headersSent) res.writeHead(502, { 'content-type': 'text/plain' });
    res.end(`proxy-sim upstream error: ${error.message}`);
  });
  req.pipe(upstream);
});

server.on('upgrade', (req, socket, head) => {
  const upstream = net.connect(Number(target.port), target.hostname, () => {
    const headers = upstreamHeaders(req);
    const lines = [`${req.method} ${req.url} HTTP/1.1`, ...Object.entries(headers).flatMap(([k, v]) =>
      Array.isArray(v) ? v.map((item) => `${k}: ${item}`) : [`${k}: ${v}`])];
    upstream.write(`${lines.join('\r\n')}\r\n\r\n`);
    if (head?.length) upstream.write(head);
    upstream.pipe(socket);
    socket.pipe(upstream);
  });
  upstream.on('error', () => socket.destroy());
  socket.on('error', () => upstream.destroy());
});

server.listen(port, () => {
  console.log(`[proxy-sim] http://localhost:${port} -> ${target.origin} (upstream Host: ${internalHost}, idle ${idleMs / 1000}s)`);
});
