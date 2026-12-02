import { beforeEach, describe, expect, it, vi } from "vitest";
import worker, { type Env } from "../index";
import { cleanSetting, findSetting } from "../admin/protocol/settings";
import { hmac } from "../licence/crypto";
import { FlutterwavePlans } from "../licence/flutterwave/plans";
import { Plans } from "../licence/plans";
import { LicenceStore } from "../licence/store";
import { testDatabase } from "./d1";

const site = "https://flyylink.test";
const day = 24 * 60 * 60;
const email = "ada@example.com";
const code = "review-code-1234";
const hash = "flw-hash";

const paymentPlans: Record<number, { amount: number; currency: string; interval: string }> = {
  101: { amount: 5000, currency: "NGN", interval: "monthly" },
  102: { amount: 50000, currency: "NGN", interval: "yearly" },
  103: { amount: 150000, currency: "NGN", interval: "yearly" },
  201: { amount: 4, currency: "USD", interval: "monthly" },
};

let env: Env;
let payments: Record<string, unknown>[];
let cancelled: string[];
/** Flutterwave's transactions by id, as its verify endpoint returns them. */
let transactions: Map<string, Record<string, unknown>>;
/** What Flutterwave lists for the customer's subscriptions and successful charges. */
let listed: { subscriptions: unknown[]; charges: unknown[] };

async function signingKey(): Promise<string> {
  const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;

  return Buffer.from((await crypto.subtle.exportKey("pkcs8", pair.privateKey)) as ArrayBuffer).toString("base64");
}

function call(path: string, body?: unknown, headers: Record<string, string> = {}): Promise<Response> {
  return worker.fetch(
    new Request(`${site}${path}`, {
      method: body === undefined ? "GET" : "POST",
      body: body === undefined ? undefined : JSON.stringify(body),
      headers: { "content-type": "application/json", "cf-ipcountry": "NG", ...headers },
    }),
    env,
  );
}

function webhook(payload: unknown, headers: Record<string, string> = { "verif-hash": hash }): Promise<Response> {
  return worker.fetch(new Request(`${site}/api/flutterwave/webhook`, { method: "POST", body: JSON.stringify(payload), headers }), env);
}

async function signedIn(): Promise<Record<string, string>> {
  const response = await call("/api/session", { email, code });

  return { cookie: response.headers.get("set-cookie")!.split(";")[0] };
}

/** Starts a checkout and pays it, the way Flutterwave would, returning the tx_ref and transaction id. */
async function buy(plan: string, paid: Partial<{ amount: number; currency: string; at: Date }> = {}): Promise<{ txRef: string; id: string }> {
  await call("/api/flutterwave/checkout", { plan, email });
  const request = payments.at(-1)!;
  const id = String(7000 + payments.length);
  transactions.set(id, {
    id: Number(id),
    tx_ref: request.tx_ref,
    status: "successful",
    amount: paid.amount ?? request.amount,
    currency: paid.currency ?? request.currency,
    created_at: (paid.at ?? new Date()).toISOString(),
    customer: { email },
  });

  return { txRef: String(request.tx_ref), id };
}

function confirm(order: { txRef: string; id: string }): Promise<Response> {
  return call("/api/flutterwave/confirm", { transactionId: order.id, txRef: order.txRef });
}

/** Buys a monthly plan whose due date was `ago` seconds ago, and returns its order. */
async function cameDue(ago: number): Promise<{ txRef: string; id: string }> {
  const order = await buy("monthly");
  await confirm(order);
  await env.LICENCES.prepare("UPDATE licences SET ends_at = ? WHERE order_id = ?").bind(Math.floor(Date.now() / 1000) - ago, order.txRef).run();

  return order;
}

async function account(): Promise<Record<string, unknown>> {
  return (await call("/api/account", undefined, await signedIn())).json();
}

function scheduled(): Promise<void> {
  return worker.scheduled({} as ScheduledController, env);
}

