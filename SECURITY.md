# Onchain Stack security policy

## Reporting a vulnerability

[Report a vulnerability privately through GitHub Security Advisories](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Use this form for all eight packages, including issues that affect several
packages. Keep unpatched vulnerabilities out of public issues, pull requests,
the roadmap and commit messages.

Include the affected Hex packages and versions, the system or network involved,
the impact and a minimal reproduction. Remove private keys, credentials and
other secrets.

We acknowledge reports within a few business days and discuss a fix or
mitigation in the private advisory. We agree on a disclosure timeline with
you and keep the advisory private until the fix ships.

## Supported versions

Each package has its own release cycle. Only the listed major.minor line
receives security fixes. Follow a package link for its scope.

| Package | Version in `mix.exs` | Supported line |
| --- | --- | --- |
| [`onchain`](packages/onchain/SECURITY.md) | 0.17.0 | 0.17 |
| [`onchain_aave`](packages/onchain_aave/SECURITY.md) | 0.7.0 | 0.7 |
| [`onchain_aerodrome`](packages/onchain_aerodrome/SECURITY.md) | 0.3.0 | 0.3 |
| [`onchain_evm`](packages/onchain_evm/SECURITY.md) | 0.8.0 | 0.8 |
| [`onchain_js`](packages/onchain_js/SECURITY.md) | 0.5.0 | 0.5 |
| [`onchain_solana`](packages/onchain_solana/SECURITY.md) | 0.1.0 | 0.1 |
| [`onchain_tempo`](packages/onchain_tempo/SECURITY.md) | 0.13.1 | 0.13 |
| [`faucet_ex`](packages/faucet_ex/SECURITY.md) | 0.2.1 | 0.2 |

## Scope

Report flaws in these libraries and their integrations, including unintended
signatures or transfers, exposed credentials, incorrect decoding that can
affect financial decisions, and VM crashes caused by untrusted input.

For a defect confined to an external dependency, service or contract, contact
its maintainers privately. If our use of it contributes to the impact or you
are unsure which package is responsible, report it here.
