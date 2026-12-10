# ReputationFee

ReputationFee is a Uniswap v4 hook that gives each swap a dynamic LP fee set by the reputation score of the agent registered behind the router that sent it: `maxFee` at a score of zero, `minFee` at a perfect score, so a counterparty with a good record pays less and an unknown one pays the most. The score comes from a registry fixed at deployment, the fee goes to liquidity providers, and the hook has no owner. Unaudited.

- **Site:** https://reputation-fee.pages.dev
- **Catalogue:** https://hookforge.pages.dev
- **Contract:** [`src/hooks/ReputationFeeHook.sol`](src/hooks/ReputationFeeHook.sol)
- **Licence:** Apache-2.0

## What it does

| | |
| --- | --- |
| Pricing | A dynamic LP fee per swap: `maxFee - floor((maxFee - minFee) * score / scale)`. A score at or above `scale` pays `minFee`. |
| Who is priced | The router that called the `PoolManager`, resolved to the agent that registered it. An unregistered router pays `maxFee`. |
| Callbacks | `afterInitialize`, `beforeSwap` (2 of 14). Mask `0x1080`. |
| Fee type | Dynamic. The pool key's `fee` must be `LPFeeLibrary.DYNAMIC_FEE_FLAG`, and the hook overrides it on every swap. |
| Where the funds sit | Nowhere in the hook. The fee is an LP fee, paid to in-range liquidity, and the hook never takes custody of a swapper's tokens. |
| Pools served | Any number. The fee bounds are set per pool key before it is initialized, the router table and the registry are shared. |
| Admin | None. No owner, pause, upgrade path or way to change the registry. Anyone can register a router, see below. |

## How it works

Pools price everyone identically because they cannot tell anyone apart, and the people who are cheapest to trade with pay for that. A venue that could tell its flow apart would quote a retail order and an arbitrageur differently. The obstacle in v4 is that a hook does not see the trader: `beforeSwap` receives the router that called the `PoolManager`, not the person behind it, so a scheme keyed on the trader needs a signature that the router would have to forward.

This hook keys on the router instead. An agent registers the router it trades through, once, from its own address (`hook.register(myRouter)`). From then on `beforeSwap` resolves `sender` to that agent with one storage read, asks the registry for the agent's score, and returns a fee between `maxFee` at a score of zero and `minFee` at a perfect score. There is no signature and no `hookData`, so any router works.

The fee is linear in the score: `maxFee - floor((maxFee - minFee) * score / scale)`, where `scale` is what the registry reports as a perfect score. The discount rounds down, so the fee rounds up. A score at or above `scale` pays `minFee`. A router nobody has registered is unknown and pays `maxFee`, and so does an agent whose score is zero. The score is read from the registry on every swap and nothing is cached. Each swap emits `ReputationPriced(poolId, agent, score, fee)`.

The registry is an `IAgentReputation` contract with two view functions, `scoreOf(address)` and `scoreScale()`. It is fixed in the hook's constructor, which refuses one whose scale is zero (`InvalidRegistry()`). The fee bounds are fixed per pool, before the pool exists. Neither can be changed afterwards, so a pool cannot be re-pointed at a friendlier scorer once liquidity has arrived.

## Prior art

Identity-gated hooks are common (KYC, Civic, VioletID, World ID, PureFi) and they gate: pass or be refused. Loyalty and fidelity hooks discount by volume or tenure, which is a proxy for behaviour rather than a judgement of it. Pricing continuously off an external reputation score, and resolving the trader through a registered router so no signature or hookData is needed, is the contribution here.

## Where it does not help

The pool trusts the registry absolutely: a registry that can be bought is a fee schedule that can be bought, and nothing here detects that. The score is also the only input. Nothing about the swap itself (size, direction, price impact) changes the fee.

Registration is per router and open. An agent that trades through a router it has not registered pays the unknown rate until it registers. An agent using a shared public router either cannot register it or is subsidising everyone else who uses it, because the discount follows the router, not the person. And `register` does not check who holds a router: any address can overwrite the entry for any router, and flow through it is then priced at the new holder's score until the original agent registers it again. The hook cannot tell who controls a router, so there is nothing on-chain to check the claim against.

## Using it

The registry is a constructor argument. Fee bounds arrive out of band, because Uniswap v4 removed `hookData` from `initialize`: fix them for a pool key whose pool does not exist yet, then initialize.

