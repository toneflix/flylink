import type { Plan } from "../plans";

export interface FlutterwavePlan {
  currency: string;
  plan: Plan;
  plan_id: number;
  amount: number;
  created_at: number;
}

/** The Flutterwave payment plan each FlyyLink plan sells through, per currency. */
export class FlutterwavePlans {
  constructor(private readonly db: D1Database) {}

  async all(): Promise<FlutterwavePlan[]> {
    const { results } = await this.db.prepare("SELECT * FROM flutterwave_plans ORDER BY currency, CASE plan WHEN 'monthly' THEN 0 WHEN 'annual' THEN 1 ELSE 2 END").all<FlutterwavePlan>();

    return results;
  }

  /** The payment plan ids sold in `currency`, by FlyyLink plan. */
  async forCurrency(currency: string): Promise<Partial<Record<Plan, number>>> {
    const { results } = await this.db.prepare("SELECT plan, plan_id FROM flutterwave_plans WHERE currency = ?").bind(currency).all<{ plan: Plan; plan_id: number }>();

    return Object.fromEntries(results.map(({ plan, plan_id: id }) => [plan, id]));
  }

  async save(currency: string, plan: Plan, planId: number, amount: number, now: number): Promise<void> {
    await this.db
      .prepare(
        "INSERT INTO flutterwave_plans (currency, plan, plan_id, amount, created_at) VALUES (?, ?, ?, ?, ?) " +
          "ON CONFLICT (currency, plan) DO UPDATE SET plan_id = excluded.plan_id, amount = excluded.amount, created_at = excluded.created_at",
      )
      .bind(currency, plan, planId, amount, now)
      .run();
  }

  /** Stops selling `currency`'s plans, or only `plan`, and returns how many were removed. */
  async remove(currency: string, plan?: Plan): Promise<number> {
    const result = await this.db
      .prepare("DELETE FROM flutterwave_plans WHERE currency = ? AND (? IS NULL OR plan = ?)")
      .bind(currency, plan ?? null, plan ?? null)
      .run();

    return result.meta.changes ?? 0;
  }
}
