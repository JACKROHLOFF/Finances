# Security model

## Keys

```
Touch ID / Apple Watch / Mac password
        │  (LocalAuthentication, .deviceOwnerAuthentication)
        ▼
Secure Enclave P-256 key ──ECDH with ephemeral key──► HKDF-SHA256 ──► KEK ─┐
   (non-exportable; usable only on this Mac's Secure Enclave,              ├─ AES-256-GCM unwrap ─► ledger key (DEK)
    access control: .privateKeyUsage + .userPresence)                      │                              │
Recovery code (30 chars ≈ 148 bits) ──PBKDF2-SHA256 ×600k──► KEK ─┘                              ▼
                                                                         ledger.sealed (AES-256-GCM, whole ledger)
```

- `keys.json` holds only wrapped keys and public material: the Secure Enclave key's opaque handle, which is useless on any other Mac, an ephemeral public key, and the wrapped DEKs. Every wrap is bound to its purpose with authenticated data (AAD).
- `ledger.sealed` is the entire ledger (accounts, transactions, Plaid keys and access tokens), serialized and sealed. Tampering with any byte makes decryption fail. `ledger.sealed.bak` holds the previous save.
- The DEK exists only in memory, and only while unlocked. Swift can't guarantee memory is zeroed, but the app drops every reference to the DEK and the ledger when it locks.

## When it locks

- After *N* minutes without keyboard or mouse activity (Settings → General; 15 minutes by default)
- When the Mac sleeps, the screen locks, or you switch users (can be turned off)
- When you choose ⌃⌘L, the Lock button, or Lock in the menu bar
- When the app quits; it saves first

## App Sandbox

The app is sandboxed with `network.client` and `files.user-selected.read-only`. It can talk to the network (Plaid, and Google if you connect Gmail) and read files you pick or drop, plus the folder you choose to watch. Its data lives in its own container. Other apps running as you can't read the container without your approval, and even then they would only find encrypted files.

## Plaid

- Bank sign-in runs in Plaid's Hosted Link, shown in `ASWebAuthenticationSession` with an ephemeral session. The app never sees your bank password, and no cookies are kept.
- Plaid holds the bank connection on its side. Remove a connection in the app (this calls `/item/remove`) or at my.plaid.com to revoke it.

## Gmail (optional)

- Uses your own Google OAuth client with the read-only Gmail scope and PKCE. That scope covers your whole mailbox; the app only searches for mail from Amazon, Target, Walmart, Venmo, and PayPal.
- Messages are parsed on this Mac. Only order and payment details are kept, inside the encrypted ledger, along with the sign-in token.
- Disconnecting deletes the token from the ledger. Revoke it completely at myaccount.google.com → Security.

## What this does not protect against

- **Malware running as you while the app is unlocked.** It could read process memory or drive the UI. Lock the app when you step away.
- **Someone who knows your Mac password and has your unlocked Mac.** `.userPresence` accepts the login password, which lets you unlock with the lid closed. If you'd rather allow only biometrics, change the access control in `Sources/FinanceCore/Vault/DeviceKey.swift` to `.biometryAny`.
- **Distribution.** This alpha ships as source only. Review the code and build it locally.
- **Losing both this Mac and the recovery code.** There is no backdoor, so the data cannot be recovered.

## Moving to a new Mac

1. Copy the app's container folder: Settings → General → Data → *Show in Finder*.
2. Open the app on the new Mac and choose **Use recovery code instead**.
3. Go to Settings → Security → **Turn On Touch ID** to create a key in the new Mac's Secure Enclave.
4. Optionally, create a new recovery code.
