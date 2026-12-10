# Integrating ReputationFee

## From Solidity

```solidity
import {ReputationFeeHook} from "reputation-fee/src/hooks/ReputationFeeHook.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";

// Deployed to an address carrying the 0x1080 flag bits (see deploying.md). The registry is fixed here.
ReputationFeeHook hook = new ReputationFeeHook{salt: salt}(poolManager, registry);

PoolKey memory key = PoolKey({
    currency0: currencyA,          // must sort below currency1
    currency1: currencyB,
    fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
    tickSpacing: 60,
    hooks: IHooks(address(hook))
});

// Hundredths of a bip: 0.01% for a perfect score, 1.00% for a score of zero or an unknown router.
hook.configure(key, ReputationFeeHook.Config({minFee: 100, maxFee: 10_000}));
poolManager.initialize(key, startingSqrtPriceX96);

// From the agent's own address, once: attach its score to the router its swaps arrive through.
hook.register(address(myRouter));

// What a swap through that router pays now.
(uint24 fee, address agent, uint256 score) = hook.feeFor(key.toId(), address(myRouter));
```

## From TypeScript

`@hookforge/sdk` is not published to npm. Build it from a clone of [HookForge](https://github.com/nirholas/hookforge) (`npm run build -w @hookforge/registry -w @hookforge/sdk`).

```ts
import {getHook, hookAddress, poolKeyFor, poolId} from "@hookforge/sdk";

const hook = getHook("reputation-fee");
const address = hookAddress("reputation-fee", 8453);              // Base
const key = poolKeyFor({
  hook: address,
  currencyA: USDC,
  currencyB: WETH,
  tickSpacing: 60,
  dynamicFee: true,
});
console.log(poolId(key));
```

## Identifying the hook from an address

Any caller holding only a hook address can find out what it is, without a registry:

```solidity
IHookMetadata(hookAddress).hookName();   // "ReputationFee"
IHookMetadata(hookAddress).specURI();    // points at hook.json
```

The permission bits are in the address itself, so a caller can also decode what the hook participates in with no call at all:

```ts
import {permissionsOf} from "@hookforge/sdk";
permissionsOf(address);
```

## Things that will bite you

- **The pool must be initialized with the dynamic-fee flag.** The hook rejects the pool at `afterInitialize` otherwise (`NotDynamicFee()`).
- **Configure before you initialize.** The parameters are fixed for the pool's lifetime, and a pool the hook was never configured for cannot be created at all.
- **Anyone can configure a key that has no pool yet, and the last call before `initialize` wins.** Someone can overwrite your bounds between your `configure` and your `initialize`. After the pool exists the bounds are final, so read `configOf(poolId)` before you add liquidity, and if the terms are not yours, pick a different `tickSpacing` and start again. `maxFee` 0 cannot be initialized.
- **Anyone can register any router.** `register(router)` replaces whoever held the router, so an agent has to watch `RouterRegistered` for its own router and register again if it changes. The discount follows the router: everyone using a shared router is priced at the score of whoever registered it last.
- **The registry must not revert.** The hook does not catch it, so swaps through a registered router revert while it does. Unregistered routers are unaffected.
- **Deterministic addresses are not deployments.** An address published before a deploy is where the hook *will* be. There is no code at it until the deploy runs.

More at https://reputation-fee.pages.dev.
