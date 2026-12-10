// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {IAgentReputation} from "src/interfaces/IAgentReputation.sol";

/**
 * @title ScriptedReputationRegistry
 * @notice A registry whose scale is chosen at construction, whose scores are not capped, and which can be told to
 * revert, so the hook can be tested against registries that behave worse than {SimpleReputationRegistry}.
 * @dev It still satisfies {IAgentReputation} honestly: the only misbehaviour is the one a test asks for.
 */
contract ScriptedReputationRegistry is IAgentReputation {
    uint256 public immutable SCALE;
    bool public reverting;

    mapping(address => uint256) private _scores;

    constructor(uint256 scale) {
        SCALE = scale;
    }

    function set(address agent, uint256 score) external {
        _scores[agent] = score;
    }

    function setReverting(bool value) external {
        reverting = value;
    }

    /// @inheritdoc IAgentReputation
    function scoreOf(address agent) external view returns (uint256) {
        require(!reverting, "registry unavailable");
        return _scores[agent];
    }

    /// @inheritdoc IAgentReputation
    function scoreScale() external view returns (uint256) {
        return SCALE;
    }
}
