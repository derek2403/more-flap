// Shared pieces of the mock hosts used by the state e2e pages (bundled; browser only).

/** The template runtime's i18n: locale, then the manifest's first locale, then en, then the fallback. */
export function makeI18n(messages, locale, defaultLocale) {
  return {
    locale,
    t(key, fallback, params) {
      const text = messages[locale]?.[key] ?? messages[defaultLocale]?.[key] ?? messages.en?.[key] ?? fallback ?? key;
      if (!params) return text;
      return Object.entries(params).reduce((acc, [name, value]) => acc.replaceAll(`{${name}}`, String(value)), text);
    },
  };
}

const plain = (value) => {
  if (typeof value === "bigint") return value.toString();
  if (Array.isArray(value)) return value.map(plain);
  if (value && typeof value === "object") {
    const out = {};
    for (const [k, v] of Object.entries(value)) if (k !== "abi") out[k] = plain(v);
    return out;
  }
  return value;
};

/** Host calls, recorded for the runner as { name, fn, args } with bigints as strings. */
export function recorder() {
  const calls = (globalThis.__MORE_CALLS__ = []);
  return (name, fn, args) => calls.push({ name, fn: fn ?? null, args: plain(args ?? []) });
}

export const never = () => new Promise(() => undefined);
export const later = (value, ms = 15) => new Promise((resolve) => { setTimeout(() => resolve(value), ms); });

/** Wallet in one of the three fixture states; connect and switch are recorded only. */
export function makeWallet(kind, address, note) {
  const connected = kind !== "guest";
  return {
    address: connected ? address : undefined,
    chainId: kind === "wrong-network" ? 56 : connected ? 97 : undefined,
    chainLabel: kind === "wrong-network" ? "BNB Chain" : "BNB Smart Chain Testnet",
    requiredChainId: 97,
    requiredChainLabel: "BNB Smart Chain Testnet",
    isConnected: connected,
    isWrongNetwork: kind === "wrong-network",
    canSwitchChain: true,
    isSwitchingChain: false,
    balance: "0",
    connect() { note("connect"); },
    disconnect() { note("disconnect"); },
    async switchChain() { note("switchChain"); },
  };
}

export const rejection = () => Object.assign(new Error("User rejected the request."), { code: 4001 });
export const notify = { success() {}, error() {}, info() {}, warning() {} };
