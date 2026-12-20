# Security policy for `onchain`

Only the **0.17** release line (currently **0.17.0**) receives security fixes.

## Reporting a vulnerability

[Report privately through the onchain-stack security advisory form](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Include the affected version, impact and a minimal reproduction with secrets
removed. Keep details out of public issues and pull requests.

## In scope

Since 0.16.0, `onchain` includes the former `cartouche` and `hieroglyph`
code under `Onchain.*`. Both are in scope here.

- Key handling, KMS access, signing and recovery in `Onchain.Keys`,
  `Onchain.CloudKMS`, `Onchain.Signer` and `Onchain.Recover`.
- Transaction encoding and EIP-712 signing in `Onchain.Transaction` and
  `Onchain.Typed`. Signed bytes must preserve the caller's intent.
- ABI, ERC and event decoding, including `Onchain.ABI` and the Alloy Rust
  NIF. Malformed input must not crash the VM or silently change values.
- RPC requests, receipts, subscriptions and name resolution in `Onchain.RPC`,
  `Onchain.Receipt`, `Onchain.Subscription` and `Onchain.ENS`.

## Out of scope

Issues requiring an already compromised developer machine are out of scope.

Report defects confined to Alloy, `ex_secp256k1`, `ex_keccak`, `ex_rlp`,
`req`, `zen_websocket` or optional `goth` to their maintainers. Our use of
these dependencies is in scope.

## What to expect

We acknowledge reports within a few business days, discuss a fix or mitigation
privately and agree on a disclosure timeline with you before publication.
