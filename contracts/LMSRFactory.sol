// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./LMSRMarket.sol";
import "./MockToken.sol";

/**
 * @title LMSRFactory
 * @notice Deploy and manage multiple LMSR prediction markets.
 *
 * Flow:
 *   1. Deploy LMSRFactory once → a shared MockToken is created automatically.
 *   2. Call createMarket() to deploy a new prediction market.
 *      Factory mints the deposit, approves the market, and deploys it.
 *   3. Users call mintTokens() to get test tokens.
 *   4. Users trade on any market via the market contract directly.
 *   5. Admin resolves markets and calls adminWithdraw on each.
 */
contract LMSRFactory {

    address public immutable admin;
    MockToken public immutable token;

    struct MarketInfo {
        address addr;
        string  question;
        uint256 liability;
        uint256 feeRate;
        uint256 createdAt;
        bool    resolved;
    }

    MarketInfo[] private _markets;

    event MarketCreated(address indexed market, string question, uint256 index);

    constructor() {
        admin = msg.sender;
        token = new MockToken("TUSDCE", "TUSDCE", 18, msg.sender);
    }

    // ── Create Market ──────────────────────────────────────────────────

    /**
     * @notice Deploy a new LMSRMarket funded by the factory.
     * @param question      Human-readable question (e.g. "Will X happen?")
     * @param liabilityWAD  Max admin risk in WAD (e.g. 500e18 = 500 tokens)
     * @param feeRateWAD    Fee in WAD (e.g. 2e16 = 2%)
     */
    function createMarket(
        string calldata question,
        uint256 liabilityWAD,
        uint256 feeRateWAD
    ) external onlyAdmin returns (address marketAddr) {
        require(liabilityWAD > 0,           "liability=0");
        require(feeRateWAD < 1e18,          "fee>=100%");
        require(bytes(question).length > 0, "empty question");

        // Pre-compute where the next CREATE will land so we can approve it first.
        // Factory nonces: 0=constructor, 1=MockToken, 2=first market, 3=second, ...
        uint256 nextNonce = _markets.length + 2;
        marketAddr = _computeCreateAddress(address(this), nextNonce);

        // Mint deposit to factory, approve the predicted market address
        token.mintTo(address(this), liabilityWAD);
        token.approve(marketAddr, liabilityWAD);

        // Deploy — constructor pulls liabilityWAD via transferFrom
        LMSRMarket market = new LMSRMarket(
            address(token),
            liabilityWAD,
            feeRateWAD,
            question,
            admin   // admin keeps resolve/withdraw rights
        );

        require(address(market) == marketAddr, "address mismatch");

        _markets.push(MarketInfo({
            addr:      marketAddr,
            question:  question,
            liability: liabilityWAD,
            feeRate:   feeRateWAD,
            createdAt: block.timestamp,
            resolved:  false
        }));

        emit MarketCreated(marketAddr, question, _markets.length - 1);
    }

    // ── Token Helpers ──────────────────────────────────────────────────

    /// @notice Mint test tokens to any address (open for demo)
    function mintTokens(address to, uint256 amount) external {
        token.mintTo(to, amount);
    }

    /// @notice Batch mint to multiple addresses
    function batchMint(address[] calldata recipients, uint256 amount) external onlyAdmin {
        for (uint256 i = 0; i < recipients.length; i++) {
            token.mintTo(recipients[i], amount);
        }
    }

    // ── Views ──────────────────────────────────────────────────────────

    function marketCount() external view returns (uint256) {
        return _markets.length;
    }

    function getMarket(uint256 index) external view returns (MarketInfo memory) {
        require(index < _markets.length, "out of range");
        return _markets[index];
    }

    function getAllMarkets() external view returns (MarketInfo[] memory) {
        return _markets;
    }

    // ── Internal: RLP-based CREATE address prediction ──────────────────

    /// @dev Mirrors ethers.js getCreateAddress — keccak256(rlp([addr, nonce]))[12:]
    function _computeCreateAddress(address deployer, uint256 nonce)
        internal pure returns (address)
    {
        bytes memory data;
        if      (nonce == 0x00)   data = abi.encodePacked(hex"d694", deployer, hex"80");
        else if (nonce <= 0x7f)   data = abi.encodePacked(hex"d694", deployer, uint8(nonce));
        else if (nonce <= 0xff)   data = abi.encodePacked(hex"d794", deployer, hex"81", uint8(nonce));
        else if (nonce <= 0xffff) data = abi.encodePacked(hex"d894", deployer, hex"82", uint16(nonce));
        else                      data = abi.encodePacked(hex"d994", deployer, hex"83", uint24(nonce));
        return address(uint160(uint256(keccak256(data))));
    }

    modifier onlyAdmin() {
        require(msg.sender == admin, "not admin");
        _;
    }
}
