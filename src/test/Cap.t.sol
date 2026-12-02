// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.18;

import {CapSetup} from "./utils/CapSetup.sol";
import {BaseOperationTest} from "./base/Operation.t.sol";
import {BaseShutdownTest} from "./base/Shutdown.t.sol";
import {BaseLeverScenariosTest} from "./base/LeverScenarios.t.sol";
import {FunctionSignatureTest} from "./FunctionSignature.t.sol";
import {ICapExchange, ISettableAprOracle, ICentralAprOracleGov} from "./interfaces/ICap.sol";

import {StrategyAprOracle} from "../periphery/StrategyAprOracle.sol";
import {IDutchDesk} from "../interfaces/IDutchDesk.sol";
import {ITroveManager} from "../interfaces/ITroveManager.sol";

/// @notice stcUSD/USDC specific tests: conversions through the live venue and its allowlist, borrowing only the
///         lender's idle, and the APR from the stcUSD rate posted on-chain
contract CapTest is CapSetup {

    StrategyAprOracle public constant APR_ORACLE = StrategyAprOracle(0xb29932484A755B19bbFe4BFdbc1bD21815Eab197);
    ISettableAprOracle public constant SETTABLE_APR_ORACLE =
        ISettableAprOracle(0x7c429a498Af1F3671824672A414e844da5592132);
    ICentralAprOracleGov public constant CENTRAL_APR_ORACLE =
        ICentralAprOracleGov(0x1981AD9F44F2EA9aDd2dC4AD7D075c102C70aF92);

    function test_setupStrategyOK_cap() public view {
        assertEq(strategy.asset(), tokenAddrs["USDC"], "!asset");
        assertEq(strategy.collateralToken(), STCUSD, "!collateral");
        assertEq(strategy.TROVE_MANAGER(), troveManager, "!troveManager");
        assertEq(strategy.exchange(), CAP_EXCHANGE, "!exchange");
        assertFalse(strategy.ALLOW_REDEMPTION(), "!allowRedemption");
        assertEq(strategy.slippage(), 1, "!slippage");
        assertGt(asset.allowance(address(strategy), CAP_EXCHANGE), type(uint128).max, "!asset allowance");
        assertGt(collateral.allowance(address(strategy), CAP_EXCHANGE), type(uint128).max, "!collateral allowance");
        assertTrue(ICapExchange(CAP_EXCHANGE).allowed(address(strategy)), "!allowlisted");
    }

    function test_convertAssetToCollateral(
        uint256 _amount
    ) public {
        _amount = bound(_amount, minFuzzAmount, maxFuzzAmount);
        airdrop(asset, address(strategy), _amount);

        uint256 _idleBefore = strategy.balanceOfAsset() - _amount;
        uint256 _looseBefore = strategy.balanceOfCollateralToken();

        vm.prank(emergencyAdmin);
        strategy.convertAssetToCollateral(_amount);

        // Minted and staked through Cap, within slippage of the oracle value
        uint256 _value = _collateralValue(strategy.balanceOfCollateralToken() - _looseBefore);
        assertGe(_value, _amount * (MAX_BPS - strategy.slippage()) / MAX_BPS, "!slippage");
        assertLe(_value, _amount * (MAX_BPS + strategy.slippage()) / MAX_BPS, "!value high");
        assertEq(strategy.balanceOfAsset(), _idleBefore, "!idle");
    }

    function test_convertCollateralToAsset(
        uint256 _amount
    ) public {
        _amount = bound(_amount, minFuzzAmount, maxFuzzAmount);
        uint256 _shares = _amount * 1e36 / _price();
        airdrop(collateral, address(strategy), _shares);

        uint256 _expected = _collateralValue(_shares);
        uint256 _idleBefore = strategy.balanceOfAsset();
        uint256 _lossBefore = strategy.slippagePeriodLoss();

        vm.prank(emergencyAdmin);
        strategy.convertCollateralToAsset(_shares);

        // Unstaked and burned through Cap, within slippage of the oracle value, and any shortfall is recorded as loss
        uint256 _received = strategy.balanceOfAsset() - _idleBefore;
        assertGe(_received, _expected * (MAX_BPS - strategy.slippage()) / MAX_BPS, "!slippage");
        assertLe(_received, _expected * (MAX_BPS + strategy.slippage()) / MAX_BPS, "!value high");
        assertEq(
            strategy.slippagePeriodLoss() - _lossBefore, _expected > _received ? _expected - _received : 0, "!loss"
        );
        assertEq(strategy.balanceOfCollateralToken(), 0, "!loose");
    }

    function test_exchange_onlyStakesForAllowlisted() public {
        vm.prank(SMS);
        ICapExchange(CAP_EXCHANGE).setAllowed(address(strategy), false);

        // Off the allowlist we can't stake
        airdrop(asset, address(strategy), 1_000e6);
        vm.expectRevert("!allowed");
        vm.prank(emergencyAdmin);
        strategy.convertAssetToCollateral(1_000e6);

        // But we can still unstake, so the allowlist can't trap an exit
        airdrop(collateral, address(strategy), 1_000e18);
        vm.prank(emergencyAdmin);
        strategy.convertCollateralToAsset(1_000e18);
        assertEq(strategy.balanceOfCollateralToken(), 0, "!unstaked");
    }

    function test_lever_cappedByLenderIdle(
        uint256 _amount
    ) public {
        _amount = bound(_amount, minFuzzAmount, maxFuzzAmount);
        mintAndDepositIntoStrategy(strategy, user, _amount);

        // Leave the lender with less idle than the lever-up wants
        uint256 _idle = _amount / 2;
        _drainLenderIdle(_idle);

        uint256 _debtBefore = strategy.balanceOfDebt();
        uint256 _nonceBefore = IDutchDesk(strategy.DUTCH_DESK()).nonce();

        vm.prank(keeper);
        strategy.tend();

        // Borrowed all of the idle, without redeeming any Trove
        assertEq(asset.balanceOf(lender), 0, "!lender idle");
        assertGe(strategy.balanceOfDebt() - _debtBefore, _idle, "!borrowed");
        assertEq(IDutchDesk(strategy.DUTCH_DESK()).nonce(), _nonceBefore, "!redeemed");
        assertLt(
            strategy.getCurrentLeverageRatio(),
            strategy.targetLeverageRatio() - strategy.leverageBuffer(),
            "!under target"
        );
    }

    function test_operation_cap(
        uint256 _amount
    ) public {
        _amount = bound(_amount, minFuzzAmount, maxFuzzAmount);
        mintAndDepositIntoStrategy(strategy, user, _amount);

        uint256 _upfrontFee = _tendAndGetUpfrontFee();
        _assertAtTargetLeverage();

        vm.startPrank(management);
        strategy.setLossLimitRatio(100);
        vm.stopPrank();

        vm.prank(keeper);
        strategy.report();

        skip(REPAY_COOLDOWN + 1);

        uint256 _balanceBefore = asset.balanceOf(user);
        uint256 _shares = strategy.balanceOf(user);
        vm.prank(user);
        strategy.redeem(_shares, user, user);

        // Lost at most the upfront fee, plus the Cap conversions
        assertGe(asset.balanceOf(user) - _balanceBefore + _upfrontFee + _maxSwapLoss(_amount), _amount, "!loss");
    }

    function test_emergencyWithdraw_cap(
        uint256 _amount
    ) public {
        _amount = bound(_amount, minFuzzAmount, maxFuzzAmount);
        mintAndDepositIntoStrategy(strategy, user, _amount);

        uint256 _upfrontFee = _tendAndGetUpfrontFee();

        // Shut down and close the Trove, which leaves the equity as loose stcUSD
        skip(REPAY_COOLDOWN + 1);
        vm.startPrank(emergencyAdmin);
        strategy.shutdownStrategy();
        strategy.emergencyWithdraw(type(uint256).max);
        vm.stopPrank();
        assertEq(strategy.balanceOfDebt(), 0, "!debt");
        assertGt(strategy.balanceOfCollateralToken(), 0, "!loose");

        // Unstake and burn it through Cap
        vm.prank(emergencyAdmin);
        strategy.convertCollateralToAsset(type(uint256).max);
        assertEq(strategy.balanceOfCollateralToken(), 0, "!converted");

        vm.startPrank(management);
        strategy.setLossLimitRatio(100);
        strategy.report();
        vm.stopPrank();

        uint256 _balanceBefore = asset.balanceOf(user);
        uint256 _shares = strategy.balanceOf(user);
        vm.prank(user);
        strategy.redeem(_shares, user, user);

        // Lost at most the upfront fee, plus the Cap conversions
        assertGe(asset.balanceOf(user) - _balanceBefore + _upfrontFee + _maxSwapLoss(_amount), _amount, "!loss");
    }

    function test_aprOracle_cap() public {
        // Run the Trove at the minimum rate so the loop earns a positive spread, and lever up
        uint256 _minRate = ITroveManager(troveManager).min_annual_interest_rate();
        vm.prank(emergencyAdmin);
        strategy.adjustInterestRate(_minRate, 0, 0, type(uint256).max);
        mintAndDepositIntoStrategy(strategy, user, 100_000e6);
        vm.prank(keeper);
        strategy.tend();

        // The central oracle has no stcUSD rate yet, so there is nothing to quote
        assertEq(APR_ORACLE.aprAfterDebtChange(address(strategy), 0), 0, "!no rate");

        // SMS points stcUSD at the settable oracle, and the bot posts its rate there
        uint256 _stcusdApr = 0.059e18;
        vm.prank(SMS);
        CENTRAL_APR_ORACLE.setOracle(STCUSD, address(SETTABLE_APR_ORACLE));
        vm.prank(SETTABLE_APR_ORACLE.governance());
        SETTABLE_APR_ORACLE.setRate(STCUSD, _stcusdApr);

        // Levered stcUSD yield minus the borrow cost on the borrowed share. Flex rates are in USDC precision
        uint256 _leverage = strategy.getCurrentLeverageRatio();
        uint256 _apr = APR_ORACLE.aprAfterDebtChange(address(strategy), 0);
        assertEq(_apr, _leverage * _stcusdApr / 1e18 - (_leverage - 1e18) * (_minRate * 1e12) / 1e18, "!apr");

        // A posted rate doesn't move with our size
        assertEq(APR_ORACLE.aprAfterDebtChange(address(strategy), 1_000_000e6), _apr, "!delta");
    }

    /// @dev Tend, returning the upfront fee Flex added to the debt on top of what we borrowed
    function _tendAndGetUpfrontFee() internal returns (uint256) {
        uint256 _debtBefore = strategy.balanceOfDebt();
        uint256 _lenderIdleBefore = asset.balanceOf(lender);

        vm.prank(keeper);
        strategy.tend();

        return strategy.balanceOfDebt() - _debtBefore - (_lenderIdleBefore - asset.balanceOf(lender));
    }

    /// @dev Swaps are capped at `slippage` of the levered position
    function _maxSwapLoss(
        uint256 _amount
    ) internal view returns (uint256) {
        return _amount * strategy.targetLeverageRatio() / 1e18 * strategy.slippage() / MAX_BPS;
    }

    function _collateralValue(
        uint256 _shares
    ) internal view returns (uint256) {
        return _shares * _price() / 1e36;
    }

    function _price() internal view returns (uint256) {
        return ITroveManager(troveManager).price_oracle().get_price();
    }

}

/// @notice Runs the shared suites against the stcUSD/USDC looper
contract CapBaseOperationTest is BaseOperationTest, CapSetup {

    function setUp() public override(BaseOperationTest, CapSetup) {
        CapSetup.setUp();
    }

}

contract CapBaseShutdownTest is BaseShutdownTest, CapSetup {

    function setUp() public override(BaseShutdownTest, CapSetup) {
        CapSetup.setUp();
    }

}

contract CapBaseLeverScenariosTest is BaseLeverScenariosTest, CapSetup {

    function setUp() public override(BaseLeverScenariosTest, CapSetup) {
        CapSetup.setUp();
    }

}

contract CapFunctionSignatureTest is FunctionSignatureTest, CapSetup {

    function setUp() public override(FunctionSignatureTest, CapSetup) {
        CapSetup.setUp();
    }

}