beforeEach(async () => {
  payments = [];
  cancelled = [];
  transactions = new Map();
  listed = { subscriptions: [{ id: 9, plan: 101, status: "active" }], charges: [] };
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    const url = new URL(String(input));
    const path = url.pathname.replace("/v3", "");
    const plan = /^\/payment-plans\/(\d+)$/.exec(path);
    const verify = /^\/transactions\/(\d+)\/verify$/.exec(path);
    const cancel = /^\/subscriptions\/(\d+)\/cancel$/.exec(path);

    if (plan && paymentPlans[Number(plan[1])]) return Response.json({ data: { id: Number(plan[1]), status: "active", ...paymentPlans[Number(plan[1])] } });
    if (path === "/payments") {
      payments.push(JSON.parse(String(init?.body)));

      return Response.json({ data: { link: "https://checkout.flutterwave.test/pay" } });
    }
    if (verify && transactions.has(verify[1])) return Response.json({ data: transactions.get(verify[1]) });
    if (path === "/subscriptions" && url.searchParams.has("transaction_id")) return Response.json({ data: [{ id: 9, plan: 101, status: "active" }] });
    if (path === "/subscriptions") return Response.json({ data: listed.subscriptions });
    if (path === "/transactions") return Response.json({ data: listed.charges });
    if (cancel && init?.method === "PUT") {
      cancelled.push(cancel[1]);

      return Response.json({ data: {} });
    }

    return new Response(null, { status: 404 });
  });
  env = {
    ASSETS: { fetch: async () => new Response("asset") } as unknown as Fetcher,
    RELEASES: {} as R2Bucket,
    LICENCES: testDatabase(),
    MAIL_FROM: "FlyyLink <hello@flyylink.test>",
    SITE_URL: site,
    MAIL_MODE: "log",
    LICENCE_SIGNING_KEY: await signingKey(),
    CODE_SECRET: "test",
    PADDLE_WEBHOOK_SECRET: "test",
    PADDLE_API_KEY: "",
    PADDLE_CLIENT_TOKEN: "test_token",
    PADDLE_PRICE_MONTHLY: "pri_month",
    FLUTTERWAVE_SECRET_KEY: "FLWSECK_TEST",
    FLUTTERWAVE_WEBHOOK_HASH: hash,
    SENDPULSE_API_KEY: "",
    REVIEW_EMAILS: email,
    REVIEW_CODE: code,
  };

  const plans = new FlutterwavePlans(env.LICENCES);
  for (const [currency, plan, id] of [["NGN", "monthly", 101], ["NGN", "annual", 102], ["NGN", "lifetime", 103], ["USD", "monthly", 201]] as const) {
    await plans.save(currency, plan, id, paymentPlans[id].amount, 0);
  }
});

describe("Flutterwave at checkout", () => {
  it("offers local prices in a supported country", async () => {
    const config = (await (await call("/api/checkout")).json()) as { flutterwave: unknown };

    expect(config.flutterwave).toEqual({
      country: "NG",
      prices: { monthly: { amount: 5000, currency: "NGN" }, annual: { amount: 50000, currency: "NGN" }, lifetime: { amount: 150000, currency: "NGN" } },
    });
  });

  it("charges in USD where there are no plans in the local currency", async () => {
    const config = (await (await call("/api/checkout", undefined, { "cf-ipcountry": "GH" })).json()) as { flutterwave: unknown };

    expect(config.flutterwave).toEqual({ country: "GH", prices: { monthly: { amount: 4, currency: "USD" } } });
  });

  it("leaves Flutterwave out in other countries", async () => {
    expect(((await (await call("/api/checkout", undefined, { "cf-ipcountry": "US" })).json()) as { flutterwave: unknown }).flutterwave).toBeNull();
  });

  it("follows the flutterwave_countries setting", async () => {
    await env.LICENCES.prepare("INSERT INTO settings (key, value, updated_at) VALUES ('flutterwave_countries', 'GH,US', 0)").run();

    expect(((await (await call("/api/checkout")).json()) as { flutterwave: unknown }).flutterwave).toBeNull();
    expect(((await (await call("/api/checkout", undefined, { "cf-ipcountry": "US" })).json()) as { flutterwave: unknown }).flutterwave).toMatchObject({ country: "US" });
  });

  it("subscribes the buyer to the plan's payment plan", async () => {
    const response = await call("/api/flutterwave/checkout", { plan: "monthly", email: "Ada@Example.com" });

    expect(await response.json()).toEqual({ url: "https://checkout.flutterwave.test/pay" });
    expect(payments[0]).toMatchObject({ amount: 5000, currency: "NGN", payment_plan: 101, customer: { email }, meta: { app: "flyylink", plan: "monthly" } });
    expect(String(payments[0].tx_ref)).toMatch(/^flyylink_/);
  });

  it("charges lifetime once, without a payment plan", async () => {
    await call("/api/flutterwave/checkout", { plan: "lifetime", email });

    expect(payments[0]).toMatchObject({ amount: 150000, currency: "NGN" });
    expect(payments[0].payment_plan).toBeUndefined();
  });

  it("won't sell a plan the country has no payment plan for", async () => {
    expect((await call("/api/flutterwave/checkout", { plan: "annual", email }, { "cf-ipcountry": "GH" })).status).toBe(404);
  });
});

