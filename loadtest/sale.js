import http from 'k6/http';
import { check, sleep } from 'k6';

const url = __ENV.BASE_URL;
http.setResponseCallback(http.expectedStatuses(200, 202, 409));

export const options = {
  // Each buyer opens a new connection, like real people do. Otherwise a few long-lived connections
  // carry everything, and may all lead to the same pod. The scale test measures speed, so it reuses them.
  noVUConnectionReuse: !__ENV.REUSE_CONNECTIONS,
  scenarios: { rush: { executor: 'shared-iterations', vus: 200, iterations: 5000 } },
  thresholds: { checks: ['rate==1'], http_req_failed: [`rate<=${__ENV.MAX_FAILED || 0}`] },
};

// One shared name, or k6 would track every order URL as its own metric and run out of memory.
const params = { tags: { name: 'PUT /api/orders/:id' }, timeout: '2s' };

const uuid = () => 'xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, () =>
  Math.floor(Math.random() * 16).toString(16));

// If there is no answer, try again with the same order ID, for up to 30 seconds.
// Until Kubernetes notices a dead node, about half of new connections still go to it.
function buy(order) {
  let res;
  for (let i = 0; i < 15; i++) {
    res = http.put(order, null, params);
    if (res.status === 202 || res.status === 409) break;
  }
  return res;
}

export default function () {
  const order = `${url}/api/orders/${uuid()}`;
  const first = buy(order);
  check(first, { 'accepted or sold out': (r) => r.status === 202 || r.status === 409 });
  // Every accepted buyer orders again. The repeat must not take a second item.
  if (first.status === 202) check(buy(order), { 'repeat is accepted': (r) => r.status === 202 });
}

export function teardown() {
  let s;
  for (let i = 0; i < 60; i++) {
    const res = http.get(`${url}/api/stats`, { timeout: '2s' });
    if (res.status === 200) s = res.json();
    if (s && s.queued === 0) break;
    sleep(1);
  }
  console.log(JSON.stringify(s));
  check(s, {
    'queue drained': (x) => x.queued === 0,
    'every accepted order was saved': (x) => x.confirmed === x.total - x.available && x.stock === x.available,
    'sold exactly the stock': (x) => x.confirmed === x.total && x.stock === 0,
    'no order rejected later': (x) => x.rejected === 0,
  });
}
