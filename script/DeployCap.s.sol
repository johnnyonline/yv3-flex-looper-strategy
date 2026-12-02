// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

import {IStrategyInterface} from "../src/interfaces/IStrategyInterface.sol";

import {FlexLooperStrategy as Strategy} from "../src/Strategy.sol";

import "forge-std/Script.sol";

interface IAprOracle {

    function setOracle(
        address _strategy,
        address _oracle
    ) external;

}

// ---- Usage ----
// forge script script/DeployCap.s.sol:DeployCap --verify --slow -g 150 --etherscan-api-key $KEY --rpc-url $ETH_RPC_URL --broadcast

// NOTE: SMS has to allowlist the strategy on the exchange (`setAllowed`) before it can open its Trove

// verify:
// --constructor-args $(cast abi-encode "constructor(address,address,string,address,address,bool,address)" 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48 0x88887bE419578051FF9F4eb6C858A951921D8888 "stcUSD/USDC Flex Looper" 0x29e3962CB7a153bFB79c2a5b4466121422154ff9 0xA1BE7034B2Aa8e72D81E17420B6C6C4f0035Fdd4 false 0xFEB4acf3df3cDEA7399794D0869ef76A6EfAff52)

contract DeployCap is Script {

    address private constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48; // asset
    address private constant STCUSD = 0x88887bE419578051FF9F4eb6C858A951921D8888; // collateral
    address private constant TROVE_MANAGER = 0x29e3962CB7a153bFB79c2a5b4466121422154ff9; // stcUSD/USDC market
    address private constant EXCHANGE = 0xA1BE7034B2Aa8e72D81E17420B6C6C4f0035Fdd4; // CapUSDExchange
    address private constant APR_ORACLE = 0xb29932484A755B19bbFe4BFdbc1bD21815Eab197; // StrategyAprOracle

    address private constant DEPLOYER = 0x420ACF637D662b80cca8bEfb327AA24039E7e0Fa; // gm.johnnyonline.eth
    address private constant SMS = 0x16388463d60FFE0661Cf7F1f31a7D658aC790ff7; // sms mainnet
    address private constant KEEPER = 0x604e586F17cE106B64185A7a0d2c1Da5bAce711E; // yHaaS mainnet
    address private constant EMERGENCY_ADMIN = 0xe5e2Baf96198c56380dDD5E992D7d1ADa0e989c0; // sam mainnet
    address private constant PERFORMANCE_FEE_RECIPIENT = 0x5A74Cb32D36f2f517DB6f7b0A0591e09b22cDE69; // Accountant mainnet
    address private constant CHAD = 0xFEB4acf3df3cDEA7399794D0869ef76A6EfAff52; // Chad mainnet

    IAprOracle private constant CENTRAL_APR_ORACLE = IAprOracle(0x1981AD9F44F2EA9aDd2dC4AD7D075c102C70aF92);

    function run() external {
        uint256 _privateKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address _deployer = vm.addr(_privateKey);
        require(_deployer == DEPLOYER, "!deployer");

        vm.startBroadcast(_privateKey);

        address _strategy = address(
            new Strategy(
                USDC, // asset
                STCUSD, // collateralToken
                "stcUSD/USDC Flex Looper", // name
                TROVE_MANAGER, // troveManager
                EXCHANGE, // exchange
                false, // allowRedemption
                CHAD // governance
            )
        );

        IStrategyInterface strategy = IStrategyInterface(_strategy);
        strategy.setLeverageParams(8e18, 0.5e18, 9e18); // 8x target, 0.5x buffer, 9x max (market MCR is 110% -> liquidates at 11x)
        strategy.setSlippage(1); // 0.01%
        strategy.setAllowed(SMS, true);
        strategy.setKeeper(KEEPER);
        strategy.setPerformanceFeeRecipient(PERFORMANCE_FEE_RECIPIENT);
        strategy.setPerformanceFee(0);
        strategy.setProfitMaxUnlockTime(0);
        strategy.setEmergencyAdmin(EMERGENCY_ADMIN);

        // Register the looper APR oracle. It reads stcUSD's rate from the central oracle
        CENTRAL_APR_ORACLE.setOracle(_strategy, APR_ORACLE);

        strategy.setPendingManagement(SMS);

        vm.stopBroadcast();

        console.log("-----------------------------");
        console.log("Strategy deployed at: ", _strategy);
        console.log("-----------------------------");
    }

}

// Strategy deployed at:  0xFd9494bFB528a1F63bB3C29682857BBcF829a820