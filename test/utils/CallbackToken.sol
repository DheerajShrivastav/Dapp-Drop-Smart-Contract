// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.31;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @dev Implemented by a contract that pays with CallbackToken.
interface ITokensToSend {
    function tokensToSend() external;
}

/// @notice An ERC20 that calls a paying contract while its tokens are being pulled, as ERC-777 does.
contract CallbackToken is ERC20 {
    constructor() ERC20("Callback", "CB") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (from.code.length != 0) {
            ITokensToSend(from).tokensToSend();
        }
        return super.transferFrom(from, to, amount);
    }
}
