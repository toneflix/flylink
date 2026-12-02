import type { FlutterwaveApi } from "../../licence/flutterwave/api";
import type { FlutterwavePlans } from "../../licence/flutterwave/plans";
import { type Plan, Plans } from "../../licence/plans";
import { CommandGroup, type CommandContext } from "./group";

const names: Record<Plan, string> = { monthly: "Monthly", annual: "Annual", lifetime: "Lifetime" };

/** Flutterwave's payment plans: which prices each currency sells at. */
export class FlutterwaveCommands extends CommandGroup {
  constructor(
    private readonly api: FlutterwaveApi,
    private readonly plans: FlutterwavePlans,
    private readonly configured: boolean,
  ) {
    super();
  }

  handlers() {
    return {
      "flutterwave:plans": (context: CommandContext) => this.list(context),
      "flutterwave:plans:create": (context: CommandContext) => this.create(context),
      "flutterwave:plans:remove": (context: CommandContext) => this.remove(context),
    };
  }

  private async list({ reply }: CommandContext): Promise<void> {
    const plans = await this.plans.all();

    reply.listing({
      columns: [
        { key: "currency", label: "Currency" },
        { key: "plan", label: "Plan" },
        { key: "amount", label: "Price" },
        { key: "id", label: "Flutterwave id" },
        { key: "created", label: "Created" },
      ],
      rows: plans.map((plan) => ({ currency: plan.currency, plan: plan.plan, amount: String(plan.amount), id: String(plan.plan_id), created: FlutterwaveCommands.when(plan.created_at) })),
      page: 1,
      lastPage: 1,
      total: plans.length,
      empty: "No Flutterwave plans yet. Make some with flutterwave:plans:create.",
    });
  }

  private async create({ input, reply, now }: CommandContext): Promise<void> {
    const currency = FlutterwaveCommands.currency(input.argument("currency"));
    const prices = Plans.all.map((plan) => [plan, input.text(plan).trim()] as const).filter(([, price]) => price !== "");
    const wrong = prices.find(([, price]) => !/^\d+(\.\d{1,2})?$/.test(price) || Number(price) <= 0);

    if (!this.configured) return void reply.error("Set FLUTTERWAVE_SECRET_KEY on the worker first.");
    if (!currency) return void reply.error("The currency must be a three-letter code, such as NGN.");
    if (prices.length === 0) return void reply.error("Give at least one price with --monthly, --annual or --lifetime.");
    if (wrong) return void reply.error(`--${wrong[0]} must be a price above zero, such as 3000 or 4.99.`);

    for (const [plan, price] of prices) {
      const amount = Number(price);

      try {
        const created = await this.api.createPaymentPlan({
          name: `FlyyLink ${names[plan]} (${currency})`,
          amount,
          currency,
          interval: plan === "monthly" ? "monthly" : "yearly",
          duration: plan === "lifetime" ? 1 : undefined,
        });

        await this.plans.save(currency, plan, created.id, amount, now);
        reply.success(`${names[plan]} in ${currency} now sells at ${amount} (Flutterwave plan ${created.id}).`);
      } catch (error) {
        reply.error(`Flutterwave didn't make the ${plan} plan in ${currency}, so its old price stays: ${error instanceof Error ? error.message : error}.`);
      }
    }
  }

  private async remove({ input, reply }: CommandContext): Promise<void> {
    const currency = FlutterwaveCommands.currency(input.argument("currency"));
    const plan = input.text("plan");

    if (!currency) return void reply.error("The currency must be a three-letter code, such as NGN.");
    if (!plan && !input.flag("force")) return void reply.error(`Pass --force to stop selling every plan in ${currency}, or choose one with --plan.`);

    const removed = await this.plans.remove(currency, Plans.isPlan(plan) ? plan : undefined);
    if (removed === 0) return void reply.error(`Nothing in ${currency} was on sale through Flutterwave.`);

    reply.success(`Stopped selling ${removed === 1 && plan ? plan : `${removed} plan${removed === 1 ? "" : "s"}`} in ${currency}. People already subscribed keep renewing.`);
  }

  private static currency(value: string): string | null {
    const currency = value.trim().toUpperCase();

    return /^[A-Z]{3}$/.test(currency) ? currency : null;
  }
}
