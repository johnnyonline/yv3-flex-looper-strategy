// SPDX-License-Identifier: AGPL-3.0
pragma solidity ^0.8.18;

import {FlexLooperStrategy} from "../../Strategy.sol";
import {IStrategyInterface} from "../../interfaces/IStrategyInterface.sol";
import {ITroveManager} from "../../interfaces/ITroveManager.sol";

import {ICapExchange} from "../interfaces/ICap.sol";

import {Setup, ERC20, ILender} from "./Setup.sol";

/// @notice Setup for the stcUSD/USDC looper on the live market, converting through the live CapUSDExchange
abstract contract CapSetup is Setup {

    address public constant STCUSD = 0x88887bE419578051FF9F4eb6C858A951921D8888;
    address public constant STCUSD_TROVE_MANAGER = 0x29e3962CB7a153bFB79c2a5b4466121422154ff9; // stcUSD/USDC market
    address public constant CAP_EXCHANGE = 0xA1BE7034B2Aa8e72D81E17420B6C6C4f0035Fdd4; // CapUSDExchange
    address public constant SMS = 0x16388463d60FFE0661Cf7F1f31a7D658aC790ff7;

    function setUp() public virtual override {
        vm.createSelectFork(vm.envString("ETH_RPC_URL"), 26_530_000);

        _setTokenAddrs();

        // Set asset / collateral
        asset = ERC20(tokenAddrs["USDC"]);
        collateral = ERC20(STCUSD);
        decimals = asset.decimals();

        troveManager = STCUSD_TROVE_MANAGER;
        lender = ITroveManager(troveManager).lender();

        // Without redemption the strategy only borrows the lender's idle, so lift its deposit limit and seed plenty
        vm.prank(IStrategyInterface(lender).management());
        ILender(lender).setDepositLimit(type(uint256).max);
        _seedLenderLiquidity(LENDER_LIQUIDITY_SEED);

        // Deploy strategy and set variables
        strategy = IStrategyInterface(_deployCapStrategy());

        _openInitialTrove(strategy);

        factory = strategy.FACTORY();

        // label all the used addresses for traces
        vm.label(keeper, "keeper");
        vm.label(factory, "factory");
        vm.label(lender, "lender");
        vm.label(STCUSD, "collateral");
        vm.label(address(asset), "asset");
        vm.label(management, "management");
        vm.label(troveManager, "troveManager");
        vm.label(CAP_EXCHANGE, "capExchange");
        vm.label(address(strategy), "strategy");
        vm.label(performanceFeeRecipient, "performanceFeeRecipient");
    }

    function _deployCapStrategy() internal returns (address) {
        // we save the strategy as a IStrategyInterface to give it the needed interface
        IStrategyInterface _strategy = IStrategyInterface(
            address(
                new FlexLooperStrategy(
                    address(asset), // _asset
                    STCUSD, // _collateralToken
                    "stcUSD/USDC Flex Looper", // _name
                    troveManager, // _troveManager
                    CAP_EXCHANGE, // _exchange
                    false, // _allowRedemption
                    management // _governance
                )
            )
        );

        // Set the roles, as the deploy script does
        _strategy.setPerformanceFeeRecipient(performanceFeeRecipient);
        _strategy.setKeeper(keeper);
        _strategy.setPendingManagement(management);
        _strategy.setEmergencyAdmin(emergencyAdmin);

        vm.startPrank(management);
        _strategy.acceptManagement();
        _strategy.setAllowed(user, true);
        _strategy.setAllowed(seeder, true);
        _strategy.setMaxGasPriceToTend(type(uint256).max);
        _strategy.setProfitMaxUnlockTime(0);
        _strategy.setSlippage(1); // As the deploy script does
        vm.stopPrank();

        // The exchange only stakes for the accounts SMS allowlists
        vm.prank(SMS);
        ICapExchange(CAP_EXCHANGE).setAllowed(address(_strategy), true);

        return address(_strategy);
    }

}
