export interface Computer {
  machine: string;
  name: string;
  platform: "mac" | "windows";
  activatedAt: number;
  seenAt: number;
}

export type Plan = "monthly" | "annual" | "lifetime";

export interface LicenceInfo {
  plan: Plan;
  endsAt: number | null;
  trial: boolean;
  renews: boolean;
  manageable: boolean;
  /** A Flutterwave subscription, which the account page cancels itself. */
  cancellable: boolean;
}

export interface AccountInfo {
  email: string;
  licensed: boolean;
  licence: LicenceInfo | null;
  computers: Computer[];
  limit: number;
  removalsLeft: number;
}

/** The plans the visitor's country can buy through Flutterwave. Amounts are in whole units of the currency. */
export interface FlutterwaveOffer {
  country: string;
  prices: Partial<Record<Plan, { amount: number; currency: string }>>;
}

export interface CheckoutConfig {
  clientToken: string;
  sandbox: boolean;
  prices: Partial<Record<Plan, string>>;
  limit: number;
  flutterwave: FlutterwaveOffer | null;
}

const messages: Record<string, string> = {
  bad_email: "That email doesn't look right.",
  bad_code: "That code didn't work. Ask for a new one.",
  too_many_codes: "That's a lot of codes. Please try again in an hour.",
  removal_limit: "You've removed as many computers as you can this month. You can remove more next month.",
  signed_out: "You're signed out.",
  no_subscription: "You don't have a plan to manage yet.",
  not_on_sale: "That plan isn't available where you are right now.",
  not_paid: "We couldn't confirm your payment. If you were charged, sign in on your computer in a few minutes, or write to support@toneflix.net.",
  cancel_failed: "We couldn't cancel your plan just now. Please try again in a little while.",
  subscription_gone: "We couldn't find that plan with our payment provider, so it's been taken off your account.",
  paddle_unavailable: "We couldn't reach our payment provider just now. Please try again in a moment.",
};

/** Calls the licence API on this site. Errors carry the server's code, worded for people. */
export class LicenceClient {
  async checkout(): Promise<CheckoutConfig> {
    return this.call("GET", "/api/checkout");
  }

  async sendCode(email: string): Promise<void> {
    await this.call("POST", "/api/code", { email });
  }

  async signIn(email: string, code: string): Promise<void> {
    await this.call("POST", "/api/session", { email, code });
  }

  async signOut(): Promise<void> {
    await this.call("POST", "/api/session/end");
  }

  async account(): Promise<AccountInfo> {
    return this.call("GET", "/api/account");
  }

  async remove(machine: string): Promise<void> {
    await this.call("POST", `/api/account/computers/${encodeURIComponent(machine)}/remove`);
  }

  /** Paddle's page for cancelling the subscription or changing how to pay. */
  async billing(): Promise<string> {
    return (await this.call<{ url: string }>("POST", "/api/account/billing")).url;
  }

  /** Starts a Flutterwave checkout and returns its page. */
  async flutterwaveCheckout(plan: Plan, email: string): Promise<string> {
    return (await this.call<{ url: string }>("POST", "/api/flutterwave/checkout", { plan, email })).url;
  }

  /** Confirms the payment Flutterwave sent the buyer back from, and returns the email the licence is under. */
  async confirmFlutterwave(transactionId: string, txRef: string): Promise<string> {
    return (await this.call<{ email: string }>("POST", "/api/flutterwave/confirm", { transactionId, txRef })).email;
  }

  async cancel(): Promise<void> {
    await this.call("POST", "/api/account/cancel");
  }

  private async call<T>(method: string, path: string, body?: unknown): Promise<T> {
    const response = await fetch(path, {
      method,
      headers: body ? { "Content-Type": "application/json" } : undefined,
      body: body ? JSON.stringify(body) : undefined,
    });

    if (!response.ok) {
      const { error } = (await response.json().catch(() => ({}))) as { error?: string };
      throw new LicenceError(error ?? "server_error", messages[error ?? ""] ?? "Something went wrong. Try again.");
    }

    return response.status === 204 ? (undefined as T) : ((await response.json()) as T);
  }
}

export class LicenceError extends Error {
  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}
