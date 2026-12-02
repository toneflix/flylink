-- Flutterwave checkouts, keyed by the tx_ref the site gave each one, so a payment is matched to the plan and price it was for.
CREATE TABLE flutterwave_orders (
  tx_ref TEXT PRIMARY KEY,
  email TEXT NOT NULL,
  plan TEXT NOT NULL,
  plan_id INTEGER NOT NULL,
  amount REAL NOT NULL,
  currency TEXT NOT NULL,
  transaction_id TEXT,
  subscription_id TEXT,
  created_at INTEGER NOT NULL
);

CREATE INDEX flutterwave_orders_email ON flutterwave_orders(email, plan_id);