```solidity
ReputationFeeHook hook = new ReputationFeeHook{salt: salt}(poolManager, registry);

PoolKey memory key = PoolKey({
    currency0: currencyA,          // must sort below currency1
    currency1: currencyB,
    fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
    tickSpacing: 60,
    hooks: IHooks(address(hook))
});

// 0.01% for a perfect score, 1.00% for a score of zero or an unknown router (units are hundredths of a bip).
hook.configure(key, ReputationFeeHook.Config({minFee: 100, maxFee: 10_000}));
poolManager.initialize(key, startingSqrtPriceX96);

// Later, from the agent's own address: attach its reputation to the router it trades through.
hook.register(address(myRouter));

// What a swap through a router would pay right now.
(uint24 fee, address agent, uint256 score) = hook.feeFor(key.toId(), address(myRouter));
```

On a live chain the hook address must carry the flag bits, so `script/Deploy.s.sol` mines a CREATE2 salt (see Deploy below). Before adding liquidity, read `hook.configOf(key.toId())` and check the bounds are the ones you configured (see "What it does not do").

### Parameters

| Parameter | Type | Units | Limits |
| --- | --- | --- | --- |
| `registry` (constructor) | `IAgentReputation` | Contract address | Its `scoreScale()` must be non-zero, else `InvalidRegistry()`. |
| `minFee` | `uint24` | hundredths of a bip (`3000` = 0.30%) | At most `maxFee` and at most `1_000_000` (100%). |
| `maxFee` | `uint24` | hundredths of a bip (`3000` = 0.30%) | At least `minFee` (`MaxBelowMin()`), at most `1_000_000` (`FeeTooLarge`), and non-zero: a pool configured with `maxFee` 0 is read as never configured and cannot be initialized (`PoolNotConfigured()`). |

## What it does not do

- It does not identify the trader. It sees the router that called the `PoolManager`, so everyone using a registered router gets that router's agent's price.
- It does not protect a registration. Any address can call `register(router)` for any router and replace the agent behind it; only the agent currently attached can `deregister` it. An agent that wants to keep a router has to watch `RouterRegistered` and register again.
- It does not lock a pool's fee bounds until the pool exists. `configure` is open to anyone for a key that has no pool yet, and the last call before `initialize` wins, so read `configOf` after the pool is initialized and before you add liquidity. After initialization the bounds are final.
- It does not catch a registry that reverts. A registered router's swaps revert while the registry's `scoreOf` does, and unregistered routers keep trading at `maxFee`.
- It does not take a fee for itself or hold swapper funds: the fee is an LP fee.
- It does not work on a static-fee pool, and it does not touch liquidity operations (only `afterInitialize` and `beforeSwap` are claimed).
- It does not ship a registry. The repository has the interface and a self-attested test double, nothing to deploy against.

## What it reverts with

| Error | Meaning |
| --- | --- |
| `FeeTooLarge(uint24)` | A fee was configured above the protocol maximum of 100%. |
| `InvalidRegistry()` | A registry that reports a zero scale cannot be normalised against. |
| `MaxBelowMin()` | `maxFee` must be at least `minFee`; a schedule that rewards a bad score is a configuration error. |
| `NotDynamicFee()` | The hook was attempted to be initialized with a non-dynamic fee. |
| `PoolAlreadyInitialized()` | The pool already exists, so its configuration is final. |
| `PoolNotConfigured()` | The pool was initialized without a configuration for this hook. |

## The callbacks it claims

Uniswap v4 reads a hook's permissions from the low fourteen bits of its own address, which is why deploying one means mining a CREATE2 salt. This hook claims 2 of the fourteen:

- `afterInitialize`
- `beforeSwap`

Mask: `0x1080`, so every deployment of this hook has an address ending in those bits.

## It says what it is, on-chain

Every hook in this family implements `IHookMetadata`: four view functions that let an indexer, a wallet, a router or an agent identify a hook from its address alone, with no registry in the loop.

```bash
cast call $HOOK "hookName()(string)"    # ReputationFee
cast call $HOOK "hookVersion()(string)" # 1.0.0
cast call $HOOK "specURI()(string)"     # the machine-readable manifest
cast call $HOOK "hookTags()(string[])"  # agent, reputation, dynamic-fee, erc8004, no-admin
```

The manifest this repository ships as [`hook.json`](hook.json) is what `specURI()` points at.

## Build and test

```bash
git clone --recurse-submodules https://github.com/nirholas/reputation-fee
cd reputation-fee
forge build
forge test
```

Foundry (the tests here run on 1.10.1), Solidity 0.8.26, EVM version `cancun` (Uniswap v4 requires transient storage).

