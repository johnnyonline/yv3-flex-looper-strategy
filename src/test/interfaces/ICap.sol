// SPDX-License-Identifier: AGPL-3.0
pragma solidity 0.8.23;

interface ICapExchange {

    function allowed(
        address _account
    ) external view returns (bool);
    function setAllowed(
        address _account,
        bool _isAllowed
    ) external;

}

interface ISettableAprOracle {

    function governance() external view returns (address);
    function setRate(
        address _asset,
        uint256 _rate
    ) external;

}

interface ICentralAprOracleGov {

    function setOracle(
        address _strategy,
        address _oracle
    ) external;

}
