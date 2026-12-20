# Security policy for `onchain_js`

Only the **0.5** release line (currently **0.5.0**) receives security fixes.

## Reporting a vulnerability

[Report privately through the onchain-stack security advisory form](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Include the affected version, impact and a minimal reproduction with secrets
removed. Keep details out of public issues and pull requests.

## In scope

- Bundle resolution and loading from local npm dependencies in
  `OnchainJs.Script`, including unintended file access.
- Evaluation, JavaScript-to-Elixir calls and access to host capabilities
  in `OnchainJs.Runtime`, including how we configure QuickBEAM.
- Runtime lifecycle and isolation in `OnchainJs.RuntimeSupervisor`.
  A single runtime retains globals across calls. Report state leaking
  between separate runtimes or access beyond configured permissions.

## External dependencies

Report defects confined to QuickBEAM and its native code, the `npm`
Hex dependency or a loaded JavaScript package to its maintainers.
Report our integration and sibling `onchain` issues here.

## What to expect

We acknowledge reports within a few business days, discuss a fix or mitigation
privately and agree on a disclosure timeline with you before publication.
