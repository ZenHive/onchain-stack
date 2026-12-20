# Security policy for `onchain_aerodrome`

Only the **0.3** release line (currently **0.3.0**) receives security fixes.

## Reporting a vulnerability

[Report privately through the onchain-stack security advisory form](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Include the affected version, impact and a minimal reproduction with secrets
removed. Keep details out of public issues and pull requests.

## In scope

- Base contract addresses and ABI selection in `Onchain.Aerodrome.Contracts`
  and `Onchain.Aerodrome.Bindings.Abi`.
- Read calldata, filters and pagination in `Onchain.Aerodrome.Bindings.LpSugar`.
  A failed page must not appear as a complete result.
- Decoding untrusted pool, position, swap and token rows in
  `Onchain.Aerodrome.Types.*`, including errors that misattribute balances.

## External dependencies

Report defects confined to Aerodrome or Sugar contracts, `decimal` or
`jason` to their maintainers. Report binding errors and bugs in the
sibling `onchain` package here.

## What to expect

We acknowledge reports within a few business days, discuss a fix or mitigation
privately and agree on a disclosure timeline with you before publication.
