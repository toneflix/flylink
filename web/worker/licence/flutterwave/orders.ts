import type { Plan } from "../plans";

export interface FlutterwaveOrder {
  tx_ref: string;
  email: string;
  plan: Plan;
  plan_id: number;
  amount: number;
  currency: string;
  transaction_id: string | null;
  subscription_id: string | null;
  created_at: number;
}

/** The Flutterwave checkouts the site started, and the transaction and subscription each one became. */
export class FlutterwaveOrders {
  static readonly prefix = "flyylink_";

  constructor(private readonly db: D1Database) {}

  static isOurs(txRef: string | undefined): txRef is string {
    return !!txRef?.startsWith(FlutterwaveOrders.prefix);
  }

  async add(order: Omit<FlutterwaveOrder, "tx_ref" | "transaction_id" | "subscription_id" | "created_at">, now: number): Promise<string> {
    const txRef = `${FlutterwaveOrders.prefix}${crypto.randomUUID()}`;

    await this.db
      .prepare("INSERT INTO flutterwave_orders (tx_ref, email, plan, plan_id, amount, currency, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)")
      .bind(txRef, order.email, order.plan, order.plan_id, order.amount, order.currency, now)
      .run();

    return txRef;
  }

  find(txRef: string): Promise<FlutterwaveOrder | null> {
    return this.db.prepare("SELECT * FROM flutterwave_orders WHERE tx_ref = ?").bind(txRef).first<FlutterwaveOrder>();
  }

  /** The paid orders of `email` on a payment plan, newest first. */
  async paidFor(email: string, planId: number): Promise<FlutterwaveOrder[]> {
    const { results } = await this.db
      .prepare("SELECT * FROM flutterwave_orders WHERE email = ? AND plan_id = ? AND transaction_id IS NOT NULL ORDER BY created_at DESC")
      .bind(email, planId)
      .all<FlutterwaveOrder>();

    return results;
  }

  async paid(txRef: string, transactionId: string, subscriptionId: string | null): Promise<void> {
    await this.db
      .prepare("UPDATE flutterwave_orders SET transaction_id = ?, subscription_id = COALESCE(?, subscription_id) WHERE tx_ref = ?")
      .bind(transactionId, subscriptionId, txRef)
      .run();
  }
}
