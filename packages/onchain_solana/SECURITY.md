# Security policy for `onchain_solana`

Only the **0.1** release line (currently **0.1.0**) receives security fixes.

## Reporting a vulnerability

[Report privately through the onchain-stack security advisory form](https://github.com/ZenHive/onchain-stack/security/advisories/new).
Include the affected version, impact and a minimal reproduction with secrets
removed. Keep details out of public issues and pull requests.

## In scope

- Ed25519 key handling, signer selection and KMS integration in
  `Onchain.Solana.Keys`, `Onchain.Solana.Signer`,
  `Onchain.Solana.Signer.Ed25519` and `Onchain.Solana.Signer.CloudKMS`.
- Message construction and serialization in `Onchain.Solana.Transaction`.
  Signed messages must preserve the fee payer, account permissions,
  instructions and recent blockhash.
- Address derivation and transfer instructions in `Onchain.Solana.PDA`,
  `ATA`, `SystemProgram` and `TokenProgram`, plus untrusted response
  decoding in `Onchain.Solana.RPC`.

## External dependencies

Report defects confined to Solana programs, `req`, `jason` or optional
`goth` to their maintainers. Report our integration and shared HTTP,
KMS or signer backend issues in the sibling `onchain` package here.

## What to expect

We acknowledge reports within a few business days, discuss a fix or mitigation
privately and agree on a disclosure timeline with you before publication.
