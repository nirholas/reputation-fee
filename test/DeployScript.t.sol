// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";

import {DeployReputationFee} from "script/Deploy.s.sol";
import {ReputationFeeHook} from "src/hooks/ReputationFeeHook.sol";
import {IHookMetadata} from "src/interfaces/IHookMetadata.sol";
import {Chains} from "src/libraries/Chains.sol";
import {SimpleReputationRegistry} from "./doubles/SimpleReputationRegistry.sol";

/// @notice Runs the real deploy script end to end, so a script that stops compiling or deploys a hook that cannot
/// work fails here instead of at broadcast time. `forge test` does not build `script/` on its own.
contract DeployScriptTest is Test {
    /// @dev One test on purpose: the registry address travels in a process-wide environment variable, and Foundry
    /// runs tests in parallel, so two tests setting it would race.
    function test_theScriptDeploysAHookForARegistryAndRefusesOneWithNoCode() public {
        vm.chainId(Chains.BASE);
        DeployReputationFee script = new DeployReputationFee();

        vm.setEnv("REPUTATION_REGISTRY", vm.toString(address(0xdead)));
        vm.expectRevert(bytes("REPUTATION_REGISTRY has no code on this chain"));
        script.run();

        SimpleReputationRegistry registry = new SimpleReputationRegistry();
        vm.setEnv("REPUTATION_REGISTRY", vm.toString(address(registry)));

        // Mine the address first: the miner skips addresses that already hold code, so it has to run before the
        // deploy to name the address the script is expected to land on.
        (address expected,) = HookMiner.find(
            Chains.CREATE2_DEPLOYER,
            uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG),
            type(ReputationFeeHook).creationCode,
            abi.encode(Chains.poolManager(Chains.BASE), registry)
        );
        assertEq(expected.code.length, 0);

        script.run();

        assertGt(expected.code.length, 0, "no hook at the mined address");
        assertEq(IHookMetadata(expected).hookName(), "ReputationFee");
        assertEq(address(ReputationFeeHook(expected).registry()), address(registry));
        assertEq(address(ReputationFeeHook(expected).poolManager()), address(Chains.poolManager(Chains.BASE)));

        // A second run finds the hook already deployed and must report that rather than revert.
        script.run();
    }
}
