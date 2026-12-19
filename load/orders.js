// k6 load test for drills: a checkout-like mix at a constant arrival rate.
//
//   create order (POST /orders)        every iteration
//   read it back (GET /orders/{id})    every iteration whose create succeeded
//   list newest   (GET /orders?limit)  every 10th iteration
//
// Run through scripts/k6.sh, which starts k6 in Docker on the kind network and points the lab
// hostnames at Envoy on the control-plane node. Environment:
//   ENV       production | staging
//   RATE      iterations per second (default 50)
//   DURATION  e.g. 5m (default 5m)
//   NODE_IP   IP of the control-plane node on the kind network (set by k6.sh)
import http from 'k6/http';
import { check } from 'k6';
import { Rate } from 'k6/metrics';

const ENV = __ENV.ENV || 'production';
const HOST = ENV === 'production' ? 'orders.localhost' : `orders.${ENV}.localhost`;
const BASE = `https://${HOST}`;

// Client-side view of availability: any status >= 500, or no response at all, is a failure.
// Compare it with the server-side SLI to see failures the service never recorded.
const serverErrors = new Rate('server_errors');

export const options = {
  hosts: { [`${HOST}:443`]: `${__ENV.NODE_IP}:8443` },
  insecureSkipTLSVerify: true, // the certificate is verified by wait-healthy.sh with the lab CA
  discardResponseBodies: false,
  summaryTrendStats: ['avg', 'p(50)', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    checkout: {
      executor: 'constant-arrival-rate',
      rate: parseInt(__ENV.RATE || '50', 10),
      timeUnit: '1s',
      duration: __ENV.DURATION || '5m',
      preAllocatedVUs: 50,
      maxVUs: 300,
    },
  },
  thresholds: {
    // The SLO allows 0.5 % failures over 30 days. A drill reports the number; it does not fail k6.
    server_errors: [{ threshold: 'rate<0.005', abortOnFail: false }],
    'http_req_duration{name:create}': ['p(95)<500'],
  },
};

function record(res) {
  serverErrors.add(res.status === 0 || res.status >= 500);
}

export default function () {
  const body = JSON.stringify({
    customer_email: `k6+${__VU}-${__ITER}@example.com`,
    items: [
      { sku: 'SKU-' + (__ITER % 50), quantity: 1 + (__ITER % 3), unit_price_cents: 1299 },
      { sku: 'SKU-SHIP', quantity: 1, unit_price_cents: 490 },
    ],
  });
  const created = http.post(`${BASE}/orders`, body, {
    headers: { 'Content-Type': 'application/json' },
    tags: { name: 'create' },
  });
  record(created);
  check(created, { 'create is 201': (r) => r.status === 201 });

  if (created.status === 201) {
    const got = http.get(`${BASE}/orders/${created.json('id')}`, { tags: { name: 'get' } });
    record(got);
    check(got, { 'get is 200': (r) => r.status === 200 });
  }
  if (__ITER % 10 === 0) {
    const list = http.get(`${BASE}/orders?limit=20`, { tags: { name: 'list' } });
    record(list);
  }
}