## Deploy

```bash
# Dry run: mines the salt and prints the address without sending anything.
forge script script/Deploy.s.sol --rpc-url $RPC_URL

# For real.
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify
```

Needs `REPUTATION_REGISTRY` (the `IAgentReputation` registry the hook prices against, fixed at deployment, with code on the target chain), `PRIVATE_KEY` in the environment (copy `.env.example`) and a funded deployer on the target chain. See [`docs/deploying.md`](docs/deploying.md).

## Status

**Unaudited.** It extends OpenZeppelin's `BaseOverrideFee` hook base and is tested against a real `PoolManager` (25 Foundry tests, one of them fuzzed). No third party has reviewed it. Read "where it does not help" above before putting money behind it. Not affiliated with Uniswap Labs.

## FAQ

### What is ReputationFee?

A Uniswap v4 hook that sets each swap's LP fee from an on-chain reputation score. An agent registers the router it trades through, the hook looks up that agent's score in a registry, and the swap pays somewhere between `maxFee` (score zero or unknown) and `minFee` (perfect score).

### How can a hook price a trader it cannot see?

It prices the router instead. `beforeSwap` receives the contract that called the `PoolManager`, so the agent registers that contract once with `register(router)`, sent from its own address. After that the hook maps router to agent with one storage read. No signature and no `hookData` is needed, so any router can trade the pool.

### How is the fee computed from a score?

`maxFee - floor((maxFee - minFee) * score / scale)`, where `scale` is the registry's `scoreScale()`. With `minFee` 100, `maxFee` 10000 and a scale of 10000, a score of 5000 pays 5050 (0.505%), a perfect score pays 100 and a score of 3333 pays 6701. A score above the scale pays `minFee`. `feeFor(poolId, router)` returns the fee, the agent and the score for any router.

### What do I have to do to get the discount?

Send `register(router)` from the address the registry scores, for the router your swaps arrive through. Registration is per router and covers every pool using this hook. `deregister(router)` removes it, and works only while you are the agent attached to that router.

### Can someone else take over my router?

Yes. `register` does not check who holds a router, so any address can call it for any router and replace the agent behind it. Flow through that router is then priced at the new holder's score until you register again. The hook cannot tell who controls a router, and a test (`test_anyoneCanOverwriteARegisteredRouter`) pins this behaviour. Watch the `RouterRegistered` event for your router and register again if it changes.

### What registry does it use?

Any contract with `scoreOf(address) returns (uint256)` and `scoreScale() returns (uint256)`. `scoreOf` should return zero for an unknown agent rather than revert, because the hook does not catch a revert. The registry is passed to the constructor and cannot be changed. This repository ships the interface and a self-attested double for tests, where anyone sets their own score, so a real deployment needs a real registry.

### What happens to a swap through an unregistered router?

It trades at `maxFee`, the same as an agent with a score of zero. The registry is not called for it.

### Who receives the fee, and does the hook hold funds?

The fee is applied as the swap's LP fee override, so it is paid to the pool's in-range liquidity providers. The hook takes no fee and never holds tokens; a test swaps both ways and checks its balances stay zero.

### Is it audited, deployed, and how do I deploy it?

It is unaudited and nothing here is a deployment: `hook.json` lists no deployed addresses. Set `REPUTATION_REGISTRY` (an existing registry with code on the target chain) and `PRIVATE_KEY`, then run `forge script script/Deploy.s.sol --rpc-url $RPC_URL` for a dry run and add `--broadcast --verify` to send it. The script finds the `PoolManager` from the chain id (`src/libraries/Chains.sol`), mines the CREATE2 salt, and `test/DeployScript.t.sol` runs it end to end against a registry.

<!-- three.ws:growth -->
## More from the same author

- [All repositories by nirholas](https://github.com/nirholas/nirholas#readme): the full catalog, grouped by topic
- [three.ws](https://three.ws): the platform for 3D AI agents with Solana wallets, a skill marketplace and x402 payments
- Questions or ideas: [open an issue](https://github.com/nirholas/reputation-fee/issues) or [start a discussion](https://github.com/nirholas/reputation-fee/discussions)

<!-- /three.ws:growth -->

<!-- nirholas:watermark -->

---

<p align="center">
  Built by <a href="https://github.com/nirholas"><b>nirholas</b></a> · <a href="https://x.com/nichxbt">@nichxbt</a> · <a href="https://github.com/nirholas">github.com/nirholas</a>
</p>

<!-- /nirholas:watermark -->
