"use client";

import { CircleX, CreditCard, Laptop, LogOut, Monitor } from "lucide-react";
import { type FormEvent, useCallback, useEffect, useState } from "react";
import { type AccountInfo, LicenceClient, LicenceError, type LicenceInfo } from "./api";
import { AccountSkeleton, Spinner } from "./Loaders";
import { Session } from "./session";

const client = new LicenceClient();

type Step = { name: "loading" } | { name: "email" } | { name: "code"; email: string } | { name: "account"; info: AccountInfo };

function date(seconds: number): string {
  return new Date(seconds * 1000).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });
}

function planLine(licence: LicenceInfo | null): string {
  if (!licence) return "No plan yet";
  if (licence.plan === "lifetime" || licence.endsAt === null) return "Lifetime licence";

  const name = licence.plan === "monthly" ? "Monthly plan" : "Annual plan";
  if (licence.trial) return `${name}, free trial until ${date(licence.endsAt)}`;

  if (licence.renews && licence.endsAt * 1000 < Date.now()) return `${name}, renewing now`;

  return `${name}, ${licence.renews ? "renews" : "ends"} ${date(licence.endsAt)}`;
}

export function AccountPanel() {
  const [step, setStep] = useState<Step>({ name: "loading" });
  const [error, setError] = useState<string>();
  /** What the person is waiting on, such as "send" or a computer's id, so that button shows a spinner. */
  const [pending, setPending] = useState<string | null>(null);
  const [cancelling, setCancelling] = useState(false);
  const busy = pending !== null;

  const load = useCallback(async () => {
    try {
      const info = await client.account();
      Session.changed(info);
      setStep({ name: "account", info });
    } catch {
      setStep({ name: "email" });
    }
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  /** Opens Paddle's billing page. A plan Paddle no longer knows is gone from the account, so the panel reloads to show that. */
  async function openBilling() {
    try {
      window.location.assign(await client.billing());
    } catch (e) {
      if (e instanceof LicenceError && e.code === "subscription_gone") await load();

      throw e;
    }
  }

  async function run(key: string, action: () => Promise<void>) {
    setPending(key);
    setError(undefined);

    try {
      await action();
    } catch (e) {
      setError(e instanceof LicenceError ? e.message : "Something went wrong. Try again.");
    } finally {
      setPending(null);
    }
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const field = new FormData(event.currentTarget);

    if (step.name === "email") {
      const email = String(field.get("email"));
      run("submit", async () => {
        await client.sendCode(email);
        setStep({ name: "code", email });
      });
    } else if (step.name === "code") {
      run("submit", async () => {
        await client.signIn(step.email, String(field.get("code")));
        await load();
      });
    }
  }

  if (step.name === "loading") return <AccountSkeleton />;

  if (step.name === "email" || step.name === "code") {
    return (
      <form className="licence-panel" onSubmit={submit}>
        <h2>Sign in</h2>
        {step.name === "email" ? (
          <input className="input" name="email" type="email" placeholder="Email" autoComplete="email" required />
        ) : (
          <>
            <p className="lead">We sent a code to {step.email}.</p>
            <input className="input" name="code" inputMode="numeric" placeholder="Code" autoComplete="one-time-code" required />
          </>
        )}
        <button className="button button-primary" disabled={busy}>
          {pending === "submit" && <Spinner />}
          {step.name === "email" ? "Send code" : "Sign in"}
        </button>
        {error && <p className="form-error">{error}</p>}
      </form>
    );
  }

  const { info } = step;

  return (
    <div className="licence-panel">
      <div className="account-head">
        <div>
          <h2>{info.email}</h2>
          <p className="price-note">{planLine(info.licence)}</p>
        </div>
        <button className="button button-ghost" disabled={busy} onClick={() => run("signOut", async () => { await client.signOut(); Session.changed(null); setStep({ name: "email" }); })}>
          {pending === "signOut" ? <Spinner size={16} /> : <LogOut size={16} />}
          Sign out
        </button>
      </div>

      {!info.licensed && (
        <a className="button button-primary" href="/buy">
          Buy FlyyLink
        </a>
      )}

      {info.licence?.manageable && (
        <button className="button button-ghost" disabled={busy} onClick={() => run("billing", openBilling)}>
          {pending === "billing" ? <Spinner size={16} /> : <CreditCard size={16} />}
          Manage plan
        </button>
      )}

      {info.licence?.cancellable && !cancelling && (
        <button className="button button-ghost" disabled={busy} onClick={() => setCancelling(true)}>
          <CircleX size={16} />
          Cancel plan
        </button>
      )}

      {info.licence?.cancellable && cancelling && (
        <div className="cancel-confirm">
          <p className="price-note">
            {info.licence.endsAt
              ? `Your plan will stop renewing, and your computers keep working until ${date(info.licence.endsAt)}.`
              : "Your plan will stop renewing."}
          </p>
          <div className="cancel-actions">
            <button className="button button-ghost" disabled={busy} onClick={() => setCancelling(false)}>
              Keep my plan
            </button>
            <button
              className="button button-primary"
              disabled={busy}
              onClick={() => run("cancel", async () => { await client.cancel(); setCancelling(false); await load(); })}
            >
              {pending === "cancel" && <Spinner size={16} />}
              Cancel plan
            </button>
          </div>
        </div>
      )}

      {info.licensed && (
        <>
          <h3>
            Computers <span className="price-note">{info.computers.length} of {info.limit}</span>
          </h3>
          {info.computers.length === 0 && <p className="price-note">Sign in on a Mac or PC to add it.</p>}
          <ul className="computers">
            {info.computers.map((computer) => (
              <li key={computer.machine}>
                {computer.platform === "mac" ? <Laptop size={22} /> : <Monitor size={22} />}
                <div>
                  <strong>{computer.name}</strong>
                  <span>Last seen {date(computer.seenAt)}</span>
                </div>
                <button
                  className="button button-ghost"
                  disabled={busy || info.removalsLeft === 0}
                  onClick={() => run(computer.machine, async () => { await client.remove(computer.machine); await load(); })}
                >
                  {pending === computer.machine && <Spinner size={16} />}
                  Remove
                </button>
              </li>
            ))}
          </ul>
          <p className="price-note">{info.removalsLeft} removals left this month.</p>
        </>
      )}

      {error && <p className="form-error">{error}</p>}
    </div>
  );
}
