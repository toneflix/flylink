export type Plan = "monthly" | "annual" | "lifetime";

/** Paddle subscription statuses that let computers in. */
const paying = ["active", "trialing", "past_due"];

const day = 24 * 60 * 60;

/** The plans on sale and the Paddle price each one sells through. A plan without a price isn't on sale. */
export class Plans {
  static readonly all: Plan[] = ["monthly", "annual", "lifetime"];

  /**
   * How long a Flutterwave subscription keeps working past its due date while the renewal charge lands.
   * Flutterwave doesn't say when a subscription ends, so its licences lapse on their own after this.
   */
  static readonly renewalGrace = 2 * day;

  constructor(private readonly prices: Partial<Record<Plan, string>>) {}

  /** The price of each plan on sale. */
  onSale(): Partial<Record<Plan, string>> {
    return Object.fromEntries(Plans.all.filter((plan) => this.prices[plan]).map((plan) => [plan, this.prices[plan]]));
  }

  planFor(priceId: string | undefined): Plan | null {
    return Plans.all.find((plan) => priceId && this.prices[plan] === priceId) ?? null;
  }

  static isPlan(value: string): value is Plan {
    return (Plans.all as string[]).includes(value);
  }

  /**
   * Whether a subscription in Paddle's `status` lets computers in. Paddle runs trials and payment retries, so its
   * status decides, except that a trial whose first payment failed hasn't converted and doesn't count.
   */
  static covers(status: string, unpaidTrial: boolean): boolean {
    return paying.includes(status) && !(status === "past_due" && unpaidTrial);
  }

  /** When a subscription paid at `paidAt` is due again, on the same day of the month or the month's last day. */
  static nextDue(plan: Plan, paidAt: number): number {
    if (plan === "lifetime") return paidAt;

    const due = new Date(paidAt * 1000);
    const dayOfMonth = due.getUTCDate();
    due.setUTCDate(1);
    due.setUTCMonth(due.getUTCMonth() + (plan === "monthly" ? 1 : 12));

    const lastDay = new Date(Date.UTC(due.getUTCFullYear(), due.getUTCMonth() + 1, 0)).getUTCDate();
    due.setUTCDate(Math.min(dayOfMonth, lastDay));

    return Math.floor(due.getTime() / 1000);
  }

  /** SQL that is true while the licence row under `alias` lets computers in. */
  static current(alias = ""): string {
    const column = (name: string) => `${alias ? `${alias}.` : ""}${name}`;

    return (
      `${column("status")} = 'active' AND ` +
      `(${column("provider")} <> 'flutterwave' OR ${column("ends_at")} IS NULL OR ${column("ends_at")} + ${Plans.renewalGrace} > unixepoch())`
    );
  }
}
