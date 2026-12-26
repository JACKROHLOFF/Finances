# Finances

A native macOS app for reviewing balances, transactions and orders in one encrypted ledger on your Mac.

**Developer alpha · Source only · macOS 26 and Swift 6.2**

## Try it with sample data

With Xcode 26 installed, run these commands from the repository root.

```sh
./scripts/test.sh
FT_DEMO=overview swift run -c debug FinanceTracker
```

Try `FT_DEMO=activity` or `FT_DEMO=accounts` to explore other views. Demo mode uses an in-memory sample ledger. The Swift target keeps its original name.

## Build a local app

```sh
./scripts/build-app.sh
open build/Finances.app
```

The default build is ad hoc signed. This alpha uses a separate bundle identifier and data directory. It does not migrate older vaults.

## Data and privacy

The ledger is stored locally. File imports work without a linked account. Optional Plaid and Gmail features make network requests to those providers with your own credentials. Gmail access uses a read-only mailbox scope. Keep credentials, exports, vaults and recovery codes out of Git.

Use synthetic files or sandbox data while evaluating this alpha. Test recovery before relying on a vault. This build has not been independently security audited.

## Start over

If the app reports an existing vault, quit and reopen it. Use the recovery code if device authentication is unavailable. The default packaged app uses the `io.github.jackrohloff.finances.alpha` container. Keep a backup and verify recovery before moving any data. For a fresh test without changing an existing vault, use the in-memory demo above.

[Security design](docs/SECURITY.md) · [Core library](Sources/FinanceCore) · [SwiftUI app](Sources/FinanceTracker) · [Tests](Tests/FinanceCoreTests) · [MIT license](LICENSE)
