import { HttpError } from "../../http";
import type { SubscriptionCanceller } from "../billing";
import { Plans } from "../plans";
import type { Licence, LicenceStore } from "../store";
import type { FlutterwaveApi, Transaction } from "./api";
import { type FlutterwaveOrder, FlutterwaveOrders } from "./orders";

const provider = "flutterwave";
const day = 24 * 60 * 60;

/** How far before our due date a renewal charge counts towards it, since Flutterwave keeps its own schedule. */
const renewalWindow = 7 * day;

/** How long a lapsed subscription that Flutterwave still has active is checked for a late payment. */
const lateRetries = 14 * day;

/**
 * Turns Flutterwave payments into licences. A lifetime payment adds one for good. A subscription's licence
 * runs to its next due date, and each renewal charge found after that moves it on; Flutterwave cancels a
 * subscription whose renewal keeps failing, so a licence with no new charge lapses after `Plans.renewalGrace`.
 */
export class FlutterwaveLicences implements SubscriptionCanceller {
  constructor(
    private readonly api: FlutterwaveApi,
    private readonly orders: FlutterwaveOrders,
    private readonly store: LicenceStore,
  ) {}

  /** Grants what a verified first payment of one of the site's checkouts paid for, and returns its order. */
  async settle(transaction: Transaction, now: number): Promise<FlutterwaveOrder | null> {
    if (transaction.status !== "successful" || !FlutterwaveOrders.isOurs(transaction.tx_ref)) return null;

    const order = await this.orders.find(transaction.tx_ref);
    if (!order || transaction.currency !== order.currency || transaction.amount < order.amount) {
      console.warn(`Flutterwave transaction ${transaction.id} doesn't match its order ${transaction.tx_ref}`);

      return null;
    }

    if (await this.store.isDeletedOrder(provider, order.tx_ref)) return null;

    const transactionId = String(transaction.id);
    const account = await this.store.accountFor(order.email, now);

    if (order.plan === "lifetime") {
      await this.orders.paid(order.tx_ref, transactionId, null);
      await this.store.addLicence(account.id, provider, order.tx_ref, now);

      return order;
    }

    const subscription = order.subscription_id ? null : await this.api.subscriptionFor(transactionId).catch(() => null);
    await this.orders.paid(order.tx_ref, transactionId, subscription ? String(subscription.id) : null);
    if (await this.store.findLicenceByOrder(provider, order.tx_ref)) return order;

    await this.store.saveSubscription(
      {
        provider,
        accountId: account.id,
        orderId: order.tx_ref,
        customerId: null,
        plan: order.plan,
        status: "active",
        trial: false,
        endsAt: Plans.nextDue(order.plan, FlutterwaveLicences.seconds(transaction.created_at)),
        renews: true,
        syncedAt: now,
      },
      now,
    );

    return order;
  }

  /**
   * Checks every subscription that has come due, so renewals and lapses don't depend on a webhook arriving.
   * One that lapsed while Flutterwave still had it active keeps being checked for a while, in case a late retry paid.
   */
  async renewDue(now: number, email?: string): Promise<void> {
    for (const licence of await this.store.subscriptionsDue(provider, now + day, lateRetries, email)) {
      try {
        await this.renew(licence, now);
      } catch (error) {
        console.error(error);
      }
    }
  }

  /** Flutterwave says the person cancelled their subscription to a payment plan. */
  async cancelled(email: string, planId: number): Promise<void> {
    for (const order of await this.orders.paidFor(email, planId)) await this.store.setRenews(provider, order.tx_ref, false);
  }

  /** Cancels the subscription behind a licence. It keeps working until its paid period ends. */
  async cancel(orderId: string): Promise<void> {
    const order = await this.orders.find(orderId);
    const subscriptionId = order ? await this.subscriptionId(order) : null;
    if (!subscriptionId) throw new HttpError(409, "cancel_failed");

    await this.api.cancel(subscriptionId);
    await this.store.setRenews(provider, orderId, false);
  }

  private async renew(licence: Licence, now: number): Promise<void> {
    const order = await this.orders.find(licence.order_id);
    if (!order) return;

    const endsAt = licence.ends_at ?? now;
    const subscriptionId = await this.subscriptionId(order);
    const subscription = subscriptionId ? (await this.api.subscriptions(order.email, order.plan_id)).find((found) => String(found.id) === subscriptionId) : undefined;
    const charge = await this.renewalCharge(order, endsAt - renewalWindow);
    const nextDue = charge ? Plans.nextDue(order.plan, FlutterwaveLicences.seconds(charge.created_at)) : endsAt;
    const renewed = nextDue > endsAt;
    const lapsed = !renewed && now >= endsAt + Plans.renewalGrace;

    await this.store.saveSubscription(
      {
        provider,
        accountId: licence.account_id,
        orderId: order.tx_ref,
        customerId: null,
        plan: order.plan,
        status: lapsed ? "ended" : "active",
        trial: false,
        endsAt: nextDue,
        renews: subscription ? subscription.status === "active" : licence.renews === 1,
        syncedAt: now,
      },
      now,
    );
  }

  /**
   * A successful charge since `since` that renews the order: the order's currency, its amount or the payment plan's
   * amount now (Flutterwave charges a changed price from the next renewal), and not the first charge of another FlyyLink order.
   */
  private async renewalCharge(order: FlutterwaveOrder, since: number): Promise<Transaction | undefined> {
    const plan = await this.api.paymentPlan(order.plan_id).catch(() => null);
    const amounts = [order.amount, plan?.amount];

    return (await this.api.charges(order.email, order.currency, since)).find(
      (found) =>
        amounts.includes(found.amount) &&
        (found.plan == null || found.plan === order.plan_id) &&
        (found.tx_ref === order.tx_ref || !FlutterwaveOrders.isOurs(found.tx_ref)) &&
        FlutterwaveLicences.seconds(found.created_at) >= since,
    );
  }

  private async subscriptionId(order: FlutterwaveOrder): Promise<string | null> {
    if (order.subscription_id || !order.transaction_id) return order.subscription_id;

    const subscription = await this.api.subscriptionFor(order.transaction_id);
    if (!subscription) return null;

    await this.orders.paid(order.tx_ref, order.transaction_id, String(subscription.id));

    return String(subscription.id);
  }

  private static seconds(iso: string): number {
    return Math.floor(Date.parse(iso) / 1000);
  }
}
