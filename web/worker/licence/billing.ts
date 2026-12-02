/** Cancels a subscription at its payment provider, by the order id its licence holds. */
export interface SubscriptionCanceller {
  cancel(orderId: string): Promise<void>;
}
