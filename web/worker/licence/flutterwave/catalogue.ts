import type { Settings } from "../../settings";
import { type Plan, Plans } from "../plans";
import type { FlutterwaveApi, PaymentPlan } from "./api";
import type { FlutterwavePlans } from "./plans";

/** A plan's price through Flutterwave. `amount` is in whole units of `currency`, such as naira. */
export interface LocalPrice {
  amount: number;
  currency: string;
}

/** The country's plans on sale through Flutterwave. */
export interface FlutterwaveOffer {
  country: string;
  prices: Partial<Record<Plan, LocalPrice>>;
}

const cacheSeconds = 10 * 60;
const cache = new Map<number, { plan: Promise<PaymentPlan>; until: number }>();

/**
 * Which countries pay through Flutterwave and what each plan costs there. The countries are the
 * `flutterwave_countries` setting. Each pays in its own currency when there are payment plans in it,
 * and otherwise in USD. The plans are made with `flutterwave:plans:create`.
 */
export class FlutterwaveCatalogue {
  /** The countries offered Flutterwave until `flutterwave_countries` is set. */
  static readonly defaultCountries = ["NG", "GH", "KE", "ZA", "UG", "TZ", "RW", "ZM", "MW", "EG", "CM", "CI", "SN"];

  /** The currency Flutterwave charges in each country it supports, beyond the USD fallback. */
  static readonly currencies: Record<string, string> = {
    NG: "NGN",
    GH: "GHS",
    KE: "KES",
    ZA: "ZAR",
    UG: "UGX",
    TZ: "TZS",
    RW: "RWF",
    ZM: "ZMW",
    MW: "MWK",
    EG: "EGP",
    CM: "XAF",
    GA: "XAF",
    CI: "XOF",
    SN: "XOF",
    BJ: "XOF",
    BF: "XOF",
    TG: "XOF",
    ML: "XOF",
  };

  constructor(
    private readonly api: FlutterwaveApi,
    private readonly plans: FlutterwavePlans,
    private readonly settings: Settings,
  ) {}

  async offer(country: string | null, now: number): Promise<FlutterwaveOffer | null> {
    if (!country || !(await this.supports(country))) return null;

    const prices: Partial<Record<Plan, LocalPrice>> = {};
    for (const plan of Plans.all) {
      const price = await this.price(country, plan, now);
      if (price) prices[plan] = { amount: price.amount, currency: price.currency };
    }

    return Object.keys(prices).length > 0 ? { country, prices } : null;
  }

  /** The active payment plan behind `plan` in `country`, or null when it isn't sold there. */
  async price(country: string | null, plan: Plan, now: number): Promise<PaymentPlan | null> {
    if (!country || !(await this.supports(country))) return null;

    const currency = FlutterwaveCatalogue.currencies[country] ?? "USD";
    let id: number | undefined;

    try {
      const local = await this.plans.forCurrency(currency);
      const sold = Object.keys(local).length > 0 || currency === "USD" ? local : await this.plans.forCurrency("USD");
      id = sold[plan];
      if (!id) return null;

      const found = await this.lookup(id, now);

      return found.status === "active" && found.amount > 0 ? found : null;
    } catch (error) {
      if (id) cache.delete(id);
      console.error(error);

      return null;
    }
  }

  private async supports(country: string): Promise<boolean> {
    return (await this.settings.list("flutterwave_countries")).some((code) => code.toUpperCase() === country);
  }

  private lookup(id: number, now: number): Promise<PaymentPlan> {
    const cached = cache.get(id);
    if (cached && cached.until > now) return cached.plan;

    const plan = this.api.paymentPlan(id);
    cache.set(id, { plan, until: now + cacheSeconds });

    return plan;
  }
}
