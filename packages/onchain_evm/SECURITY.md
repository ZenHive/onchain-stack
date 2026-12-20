# Security policy for `onchain_evm`

Only the **0.8** release line (currently **0.8.0**) receives security fixes.

## Reporting a vulnerability

[Report privately through the onchain-stack security advisory form](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Include the affected version, impact and a minimal reproduction with secrets
removed. Keep details out of public issues and pull requests.

## In scope

- Simulation of untrusted bytecode and fork state in `Onchain.EVM`,
  including misleading execution results and state leaking between runs.
- Solidity parsing, import resolution and code generation inputs in
  `Onchain.Solidity` and `Onchain.Solidity.Resolver`.
- Trace interpretation in `Onchain.Trace` and memory safety, crashes or
  resource exhaustion in either Rust NIF (`onchain_evm`, `onchain_solidity`).

## External dependencies

Report flaws in simulated contracts or defects confined to `revm`,
Alloy, `solar-parse` or Rustler to their maintainers. Report our integration
and sibling `onchain` issues here.

## What to expect

We acknowledge reports within a few business days, discuss a fix or mitigation
privately and agree on a disclosure timeline with you before publication.
