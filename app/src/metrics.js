import http from 'node:http';
import client from 'prom-client';

client.collectDefaultMetrics();

// A separate port, so metrics are never reachable through the public service.
http.createServer(async (_req, res) => {
  res.writeHead(200, { 'content-type': client.register.contentType });
  res.end(await client.register.metrics());
}).listen(9100);

export { client };
