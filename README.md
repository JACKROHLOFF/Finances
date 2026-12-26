# Finances

A Mac app that shows your bank, card, Venmo and PayPal activity in one place, so you can see where your money goes without giving it to another online service.

Status: Active, version 0.3.0. macOS 26, built from source.

<!-- Screenshot: the Overview screen with sample data. On a Mac, run `./scripts/screenshots.sh overview`, copy screenshots/overview.png to docs/overview.png, and replace this comment with ![Overview with net worth and monthly spending](docs/overview.png) -->

## What it does

- Shows net worth, account balances, and monthly spending by category.
- Leaves out transfers and card payments between your own accounts, so nothing is counted as spending twice.
- Matches Amazon, Target and Walmart orders to the card charges that paid for them, so a charge shows what you bought.
- Takes Venmo, PayPal and Amazon files you download yourself. Bank linking and Gmail receipts are optional.
- Encrypts everything on your Mac and opens with Touch ID, your Mac password or a recovery code.

## How it works

Swift 6.2 and SwiftUI, with no third-party packages.

| Path | Contents |
| --- | --- |
| `Sources/FinanceCore` | Ledger model, encryption, importers, order matching, Plaid and Gmail clients |
| `Sources/FinanceTracker` | The SwiftUI app |
| `Tests/FinanceCoreTests` | Importer, order matching, ledger and vault tests with sample files |
| `scripts` | Build, test and screenshot commands |

- **One sealed file.** The whole ledger is encrypted with AES-256-GCM. Its key is wrapped by a Secure Enclave key and, separately, by the recovery code. [docs/SECURITY.md](docs/SECURITY.md) covers the design and its limits.
- **Repeat imports are safe.** Importing the same statement again adds nothing.
- **The core has no interface code**, so importers and matching can be tested alone.

## Run locally

You need macOS 26 and Xcode 26. From the repository root:

```sh
./scripts/test.sh
FT_DEMO=overview swift run -c debug FinanceTracker
```

The second command opens the app with made-up data and never touches a real vault. `FT_DEMO=activity` and `FT_DEMO=accounts` open the other screens.

To build the app itself:

```sh
./scripts/build-app.sh
open build/Finances.app
```

No keys are needed to start. To link banks, add your own [Plaid](https://dashboard.plaid.com) keys in Settings. To read receipts, add your own Google OAuth client. Both are stored in the encrypted ledger.

To sign with your own identity, set `SIGN_IDENTITY` and `BUNDLE_ID` before running `build-app.sh`.

## Contributing

- A new statement format goes in `Sources/FinanceCore/Importers`; a new store's receipts go in `Sources/FinanceCore/Orders`. Add a made-up sample file and a test for each.
- Run `./scripts/test.sh` before opening a pull request.
- Never commit real statements, vaults, keys or recovery codes.

---

[MIT license](LICENSE). The app has not had an independent security audit; keep a backup and test your recovery code before relying on it. Not affiliated with Plaid, Google or the retailers and payment services named here.
