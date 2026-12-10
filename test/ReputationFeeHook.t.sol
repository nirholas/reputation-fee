// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BaseOverrideFee} from "uniswap-hooks/fee/BaseOverrideFee.sol";

import {ReputationFeeHook} from "src/hooks/ReputationFeeHook.sol";
import {IAgentReputation} from "src/interfaces/IAgentReputation.sol";
import {PoolConfigurable} from "src/base/PoolConfigurable.sol";
import {SimpleReputationRegistry} from "./doubles/SimpleReputationRegistry.sol";
import {ScriptedReputationRegistry} from "./doubles/ScriptedReputationRegistry.sol";
import {ForgeTest} from "./utils/ForgeTest.sol";

contract ReputationFeeHookTest is ForgeTest {
    ReputationFeeHook internal hook;
    SimpleReputationRegistry internal registry;
    PoolKey internal poolKey;
    PoolId internal poolId;

    uint24 internal constant MIN_FEE = 100; // 0.01% for a spotless counterparty
    uint24 internal constant MAX_FEE = 10_000; // 1.00% for one the pool cannot identify

    address internal goodAgent = address(0x600D);
    address internal poorAgent = address(0xBAD0);

    function setUp() public {
        setUpForge();
        registry = new SimpleReputationRegistry();

        hook = ReputationFeeHook(
            deployHookTo(
                "src/hooks/ReputationFeeHook.sol:ReputationFeeHook",
                Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG,
                abi.encode(address(manager), address(registry))
            )
        );

        poolKey = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: LPFeeLibrary.DYNAMIC_FEE_FLAG,
            tickSpacing: 60,
            hooks: IHooks(address(hook))
        });
        poolId = poolKey.toId();

        hook.configure(poolKey, ReputationFeeHook.Config({minFee: MIN_FEE, maxFee: MAX_FEE}));
        manager.initialize(poolKey, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            poolKey, ModifyLiquidityParams(-12000, 12000, 1e19, bytes32(0)), ZERO_BYTES
        );

        registry.set(goodAgent, 10_000);
        registry.set(poorAgent, 0);
    }

    function test_metadata() public view {
        assertMetadata(address(hook), "ReputationFee");
    }

    function test_anUnknownRouterPaysTheWorstRate() public view {
        (uint24 fee, address agent,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(fee, MAX_FEE, "an unidentified counterparty is priced as the worst one");
        assertEq(agent, address(0));
    }

    function test_registeringARouterAttachesTheCallersReputation() public {
        vm.prank(goodAgent);
        hook.register(address(swapRouter));

        (uint24 fee, address agent, uint256 score) = hook.feeFor(poolId, address(swapRouter));
        assertEq(agent, goodAgent);
        assertEq(score, 10_000);
        assertEq(fee, MIN_FEE, "a perfect score pays the best rate");
    }

    function test_aPoorScorePaysTheWorstRate() public {
        vm.prank(poorAgent);
        hook.register(address(swapRouter));

        (uint24 fee,,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(fee, MAX_FEE, "a zero score pays what an unknown counterparty pays");
    }

    function test_theFeeInterpolatesAcrossTheRange() public {
        address middling = address(0x77);
        registry.set(middling, 5_000);
        vm.prank(middling);
        hook.register(address(swapRouter));

        (uint24 fee,,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(fee, MAX_FEE - (MAX_FEE - MIN_FEE) / 2, "half a score is half the discount");
    }

    function test_deregisteringRestoresTheUnknownRate() public {
        vm.prank(goodAgent);
        hook.register(address(swapRouter));
        (uint24 discounted,,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(discounted, MIN_FEE);

        vm.prank(goodAgent);
        hook.deregister(address(swapRouter));
        (uint24 restored,,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(restored, MAX_FEE, "an unclaimed router is unknown again");
    }

    function test_nobodyCanDeregisterSomebodyElsesRouter() public {
        vm.prank(goodAgent);
        hook.register(address(swapRouter));

        vm.prank(poorAgent);
        hook.deregister(address(swapRouter));

        (, address agent,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(agent, goodAgent, "only the agent that claimed a router may release it");
    }

    function test_theDiscountReachesTheSwapper() public {
        BalanceDelta expensive = swap(poolKey, true, -1e15, ZERO_BYTES);

        vm.prank(goodAgent);
        hook.register(address(swapRouter));
        BalanceDelta cheap = swap(poolKey, true, -1e15, ZERO_BYTES);

        assertEq(expensive.amount0(), cheap.amount0(), "inputs differ");
        assertGt(cheap.amount1(), expensive.amount1(), "a good reputation must actually buy a better fill");
    }

    function test_configure_rejectsAnInvertedSchedule() public {
        PoolKey memory other = poolKey;
        other.tickSpacing = 30;
        vm.expectRevert(ReputationFeeHook.MaxBelowMin.selector);
        hook.configure(other, ReputationFeeHook.Config({minFee: 5_000, maxFee: 1_000}));
    }

    function test_initialize_withoutConfig_reverts() public {
        PoolKey memory other = poolKey;
        other.tickSpacing = 30;
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook),
                IHooks.afterInitialize.selector,
                abi.encodeWithSelector(PoolConfigurable.PoolNotConfigured.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        manager.initialize(other, SQRT_PRICE_1_1);
    }

    function testFuzz_theFeeAlwaysSitsInsideTheConfiguredBand(uint256 score) public {
        uint256 bounded = bound(score, 0, 20_000); // deliberately allowed above the scale
        address agent = address(0x1234);
        registry.set(agent, bounded);
        vm.prank(agent);
        hook.register(address(swapRouter));

        (uint24 fee,,) = hook.feeFor(poolId, address(swapRouter));
        assertGe(fee, MIN_FEE);
        assertLe(fee, MAX_FEE);
    }

    // -- Behaviour that is easy to get wrong, pinned so it cannot change unnoticed ---------------------------------

    function test_theFeeIsRoundedTowardsTheHigherFee() public {
        address agent = address(0x3333);
        registry.set(agent, 3_333);
        vm.prank(agent);
        hook.register(address(swapRouter));

        (uint24 fee,,) = hook.feeFor(poolId, address(swapRouter));
        // discount = floor(9900 * 3333 / 10000) = 3299, so the fee is 10000 - 3299, never 6700.
        assertEq(fee, 6_701, "the discount rounds down, so the fee rounds up");
    }

    function test_anyoneCanOverwriteARegisteredRouter() public {
        vm.prank(goodAgent);
        hook.register(address(swapRouter));
        (uint24 before_,,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(before_, MIN_FEE);

        // `register` does not check who holds the router today, so a third party takes it over with its own score.
        vm.expectEmit(true, true, false, false, address(hook));
        emit ReputationFeeHook.RouterRegistered(address(swapRouter), poorAgent);
        vm.prank(poorAgent);
        hook.register(address(swapRouter));

        (uint24 fee, address agent,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(agent, poorAgent, "the last caller of register owns the router");
        assertEq(fee, MAX_FEE, "flow through the router is now priced at the new owner's score");

        // The original agent can take it back the same way.
        vm.prank(goodAgent);
        hook.register(address(swapRouter));
        (uint24 restored,,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(restored, MIN_FEE);
    }

    function test_theOverwrittenAgentCanNoLongerReleaseTheRouter() public {
        vm.prank(goodAgent);
        hook.register(address(swapRouter));
        vm.prank(poorAgent);
        hook.register(address(swapRouter));

        vm.prank(goodAgent);
        hook.deregister(address(swapRouter));
        (, address agent,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(agent, poorAgent, "deregister only works for the agent the router is currently attached to");
    }

    function test_aRouterIsPricedAtTheScoreTheRegistryReportsNow() public {
        address agent = address(0x4242);
        registry.set(agent, 10_000);
        vm.prank(agent);
        hook.register(address(swapRouter));
        (uint24 high,,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(high, MIN_FEE);

        registry.set(agent, 0);
        (uint24 low,,) = hook.feeFor(poolId, address(swapRouter));
        assertEq(low, MAX_FEE, "the score is read on every swap, nothing is cached");
    }

    function test_swapsEmitTheScoreAndTheFeeTheyWerePricedAt() public {
        vm.prank(goodAgent);
        hook.register(address(swapRouter));

        vm.expectEmit(true, true, false, true, address(hook));
        emit ReputationFeeHook.ReputationPriced(poolId, goodAgent, 10_000, MIN_FEE);
        swap(poolKey, true, -1e15, ZERO_BYTES);
    }

    function test_theHookNeverHoldsSwapperFunds() public {
        vm.prank(goodAgent);
        hook.register(address(swapRouter));
        swap(poolKey, true, -1e15, ZERO_BYTES);
        swap(poolKey, false, -1e15, ZERO_BYTES);

        assertEq(currency0.balanceOf(address(hook)), 0, "the fee is an LP fee, not hook revenue");
        assertEq(currency1.balanceOf(address(hook)), 0, "the fee is an LP fee, not hook revenue");
    }

    function test_configureStaysOpenUntilThePoolExists() public {
        PoolKey memory other = poolKey;
        other.tickSpacing = 30;

        hook.configure(other, ReputationFeeHook.Config({minFee: 1, maxFee: 2}));
        // Anybody, including a different caller, can rewrite the terms before initialize.
        vm.prank(poorAgent);
        hook.configure(other, ReputationFeeHook.Config({minFee: 500_000, maxFee: 1_000_000}));
        (uint24 minFee, uint24 maxFee) = hook.configOf(other.toId());
        assertEq(minFee, 500_000);
        assertEq(maxFee, 1_000_000);

        manager.initialize(other, SQRT_PRICE_1_1);

        vm.expectRevert(PoolConfigurable.PoolAlreadyInitialized.selector);
        hook.configure(other, ReputationFeeHook.Config({minFee: 1, maxFee: 2}));
    }

    function test_configure_rejectsAFeeAboveOneHundredPercent() public {
        PoolKey memory other = poolKey;
        other.tickSpacing = 30;
        vm.expectRevert(abi.encodeWithSignature("FeeTooLarge(uint24)", uint24(1_000_001)));
        hook.configure(other, ReputationFeeHook.Config({minFee: 0, maxFee: 1_000_001}));
    }

    function test_aPoolConfiguredWithAZeroMaxFeeCannotBeInitialized() public {
        PoolKey memory other = poolKey;
        other.tickSpacing = 30;
        // `configure` accepts 0 and 0, but `afterInitialize` reads `maxFee == 0` as "never configured".
        hook.configure(other, ReputationFeeHook.Config({minFee: 0, maxFee: 0}));

        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook),
                IHooks.afterInitialize.selector,
                abi.encodeWithSelector(PoolConfigurable.PoolNotConfigured.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        manager.initialize(other, SQRT_PRICE_1_1);
    }

    function test_initialize_withAStaticFee_reverts() public {
        PoolKey memory other = poolKey;
        other.tickSpacing = 30;
        other.fee = 3000;
        hook.configure(other, ReputationFeeHook.Config({minFee: MIN_FEE, maxFee: MAX_FEE}));

        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook),
                IHooks.afterInitialize.selector,
                abi.encodeWithSelector(BaseOverrideFee.NotDynamicFee.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        manager.initialize(other, SQRT_PRICE_1_1);
    }

    function test_theConstructorRefusesARegistryWithAZeroScale() public {
        ScriptedReputationRegistry broken = new ScriptedReputationRegistry(0);
        address target = address(uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG) | (uint160(0x5555) << 144));
        vm.expectRevert(ReputationFeeHook.InvalidRegistry.selector);
        deployCodeTo(
            "src/hooks/ReputationFeeHook.sol:ReputationFeeHook", abi.encode(address(manager), address(broken)), target
        );
    }

    function test_aScoreAboveTheScaleIsTreatedAsPerfect() public {
        ScriptedReputationRegistry wide = new ScriptedReputationRegistry(100);
        ReputationFeeHook other = ReputationFeeHook(
            deployHookToNamespace(
                "src/hooks/ReputationFeeHook.sol:ReputationFeeHook",
                Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG,
                abi.encode(address(manager), address(wide)),
                0x5556
            )
        );
        wide.set(goodAgent, 250);
        wide.set(poorAgent, 50);
        PoolKey memory key = poolKey;
        key.hooks = IHooks(address(other));
        other.configure(key, ReputationFeeHook.Config({minFee: MIN_FEE, maxFee: MAX_FEE}));

        vm.prank(goodAgent);
        other.register(address(swapRouter));
        (uint24 capped,, uint256 score) = other.feeFor(key.toId(), address(swapRouter));
        assertEq(score, 250);
        assertEq(capped, MIN_FEE, "a score at or above the scale pays the minimum, it cannot go below it");

        vm.prank(poorAgent);
        other.register(address(swapRouter));
        (uint24 half,,) = other.feeFor(key.toId(), address(swapRouter));
        assertEq(half, MAX_FEE - (MAX_FEE - MIN_FEE) / 2, "the scale comes from the registry, not from a constant");
    }

    function test_aRegistryThatRevertsStopsSwapsThroughRegisteredRoutersOnly() public {
        ScriptedReputationRegistry flaky = new ScriptedReputationRegistry(10_000);
        ReputationFeeHook other = ReputationFeeHook(
            deployHookToNamespace(
                "src/hooks/ReputationFeeHook.sol:ReputationFeeHook",
                Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG,
                abi.encode(address(manager), address(flaky)),
                0x5557
            )
        );
        PoolKey memory key = poolKey;
        key.hooks = IHooks(address(other));
        other.configure(key, ReputationFeeHook.Config({minFee: MIN_FEE, maxFee: MAX_FEE}));
        manager.initialize(key, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(key, ModifyLiquidityParams(-12000, 12000, 1e19, bytes32(0)), ZERO_BYTES);

        flaky.setReverting(true);

        // An unregistered router never reaches the registry, so it still trades, at the unknown rate.
        swap(key, true, -1e15, ZERO_BYTES);

        // A registered router needs the registry, and the hook does not catch its revert.
        vm.prank(goodAgent);
        other.register(address(swapRouter));
        vm.expectRevert();
        swap(key, true, -1e15, ZERO_BYTES);
    }
}
