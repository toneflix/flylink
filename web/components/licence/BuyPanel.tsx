"use client";

import { Check, ShoppingBag } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { type FlutterwaveOffer, type LicenceInfo, LicenceClient, LicenceError, type Plan } from "./api";
import { BuySkeleton, Spinner } from "./Loaders";
import { useAccount } from "./session";
import { PaddleCheckout, type PlanPrice } from "./paddle";

const plans: Record<Plan, { name: string; per: string; perks: string[] }> = {
  monthly: { name: "Monthly", per: "a month", perks: ["Phones and TVs are always free", "Cancel whenever you like"] },
  annual: { name: "Annual", per: "a year", perks: ["Phones and TVs are always free", "Cancel whenever you like"] },
  lifetime: { name: "Lifetime", per: "once", perks: ["Phones and TVs are always free", "Every future update included"] },
};

function computersPerk(limit: number): string {
  return limit === 1 ? "Use it on one Mac or PC" : `Use it on up to ${limit} Macs and PCs`;
}

function date(seconds: number): string {
  return new Date(seconds * 1000).toLocaleDateString(undefined, { day: "numeric", month: "long", year: "numeric" });
}

/** Why someone who is signed in can't buy `plan`, or null when they can. */
function blocked(licence: LicenceInfo | null | undefined, plan: Plan): { label: string; reason: string; action?: string } | null {
  if (!licence) return null;
  if (licence.plan === "lifetime") return { label: "You own FlyyLink", reason: "You already have FlyyLink for life, so there's nothing more to buy." };

  const name = plans[licence.plan].name.toLowerCase();
  if (licence.trial) {
    const until = licence.endsAt ? ` until ${date(licence.endsAt)}` : "";

    return { label: "You're on a free trial", reason: `You're trying the ${name} plan for free${until}.`, action: "change or cancel it" };
  }
  if (licence.plan === plan) return { label: "Your current plan", reason: `You're already on the ${name} plan.`, action: "manage it" };
  if (licence.cancellable && plan !== "lifetime") {
    return { label: "You already have a plan", reason: "You already have a plan that renews. To switch, cancel it first and choose a new plan once it ends.", action: "cancel it" };
  }

  return null;
}

type Method = "flutterwave" | "paddle";

const client = new LicenceClient();

/** Flutterwave's prices, worded the way Paddle's are. */
function localPrices(offer: FlutterwaveOffer): Partial<Record<Plan, PlanPrice>> {
  return Object.fromEntries(
    Object.entries(offer.prices).map(([plan, { amount, currency }]) => [
      plan,
      { label: new Intl.NumberFormat(undefined, { style: "currency", currency, currencyDisplay: "narrowSymbol", minimumFractionDigits: amount % 1 === 0 ? 0 : 2, maximumFractionDigits: amount % 1 === 0 ? 0 : 2 }).format(amount), amount },
    ]),
  );
}

/** What the switch between Flutterwave and Paddle calls each one. */
function methodName(method: Method, offer: FlutterwaveOffer | null): string {
  if (method === "paddle") return "Card or PayPal";

  const currency = Object.values(offer?.prices ?? {})[0]?.currency;

  return currency && currency !== "USD" ? `Pay in ${currency}` : "Pay with Flutterwave";
}

/** The payment Flutterwave sent the buyer back from, read once and taken off the address. */
function flutterwaveReturn(): { status: string; transactionId: string | null; txRef: string } | null {
  const query = new URLSearchParams(window.location.search);
  const txRef = query.get("tx_ref");
  if (!txRef?.startsWith("flyylink_")) return null;

  window.history.replaceState(null, "", window.location.pathname);

  return { status: query.get("status") ?? "", transactionId: query.get("transaction_id"), txRef };
}

/** How much a year on the annual plan saves over twelve months, as a whole percentage. */
function annualSaving(prices: Partial<Record<Plan, PlanPrice>>): number {
  const { monthly, annual } = prices;
  if (!monthly || !annual || monthly.amount <= 0) return 0;

  return Math.round((1 - annual.amount / (monthly.amount * 12)) * 100);
}

