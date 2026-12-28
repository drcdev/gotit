// Puts an https front on a task manager server running on this Mac, so that GotIt in the Simulator can
// be tried against it. GotIt connects over https and nothing else, and servers such as Mindwtr's
// `mindwtr-mcp --http` speak plain http and expect a proxy in front. See docs/task-manager-mcp.md.
//
//   node Scripts/https-proxy.mjs <cert.pem> <key.pem> <listen port> <server port>
//
// For testing only. A real server belongs behind a real proxy with a real certificate.
import { readFileSync } from 'node:fs';
import { request } from 'node:http';
import { createServer } from 'node:https';

const [cert, key, listenPort, serverPort] = process.argv.slice(2);
if (!cert || !key || !listenPort || !serverPort) {
  console.error('usage: node https-proxy.mjs <cert.pem> <key.pem> <listen port> <server port>');
  process.exit(2);
}

createServer({ cert: readFileSync(cert), key: readFileSync(key), minVersion: 'TLSv1.2' }, (incoming, outgoing) => {
  const forwarded = request(
    { host: '127.0.0.1', port: Number(serverPort), method: incoming.method, path: incoming.url, headers: incoming.headers },
    (answer) => {
      outgoing.writeHead(answer.statusCode ?? 502, answer.headers);
      answer.pipe(outgoing);
    },
  );
  forwarded.on('error', () => {
    if (!outgoing.headersSent) outgoing.writeHead(502);
    outgoing.end();
  });
  incoming.pipe(forwarded);
}).listen(Number(listenPort), '127.0.0.1', () => {
  console.error(`https://localhost:${listenPort} -> http://127.0.0.1:${serverPort}`);
});
