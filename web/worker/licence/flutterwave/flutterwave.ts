import { HttpError, readJson, requireString } from "../../http";
import type { Router } from "../../router";
import { hmac, sameText } from "../crypto";
import { SignInCodes } from "../codes";
import { Plans } from "../plans";
import { FlutterwaveApi, type FlutterwaveConfig } from "./api";
import type { FlutterwaveCatalogue, FlutterwaveOffer } from "./catalogue";
import type { FlutterwaveLicences } from "./licences";
import type { FlutterwaveOrders } from "./orders";

interface FlutterwaveEvent {
  event?: string;
  data?: { id?: number; tx_ref?: string; customer?: { email?: string }; plan?: { id?: number } };
}

const now = () => Math.floor(Date.now() / 1000);

/**
 * Flutterwave at checkout for the countries it has payment plans for: the hosted checkout, the return from it,
 * and its webhooks, which reach FlyyLink through the Toneflix payment relay.
 */
export class Flutterwave {
  constructor(
    private readonly config: FlutterwaveConfig,
    private readonly api: FlutterwaveApi,
    private readonly catalogue: FlutterwaveCatalogue,
    private readonly orders: FlutterwaveOrders,
    readonly licences: FlutterwaveLicences,
    private readonly siteUrl: string,
  ) {}

  register(router: Router): void {
    router
      .post("/api/flutterwave/checkout", (request) => this.checkout(request))
      .post("/api/flutterwave/confirm", (request) => this.confirm(request))
      .post("/api/flutterwave/webhook", (request) => this.webhook(request));
  }

  /** What the visitor's country can buy through Flutterwave, or null when it can't. */
  offer(request: Request): Promise<FlutterwaveOffer | null> {
    if (!this.ready()) return Promise.resolve(null);

    return this.catalogue.offer(Flutterwave.country(request), now());
  }

  private async checkout(request: Request): Promise<Response> {
    const body = await readJson<{ plan?: unknown; email?: unknown }>(request);
    const plan = requireString(body.plan, "plan", 16);
    const email = SignInCodes.normalise(requireString(body.email, "email"));
    const price = Plans.isPlan(plan) && this.ready() ? await this.catalogue.price(Flutterwave.country(request), plan, now()) : null;
    if (!Plans.isPlan(plan) || !price) throw new HttpError(404, "not_on_sale");

    const txRef = await this.orders.add({ email, plan, plan_id: price.id, amount: price.amount, currency: price.currency }, now());
    const url = await this.api.pay({
      tx_ref: txRef,
      amount: price.amount,
      currency: price.currency,
      redirect_url: `${this.siteUrl}/buy/`,
      customer: { email },
      payment_plan: plan === "lifetime" ? undefined : price.id,
      meta: { app: "flyylink", plan },
      customizations: { title: "FlyyLink" },
    });

    return Response.json({ url });
  }

  /** The buy page calls this when Flutterwave sends the buyer back, so the licence doesn't wait on the webhook. */
  private async confirm(request: Request): Promise<Response> {
    const body = await readJson<{ transactionId?: unknown; txRef?: unknown }>(request);
    const id = requireString(String(body.transactionId ?? ""), "transactionId", 32);
    const txRef = requireString(body.txRef, "txRef", 64);
    if (!/^\d+$/.test(id)) throw new HttpError(400, "bad_request", { field: "transactionId" });

    const transaction = await this.api.verify(id).catch(() => null);
    const order = transaction?.tx_ref === txRef ? await this.licences.settle(transaction, now()) : null;
    if (!order) throw new HttpError(402, "not_paid");

    return Response.json({ email: order.email });
  }

  private async webhook(request: Request): Promise<Response> {
    const body = await request.text();
    await this.verify(request.headers, body);

    const event = Flutterwave.parse(body);
    const { data } = event;
    if (event.event === "charge.completed" && data?.id) {
      const transaction = await this.api.verify(data.id);
      if (!(await this.licences.settle(transaction, now())) && transaction.customer?.email) {
        await this.licences.renewDue(now(), SignInCodes.normalise(transaction.customer.email));
      }
    } else if (event.event === "subscription.cancelled" && data?.customer?.email && data.plan?.id) {
      await this.licences.cancelled(SignInCodes.normalise(data.customer.email), data.plan.id);
    }

    return new Response(null, { status: 200 });
  }

  /** Accepts a webhook carrying Flutterwave's secret hash and, when FlyyLink has a relay secret, the relay's signature. */
  private async verify(headers: Headers, body: string): Promise<void> {
    const { webhookHash, relaySecret } = this.config;
    if (!webhookHash) throw new HttpError(401, "bad_signature");

    const relayed = !relaySecret || sameText(await hmac(relaySecret, body), headers.get("x-relay-signature") ?? "");
    const signature = headers.get("flutterwave-signature");
    const signed = signature !== null ? sameText(await hmac(webhookHash, body, "base64"), signature) : sameText(webhookHash, headers.get("verif-hash") ?? "");

    if (!relayed || !signed) throw new HttpError(401, "bad_signature");
  }

  private static parse(body: string): FlutterwaveEvent {
    try {
      return JSON.parse(body) as FlutterwaveEvent;
    } catch {
      throw new HttpError(400, "bad_request");
    }
  }

  /** Whether the secret key looks usable, so a wrong one never reaches visitors' checkouts. */
  ready(): boolean {
    return FlutterwaveApi.keyProblem(this.config.secretKey) === null;
  }

  private static country(request: Request): string | null {
    const country = (request as { cf?: { country?: string } }).cf?.country ?? request.headers.get("cf-ipcountry");

    return country ? country.toUpperCase() : null;
  }
}
