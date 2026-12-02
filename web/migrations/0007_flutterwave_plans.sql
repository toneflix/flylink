-- The Flutterwave payment plan each FlyyLink plan sells through, per currency, made with flutterwave:plans:create.
CREATE TABLE flutterwave_plans (
  currency TEXT NOT NULL,
  plan TEXT NOT NULL,
  plan_id INTEGER NOT NULL,
  amount REAL NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (currency, plan)
);
