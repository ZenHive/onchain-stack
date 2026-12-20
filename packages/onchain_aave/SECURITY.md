# Security policy for `onchain_aave`

Only the **0.7** release line (currently **0.7.0**) receives security fixes.

## Reporting a vulnerability

[Report privately through the onchain-stack security advisory form](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Include the affected version, impact and a minimal reproduction with secrets
removed. Keep details out of public issues and pull requests.

## In scope

- Network and contract selection in `Onchain.Aave.Contracts`.
- V3 calldata, allowances, oracle prices and account data in
  `Onchain.Aave.Pool`, `DebtToken`, `Oracle` and `UiPoolDataProvider`.
- V4 calls and decoding in `Onchain.Aave.V4.Hub`, `Spoke`, `TokenizationSpoke`,
  `Oracle` and `PositionManager`. Calls must preserve the intended reserve,
  position owner, spender and amount.
- Rounding and risk calculations in `Onchain.Aave.Math` and
  `Onchain.Aave.Math.V4` that could misstate a position.

## External dependencies

Report defects confined to Aave contracts or `decimal` to their maintainers.
Report integration errors and bugs in the sibling `onchain` package here.

## What to expect

We acknowledge reports within a few business days, discuss a fix or mitigation
privately and agree on a disclosure timeline with you before publication.
