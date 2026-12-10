# AGENTS.md

Operating notes for AI coding agents (Claude Code, Codex, Cursor, Copilot and others) working in this repository. Everything here is derived from the files actually in the tree, so trust it over guesses, and update it when the facts change.

## What this repository is

ReputationFee is a Uniswap v4 hook that prices each swap from the reputation score of the agent registered behind the router that sent it: maxFee at score zero, minFee at a perfect score, read from a registry fixed at deployment. The fee goes to liquidity providers. No owner. Unaudited.

- Homepage: https://reputation-fee.pages.dev
- Source: https://github.com/nirholas/reputation-fee
- Primary language: Solidity
- License: Apache License 2.0 (see the LICENSE file)

## Repository layout

- `src/hooks/ReputationFeeHook.sol`: the hook. Extends `src/base/ForgeFeeHook.sol` (OpenZeppelin's `BaseOverrideFee` plus on-chain metadata) and `src/base/PoolConfigurable.sol` (per-pool config before initialize).
- `src/interfaces/IAgentReputation.sol`: the two functions a registry must expose. `src/interfaces/IHookMetadata.sol`: the on-chain identity interface.
- `src/libraries/Chains.sol`: PoolManager addresses by chain id. `src/libraries/FeeMath.sol`: fee helpers.
- `test/ReputationFeeHook.t.sol` (24 tests, one fuzzed), `test/DeployScript.t.sol` (runs the deploy script end to end). `test/doubles/` holds two test registries, `test/utils/ForgeTest.sol` the shared harness.
- `script/Deploy.s.sol`: mines the CREATE2 salt and deploys; reads `REPUTATION_REGISTRY` from the environment (`.env.example`).
- `hook.json`: the manifest `specURI()` points at. `web/`: the static site (`web/src/`, `node web/build.mjs` writes the gitignored `web/dist/`). `docs/`: deploying and integrating notes.
- `lib/`: git submodules (`git clone --recurse-submodules`). Do not edit them.

## Setup

```bash
git clone --recurse-submodules https://github.com/nirholas/reputation-fee
cd reputation-fee
```

There is no npm install step. `package.json` only has script wrappers.

## Commands

| Task | Command |
|---|---|
| build contracts | `forge build` |
| test | `forge test` (tests here ran on Foundry 1.10.1, Solidity 0.8.26, EVM `cancun`) |
| build the site | `node web/build.mjs` |
| dry-run deploy | `forge script script/Deploy.s.sol --rpc-url $RPC_URL` (needs `REPUTATION_REGISTRY`) |

## Rules specific to this repo

- The hook's flags are `afterInitialize | beforeSwap` (mask `0x1080`). Tests, the deploy script and the README must agree.
- Constructor arguments are the PoolManager and the registry: changing the constructor means changing `script/Deploy.s.sol`, `.env.example` and `test/DeployScript.t.sol` together.
- `register` is deliberately open and overwrites (`test_anyoneCanOverwriteARegisteredRouter`). If you change that, change the README, `hook.json` and the site in the same commit.
- Never write "deployed" or "production": `hook.json` lists no deployments and the hook is unaudited.

Run `forge test` before you consider a change finished. If a command fails on code you did not touch, say so in your report instead of silently skipping it.

## Conventions

- `.env` files are gitignored; never commit credentials, and read configuration from environment variables.
- Read the surrounding code before adding to it, and match its naming, file organisation and error-handling style.
- Keep `README.md` accurate: if a change alters behaviour, commands or configuration, update the docs in the same commit.
- Do not leave TODO comments, stub functions, placeholder data or commented-out code behind. Finish what you start or leave it out.
- Small, focused commits with a subject line that describes the change, not the act of committing.

## Where to raise things

- Bugs and feature requests: https://github.com/nirholas/reputation-fee/issues
- Questions and ideas: https://github.com/nirholas/reputation-fee/discussions
- Security issues: report privately at https://github.com/nirholas/reputation-fee/security/advisories/new, never in a public issue.