describe("Flutterwave licences", () => {
  it("licenses a subscription until its next due date once the buyer is back", async () => {
    const paidAt = new Date();
    const order = await buy("monthly", { at: paidAt });

    expect(await (await confirm(order)).json()).toEqual({ email });

    const due = Plans.nextDue("monthly", Math.floor(paidAt.getTime() / 1000));

    expect(await account()).toMatchObject({ licensed: true, licence: { plan: "monthly", endsAt: due, renews: true, manageable: false, cancellable: true } });
  });

  it("licenses a lifetime purchase for good", async () => {
    await confirm(await buy("lifetime"));

    expect(await account()).toMatchObject({ licensed: true, licence: { plan: "lifetime", endsAt: null } });
  });

  it("refuses a payment smaller than the order", async () => {
    expect((await confirm(await buy("annual", { amount: 5000 }))).status).toBe(402);
    expect(await account()).toMatchObject({ licensed: false });
  });

  it("needs the checkout's tx_ref to confirm a payment", async () => {
    const order = await buy("monthly");

    expect((await call("/api/flutterwave/confirm", { transactionId: order.id, txRef: "flyylink_guess" })).status).toBe(402);
    expect((await call("/api/flutterwave/confirm", { transactionId: "999", txRef: order.txRef })).status).toBe(402);
  });

  it("refuses a payment in another currency", async () => {
    expect((await confirm(await buy("monthly", { currency: "USD" }))).status).toBe(402);
  });

  it("grants a payment once, however often it is confirmed", async () => {
    const order = await buy("monthly");
    await confirm(order);
    await confirm(order);
    await webhook({ event: "charge.completed", data: { id: Number(order.id) } });

    expect(await env.LICENCES.prepare("SELECT COUNT(*) AS n FROM licences").first()).toEqual({ n: 1 });
  });

  it("ignores payments for other apps", async () => {
    transactions.set("5000", { id: 5000, tx_ref: "TRX-music", status: "successful", amount: 5000, currency: "NGN", created_at: new Date().toISOString(), customer: { email } });

    expect((await webhook({ event: "charge.completed", data: { id: 5000 } })).status).toBe(200);
    expect(await account()).toMatchObject({ licensed: false });
  });

  it("doesn't bring back a deleted account from a late webhook", async () => {
    const order = await buy("monthly");
    await confirm(order);
    const { id } = (await env.LICENCES.prepare("SELECT id FROM accounts").first<{ id: string }>())!;
    await new LicenceStore(env.LICENCES).deleteAccount({ id, email }, Math.floor(Date.now() / 1000));

    await webhook({ event: "charge.completed", data: { id: Number(order.id) } });

    expect(await env.LICENCES.prepare("SELECT COUNT(*) AS n FROM accounts").first()).toEqual({ n: 0 });
  });

  it("grants from a webhook that carries the secret hash", async () => {
    const { id } = await buy("annual");

    expect((await webhook({ event: "charge.completed", data: { id: Number(id) } }, { "verif-hash": "wrong" })).status).toBe(401);
    expect((await webhook({ event: "charge.completed", data: { id: Number(id) } })).status).toBe(200);
    expect(await account()).toMatchObject({ licence: { plan: "annual" } });
  });

  it("accepts Flutterwave's signature header", async () => {
    const { id } = await buy("annual");
    const body = JSON.stringify({ event: "charge.completed", data: { id: Number(id) } });
    const signature = await hmac(hash, body, "base64");

    const response = await worker.fetch(new Request(`${site}/api/flutterwave/webhook`, { method: "POST", body, headers: { "flutterwave-signature": signature } }), env);

    expect(response.status).toBe(200);
  });

  it("needs the relay's signature once FlyyLink has a relay secret", async () => {
    env.RELAY_SECRET = "relay";
    const { id } = await buy("annual");
    const payload = { event: "charge.completed", data: { id: Number(id) } };

    expect((await webhook(payload)).status).toBe(401);
    expect((await webhook(payload, { "verif-hash": hash, "x-relay-signature": await hmac("relay", JSON.stringify(payload)) })).status).toBe(200);
  });

  it("moves the due date on when a renewal charge lands", async () => {
    await cameDue(3600);
    const renewedAt = new Date(Date.now() - 1000);
    listed.charges = [{ id: 8001, tx_ref: "rave-renewal", status: "successful", amount: 5000, currency: "NGN", created_at: renewedAt.toISOString() }];

    await scheduled();

    const due = Plans.nextDue("monthly", Math.floor(renewedAt.getTime() / 1000));

    expect(await account()).toMatchObject({ licensed: true, licence: { endsAt: due, renews: true } });
  });

  it("counts a renewal at the payment plan's new price", async () => {
    await cameDue(3600);
    paymentPlans[101].amount = 6000;
    listed.charges = [{ id: 8001, tx_ref: "rave-renewal", status: "successful", amount: 6000, currency: "NGN", created_at: new Date().toISOString() }];

    await scheduled();
    paymentPlans[101].amount = 5000;

    expect(await account()).toMatchObject({ licensed: true, licence: { renews: true } });
    expect(((await account()) as { licence: { endsAt: number } }).licence.endsAt).toBeGreaterThan(Date.now() / 1000 + 20 * day);
  });

  it("doesn't take another FlyyLink order's first payment for a renewal", async () => {
    const first = await cameDue(3 * day);
    const other = await buy("monthly");
    listed.charges = [transactions.get(other.id)];

    await scheduled();

    expect(await env.LICENCES.prepare("SELECT status FROM licences WHERE order_id = ?").bind(first.txRef).first()).toEqual({ status: "ended" });
  });

  it("ends a subscription whose renewal never came", async () => {
    await cameDue(3 * day);

    expect(await account()).toMatchObject({ licensed: false });

    await scheduled();

    expect(await env.LICENCES.prepare("SELECT status FROM licences").first()).toEqual({ status: "ended" });
    expect(cancelled).toEqual([]);
  });

  it("brings a lapsed subscription back when a late retry pays", async () => {
    await cameDue(3 * day);
    await scheduled();
    listed.charges = [{ id: 8001, tx_ref: "rave-renewal", status: "successful", amount: 5000, currency: "NGN", created_at: new Date().toISOString() }];

    await scheduled();

    expect(await account()).toMatchObject({ licensed: true, licence: { renews: true } });
  });

  it("keeps a just-lapsed subscription in while its renewal may still land", async () => {
    await cameDue(3600);

    await scheduled();

    expect(await account()).toMatchObject({ licensed: true });
  });

  it("cancels from the account page and keeps the paid period", async () => {
    await confirm(await buy("monthly"));

    expect((await call("/api/account/cancel", {}, await signedIn())).status).toBe(204);
    expect(cancelled).toEqual(["9"]);
    expect(await account()).toMatchObject({ licensed: true, licence: { renews: false, cancellable: false } });
  });

  it("stops renewing when Flutterwave says the subscription was cancelled", async () => {
    await confirm(await buy("monthly"));

    await webhook({ event: "subscription.cancelled", data: { status: "deactivated", customer: { email }, plan: { id: 101 } } });

    expect(await account()).toMatchObject({ licence: { renews: false } });
  });
});

describe("due dates", () => {
  const at = (iso: string) => Date.parse(iso) / 1000;

  it("keeps the day of the month, or the month's last day", () => {
    expect(Plans.nextDue("monthly", at("2027-01-15T10:00:00Z"))).toBe(at("2027-02-15T10:00:00Z"));
    expect(Plans.nextDue("monthly", at("2027-01-31T10:00:00Z"))).toBe(at("2027-02-28T10:00:00Z"));
    expect(Plans.nextDue("annual", at("2028-02-29T10:00:00Z"))).toBe(at("2029-02-28T10:00:00Z"));
  });
});

describe("flutterwave_countries", () => {
  it("takes two-letter country codes", () => {
    const setting = findSetting("flutterwave_countries")!;

    expect(cleanSetting(setting, " ng, gh ,NG")).toEqual({ value: "NG,GH" });
    expect(cleanSetting(setting, "NG,Nigeria")).toEqual({ problem: "NIGERIA is not a two-letter country code, such as NG." });
  });
});
