# Security policy for `onchain_tempo`

Only the **0.13** release line (currently **0.13.1**) receives security fixes.

## Reporting a vulnerability

[Report privately through the onchain-stack security advisory form](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Include the affected version, impact and a minimal reproduction with secrets
removed. Keep details out of public issues and pull requests.

## In scope

- Construction, signing, fee-payer co-signing and payment matching in
  `Onchain.Tempo.Transaction` and `Onchain.Tempo.Transaction.Builder`.
- 0x76 encoding and decoding in `Onchain.Tempo.Codec` and the
  `Onchain.Tempo.Native` Rust NIF. Round trips must preserve signed fields.
- TIP-20 calldata in `Onchain.Tempo.TIP20`, simulation, broadcast and
  receipt handling in `Onchain.Tempo.RPC`, and transfer event decoding
  in `Onchain.Tempo.Transfer`.

## Out of scope

Issues requiring an already compromised developer machine are out of scope.

Report defects confined to `tempo-primitives`, Alloy or `req` to their
maintainers. Report our integration and sibling `onchain` issues here.

## What to expect

We acknowledge reports within a few business days, discuss a fix or mitigation
privately and agree on a disclosure timeline with you before publication.