export function BuyPanel() {
  const checkout = useRef<PaddleCheckout | null>(null);
  const [paddlePlans, setPaddlePlans] = useState<Plan[]>([]);
  const [paddlePrices, setPaddlePrices] = useState<Partial<Record<Plan, PlanPrice>>>({});
  const [offer, setOffer] = useState<FlutterwaveOffer | null>(null);
  const [method, setMethod] = useState<Method>("paddle");
  const [plan, setPlan] = useState<Plan>("annual");
  const [email, setEmail] = useState("");
  const [redirecting, setRedirecting] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [limit, setLimit] = useState<number>();
  const [boughtBy, setBoughtBy] = useState<string | null>(null);
  const [error, setError] = useState<string>();
  const [paddleError, setPaddleError] = useState(false);
  const [loaded, setLoaded] = useState(false);
  const account = useAccount();

  useEffect(() => {
    const returned = flutterwaveReturn();
    if (returned?.transactionId && (returned.status === "successful" || returned.status === "completed")) {
      setConfirming(true);
      client
        .confirmFlutterwave(returned.transactionId, returned.txRef)
        .then(setBoughtBy)
        .catch((e) => setError(e instanceof LicenceError ? e.message : "Something went wrong. Try again."))
        .finally(() => setConfirming(false));
    } else if (returned) {
      setError("Your payment didn't go through. You can try again whenever you're ready.");
    }

    client
      .checkout()
      .then((config) => {
        checkout.current = new PaddleCheckout(config);
        setLimit(config.limit);
        setPaddlePlans(checkout.current.plans());
        if (config.flutterwave) {
          setOffer(config.flutterwave);
          setMethod("flutterwave");
        }

        return checkout.current.prices().catch((e) => {
          if (!config.flutterwave) throw e;

          setPaddlePlans([]);

          return {};
        });
      })
      .then(setPaddlePrices)
      .catch(() => {
        setPaddleError(true);
        setError((current) => current ?? "Buying isn't open yet. Check back soon.");
      })
      .finally(() => setLoaded(true));
  }, []);

  const onSale = useMemo(
    () => (method === "flutterwave" && offer ? (["monthly", "annual", "lifetime"] as Plan[]).filter((option) => offer.prices[option]) : paddlePlans),
    [method, offer, paddlePlans],
  );
  const prices = useMemo(() => (method === "flutterwave" && offer ? localPrices(offer) : paddlePrices), [method, offer, paddlePrices]);

  useEffect(() => {
    if (onSale.length > 0 && !onSale.includes(plan)) setPlan(onSale.includes("annual") ? "annual" : onSale[0]);
  }, [onSale, plan]);

  function buy() {
    if (method === "paddle") {
      checkout.current?.open(plan, (paid) => setBoughtBy(paid ?? ""));

      return;
    }

    setRedirecting(true);
    setError(undefined);
    client
      .flutterwaveCheckout(plan, account?.email ?? email)
      .then((url) => window.location.assign(url))
      .catch((e) => {
        setRedirecting(false);
        setError(e instanceof LicenceError ? e.message : "Something went wrong. Try again.");
      });
  }

  if (boughtBy !== null) {
    return (
      <div className="licence-panel">
        <h2>Thank you!</h2>
        <p className="lead">
          Open FlyyLink on your computer and sign in with {boughtBy || "the email you used"}.
        </p>
      </div>
    );
  }

  if (!loaded || account === undefined || confirming) return <BuySkeleton />;

  const saving = annualSaving(prices);
  const details = plans[plan];
  const price = prices[plan];
  const perks = limit ? [computersPerk(limit), ...details.perks] : details.perks;
  const block = blocked(account?.licence, plan);
  const needsEmail = method === "flutterwave" && !account;
  const ready = method === "flutterwave" ? !needsEmail || /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim()) : !!checkout.current && !paddleError;

  return (
    <div className="licence-panel">
      {offer && paddlePlans.length > 0 && (
        <div className="plan-switch" role="radiogroup" aria-label="How to pay">
          {(["flutterwave", "paddle"] as Method[]).map((option) => (
            <button key={option} role="radio" aria-checked={option === method} className={option === method ? "active" : ""} onClick={() => setMethod(option)}>
              {methodName(option, offer)}
            </button>
          ))}
        </div>
      )}

      {onSale.length > 1 && (
        <div className="plan-switch" role="radiogroup" aria-label="Plan">
          {onSale.map((option) => (
            <button key={option} role="radio" aria-checked={option === plan} className={option === plan ? "active" : ""} onClick={() => setPlan(option)}>
              {plans[option].name}
              {option === "annual" && saving > 0 && <span className="plan-saving">-{saving}%</span>}
            </button>
          ))}
        </div>
      )}

      {onSale.length <= 1 && <span className="eyebrow">{details.name}</span>}
      <div className="price-row">
        {price && <p className="price">{price.label}</p>}
        {price && <p className="price-note">{details.per}</p>}
      </div>
      {price?.trial && <p className="price-note">Your first {price.trial} are free</p>}

      <ul className="checks">
        {perks.map((perk) => (
          <li key={perk}>
            <Check size={18} />
            {perk}
          </li>
        ))}
      </ul>

      {needsEmail && (
        <input
          className="input"
          type="email"
          placeholder="Your email"
          autoComplete="email"
          aria-label="Email"
          value={email}
          onChange={(event) => setEmail(event.target.value)}
        />
      )}
      {needsEmail && <p className="price-note">You'll sign in to FlyyLink on your computer with this email.</p>}

      <button
        className="button button-primary"
        disabled={!ready || onSale.length === 0 || !!block || redirecting}
        onClick={buy}
      >
        {redirecting ? <Spinner size={18} /> : <ShoppingBag size={18} />}
        {block?.label ?? (plan === "lifetime" ? "Buy FlyyLink" : price?.trial ? "Try it free" : "Subscribe")}
      </button>
      {block && (
        <p className="price-note">
          {block.reason}
          {block.action && (
            <>
              {" "}
              You can {block.action} from <Link href="/account">your account</Link>.
            </>
          )}
        </p>
      )}
      {error && <p className="form-error">{error}</p>}
    </div>
  );
}
