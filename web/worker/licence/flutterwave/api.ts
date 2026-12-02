export interface FlutterwaveConfig {
  secretKey: string;
  webhookHash: string;
  /** The payment relay's secret for FlyyLink. When set, every webhook must carry its `X-Relay-Signature`. */
  relaySecret?: string;
}

/** A payment plan made in Flutterwave's dashboard. Its amount and currency are what FlyyLink charges. */
export interface PaymentPlan {
  id: number;
  amount: number;
  currency: string;
  interval: string;
  status: string;
}

export interface Transaction {
  id: number;
  tx_ref: string;
  status: string;
  amount: number;
  currency: string;
  created_at: string;
  /** The payment plan a subscription charge was for, when Flutterwave says. */
  plan?: number | null;
  customer?: { email?: string };
}

export interface FlutterwaveSubscription {
  id: number;
  plan: number;
  status: string;
  customer?: { customer_email?: string };
}

/** What the hosted checkout needs to charge someone. */
export interface PaymentRequest {
  tx_ref: string;
  amount: number;
  currency: string;
  redirect_url: string;
  customer: { email: string };
  /** Subscribes the customer to this payment plan. Left out for a one-off charge. */
  payment_plan?: number;
  meta: Record<string, string>;
  customizations: { title: string; logo?: string };
}

/** The parts of Flutterwave's v3 API the licence server calls. */
export class FlutterwaveApi {
  private static readonly host = "https://api.flutterwave.com/v3";

  constructor(private readonly config: FlutterwaveConfig) {}

  paymentPlan(id: number): Promise<PaymentPlan> {
    return this.call("GET", `/payment-plans/${id}`);
  }

  /** Makes a payment plan. `duration` is how many times it charges; left out, it charges until cancelled. */
  createPaymentPlan(plan: { name: string; amount: number; currency: string; interval: string; duration?: number }): Promise<PaymentPlan> {
    return this.call("POST", "/payment-plans", plan);
  }

  /** Starts a hosted checkout and returns the link to send the customer to. */
  async pay(request: PaymentRequest): Promise<string> {
    return (await this.call<{ link: string }>("POST", "/payments", request)).link;
  }

  /** The transaction as Flutterwave holds it, which is what licences are granted from, never a webhook's word. */
  verify(transactionId: number | string): Promise<Transaction> {
    return this.call("GET", `/transactions/${encodeURIComponent(String(transactionId))}/verify`);
  }

  /** The subscription the first charge of a payment plan started, once Flutterwave has made it. */
  async subscriptionFor(transactionId: string): Promise<FlutterwaveSubscription | null> {
    return (await this.call<FlutterwaveSubscription[]>("GET", `/subscriptions?transaction_id=${encodeURIComponent(transactionId)}`))[0] ?? null;
  }

  subscriptions(email: string, planId: number): Promise<FlutterwaveSubscription[]> {
    return this.call("GET", `/subscriptions?email=${encodeURIComponent(email)}&plan=${planId}`);
  }

  /** The customer's successful charges in `currency` since `since`, newest first. */
  async charges(email: string, currency: string, since: number): Promise<Transaction[]> {
    const from = new Date(since * 1000).toISOString().slice(0, 10);
    const query = `customer_email=${encodeURIComponent(email)}&status=successful&currency=${encodeURIComponent(currency)}&from=${from}`;

    return (await this.call<Transaction[]>("GET", `/transactions?${query}`)).sort((a, b) => Date.parse(b.created_at) - Date.parse(a.created_at));
  }

  async cancel(subscriptionId: string): Promise<void> {
    await this.call("PUT", `/subscriptions/${encodeURIComponent(subscriptionId)}/cancel`);
  }

  private async call<T>(method: string, path: string, body?: unknown): Promise<T> {
    const response = await fetch(`${FlutterwaveApi.host}${path}`, {
      method,
      headers: { Authorization: `Bearer ${this.config.secretKey}`, ...(body ? { "Content-Type": "application/json" } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    });
    if (!response.ok) throw new Error(`Flutterwave answered ${response.status} for ${method} ${path.split("?")[0]}`);

    return ((await response.json()) as { data: T }).data;
  }
}
