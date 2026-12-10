#!/usr/bin/env node
// MarketLauncher ABI for the Launcher UI target, written from the signatures in docs/SPEC-FLAP.md §4
// (§4.4 escrow, §4.5 creator, §4.6 open rule, §4.8 settlement, §4.9 views, §4.12 Guardian, §4.13 events
// and errors) and §2.1 (OpenPreview). This is a stand-in until the contracts are compiled: an integrator
// regenerates LauncherABI.json from contracts/out once MarketLauncher exists.
//
// Usage: node flap-ui/scripts/launcher-abi.mjs --template <flap template checkout> [--check]
//   writes flap-ui/launcher/LauncherABI.json (or, with --check, fails if the file is out of date).
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

export const LAUNCHER_SIGNATURES = [
  "struct OpenPreview { uint256 blocker; bool priceFresh; uint256 price; uint256 matchedLeverage; uint256 matchedDollar; uint256 backingUsed; uint256 poolToken; uint256 totalSupply; uint256 poolQuote; uint256 launchFee; bool meetsFloor; uint256 quoteUsdWad; uint256 floorUsdWad; uint16 multiplierBps; }",
  // §4.4 escrow
  "function deposit(uint8 side, uint256 amount)",
  "function depositFrom(address account, uint8 side, uint256 amount)",
  "function withdrawEscrow(uint8 side, uint256 amount)",
  // §4.5 creator
  "function addBacking(uint256 amount)",
  "function addFeeBudget(uint256 amount)",
  "function addQuoteBudget(uint256 amount) payable",
  "function addBudgetFrom(address account, uint8 kind, uint256 amount) payable",
  "function cancel()",
  // §4.6 / §4.7
  "function canOpen() view returns (bool)",
  "function openBlocker() view returns (uint256 code)",
  "function abort()",
  "function open()",
  // §4.8 settlement
  "function settle(address account)",
  "function settleMany(address[] accounts)",
  "function withdraw()",
  "function withdrawTo(address to)",
  // §4.9 Launcher page reads
  "function stock() view returns (address)",
  "function tierBps() view returns (uint256)",
  "function deadline() view returns (uint256)",
  "function status() view returns (uint256)",
  "function leverageTotal() view returns (uint256)",
  "function dollarTotal() view returns (uint256)",
  "function matchedLeverage() view returns (uint256)",
  "function priceFresh() view returns (bool)",
  "function token() view returns (address)",
  "function expectedToken() view returns (address)",
  "function leverageOf(address account) view returns (uint256)",
  "function dollarOf(address account) view returns (uint256)",
  "function withdrawableOf(address account) view returns (uint256)",
  "function tokenClaimableOf(address account) view returns (uint256)",
  // §4.9 Mini App reads (market() and openingTerms() are left out: see docs/BUILD-NOTES.md)
  "function preview() view returns (OpenPreview)",
  "function stakeClaimableOf(address account) view returns (uint256)",
  "function creatorBudgets() view returns (uint256 backing, uint256 fee, uint256 quote)",
  "function withdrawLock() view returns (uint256)",
  "function opened() view returns (bool)",
  "function backingStock() view returns (uint256)",
  "function backingUsed() view returns (uint256)",
  "function matchedDollar() view returns (uint256)",
  "function description() view returns (string)",
  // §4.12 Guardian
  "function rescue(address token, address to, uint256 amount)",
  // §4.13 events
  "event Escrowed(address indexed account, uint8 side, uint256 amount)",
  "event EscrowWithdrawn(address indexed account, uint8 side, uint256 amount)",
  "event BudgetAdded(address indexed creator, uint8 kind, uint256 amount)",
  "event Cancelled(address indexed by)",
  "event Aborted(address indexed by, uint256 code)",
  "event Opened(address indexed token, address indexed vault, address pool, address flapPool, uint256 price, uint256 matchedLeverage, uint256 matchedDollar, uint256 backingUsed, uint256 poolToken, uint256 poolQuote, uint256 xOut, uint256 sOut, uint256 launchFee)",
  "event Settled(address indexed account, uint256 tokenOut, uint256 stakeMoved)",
  "event Refunded(address indexed account, address indexed to, uint256 stock, uint256 quote)",
  // §4.13 errors
  "error NotFactory()", "error NotCreator()", "error BadSide()", "error ZeroAmount()", "error BelowMinimum()",
  "error WrongStatus(uint8 status)", "error NotReady(uint8 status)", "error StockNotAllowed()",
  "error StalePrice(uint256 age, uint256 maxAge)", "error NotMatched()",
  "error PoolShareOutOfRange(uint256 poolToken, uint256 totalSupply)", "error BadCapacity()",
  "error QuoteBudgetShort(uint256 needed, uint256 have)", "error FeeBudgetShort(uint256 needed, uint256 have)",
  "error QuoteNotAllowed()", "error NoRoute()", "error FactoryNotEnabled()", "error MintsPaused()",
  "error FloorNotMet(uint256 quoteUsdWad, uint256 floorUsdWad)", "error NotAbortable(uint256 code)",
  "error SeedMismatch()", "error LaunchMismatch()", "error NotLaunching()", "error NothingToWithdraw()",
  "error TransferAmountMismatch()", "error ExceedsExcess()", "error BadValue()",
];

const here = path.dirname(fileURLToPath(import.meta.url));
export const ABI_FILE = path.resolve(here, "../launcher/LauncherABI.json");

/** Builds the JSON ABI with viem's parseAbi, resolved from the Flap template checkout. */
export function buildLauncherAbi(templateDir) {
  const require = createRequire(path.join(path.resolve(templateDir), "package.json"));
  const { parseAbi } = require("viem");
  const abi = parseAbi(LAUNCHER_SIGNATURES);
  return JSON.stringify({
    contract: "MarketLauncher",
    source: "docs/SPEC-FLAP.md §2.1, §4 (spec signatures, not compiled output)",
    abi,
  }, null, 2) + "\n";
}

function main(args) {
  const at = args.indexOf("--template");
  const templateDir = at >= 0 ? args[at + 1] : process.env.FLAP_TEMPLATE_DIR;
  if (!templateDir) {
    console.error("launcher-abi: pass --template <flap template checkout> or set FLAP_TEMPLATE_DIR");
    process.exit(2);
  }
  const text = buildLauncherAbi(templateDir);
  if (args.includes("--check")) {
    const current = fs.existsSync(ABI_FILE) ? fs.readFileSync(ABI_FILE, "utf8") : "";
    if (current !== text) {
      console.error(`launcher-abi: ${ABI_FILE} is out of date; run without --check`);
      process.exit(1);
    }
    console.log(`launcher-abi: ${path.relative(process.cwd(), ABI_FILE)} is up to date`);
    return;
  }
  fs.writeFileSync(ABI_FILE, text);
  console.log(`launcher-abi: wrote ${ABI_FILE}`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2));
}
