# Security policy for `faucet_ex`

Only the **0.2** release line (currently **0.2.1**) receives security fixes.

## Reporting a vulnerability

[Report privately through the onchain-stack security advisory form](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Include the affected version, impact and a minimal reproduction with secrets
removed. Keep details out of public issues and pull requests.

## In scope

- Testnet funding targets, request limits and concurrent requests in
  `Faucet.TopUp`. A provider response alone must not establish that the
  requested balance was reached.
- Credential handling and request construction in the `Faucet.Source`
  adapters for CDP, Tempo, Solana, XRPL and ERC-20 minting.
- RPC balance and receipt checks in `Faucet.JSONRPC` and `Faucet.EVM`,
  plus unintended state changes through `Faucet.ForkOverride`.

## External dependencies

Report defects confined to a faucet service, `req` or `jason` to its
maintainers. Report our integration and bugs in the optional sibling
`onchain` dependency used for EVM operations here.

## What to expect

We acknowledge reports within a few business days, discuss a fix or mitigation
privately and agree on a disclosure timeline with you before publication.
