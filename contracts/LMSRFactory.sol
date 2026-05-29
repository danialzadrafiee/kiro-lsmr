// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./LMSRMarket.sol";

/**
 * @title LMSRFactory
 * @notice Single-deployment hub for multiple LMSR prediction markets.
 *
 *  Flow:
 *   1. Admin deploys LMSRFactory once → a shared MockToken is created
 *      (that's nonce 1 for the factory).
 *   2. Admin calls createMarket() → factory mints the deposit to itself,
 *      pre-computes the market address (nonce = markets.length + 2),
 *      approves it, then deploys.
 *   3. Users call mintTokens() to get test tokens, then trade on any market.
 *   4. Admin resolves markets and calls adminWithdraw on each.
 */
contract LMSRFactory {

    // ── State ─────────────────────────────────────────────────────────
    address public immutable admin;
    MockToken public immutable token;   // deployed at factory nonce=1

    struct MarketInfo {
        address addr;
        string  question;
        uint256 liability;
        uint256 feeRate;
        uint256 createdAt;
    }

    MarketInfo[] private _markets;

    // ── Events ────────────────────────────────────────────────────────
    event MarketCreated(address indexed market, string question, uint256 index);

    // ── Constructor ───────────────────────────────────────────────────
    // factory nonce goes: 0→constructor, 1→MockToken deploy
    constructor() {
        admin = msg.sender;
        token = new MockToken();  // factory nonce = 1 after this
    }

    // ── Create market ─────────────────────────────────────────────────
    /**
     * @notice Deploy a new LMSRMarket funded by the factory.
     * @param question      Human-readable question string
     * @param liabilityWAD  Max admin risk in WAD (e.g. 500e18 = 500 tokens)
     * @param feeRateWAD    Fee in WAD (e.g. 2e16 = 2%)
     */
    function createMarket(
        string calldata question,
        uint256 liabilityWAD,
        uint256 feeRateWAD
    ) external onlyAdmin returns (address marketAddr) {
        require(liabilityWAD > 0,              "liability=0");
        require(feeRateWAD < 1e18,             "fee>=100%");
        require(bytes(question).length > 0,    "empty question");

        // Factory CREATE nonce:
        //   nonce 1 = MockToken (in constructor)
        //   nonce 2 = first market, nonce 3 = second market, …
        uint256 nextNonce = _markets.length + 2;

        // Pre-compute where the next `new LMSRMarket(...)` will land
        marketAddr = _computeCreateAddress(address(this), nextNonce);

        // Mint deposit to factory, then approve the predicted market address
        token.mint(liabilityWAD);
        token.approve(marketAddr, liabilityWAD);

        // Deploy — constructor pulls liabilityWAD from factory via transferFrom
        LMSRMarket market = new LMSRMarket(
            address(token),
            liabilityWAD,
            feeRateWAD,
            question,
            msg.sender   // real admin keeps resolve/withdraw rights
        );

        // Sanity: confirm address matched prediction
        require(address(market) == marketAddr, "address mismatch");

        _markets.push(MarketInfo({
            addr:      marketAddr,
            question:  question,
            liability: liabilityWAD,
            feeRate:   feeRateWAD,
            createdAt: block.timestamp
        }));

        emit MarketCreated(marketAddr, question, _markets.length - 1);
    }

    // ── Token helpers (open for demo use) ────────────────────────────

    /// @notice Mint test tokens to any address (open — demo only)
    function mintTokens(address to, uint256 amount) external {
        token.mintTo(to, amount);
    }

    /// @notice Batch mint to multiple addresses (admin shortcut)
    function batchMint(address[] calldata recipients, uint256 amount) external onlyAdmin {
        for (uint256 i = 0; i < recipients.length; i++) {
            token.mintTo(recipients[i], amount);
        }
    }

    // ── Views ─────────────────────────────────────────────────────────

    function marketCount() external view returns (uint256) {
        return _markets.length;
    }

    function getMarket(uint256 index) external view returns (MarketInfo memory) {
        return _markets[index];
    }

    function getAllMarkets() external view returns (MarketInfo[] memory) {
        return _markets;
    }

    // ── Internal: RLP-based CREATE address prediction ─────────────────

    /// @dev Mirrors ethers.js getCreateAddress — keccak256(rlp([addr, nonce]))[12:]
    function _computeCreateAddress(address deployer, uint256 nonce)
        internal pure returns (address)
    {
        bytes memory data;
        if      (nonce == 0x00)        data = abi.encodePacked(hex"d694", deployer, hex"80");
        else if (nonce <= 0x7f)        data = abi.encodePacked(hex"d694", deployer, uint8(nonce));
        else if (nonce <= 0xff)        data = abi.encodePacked(hex"d794", deployer, hex"81", uint8(nonce));
        else if (nonce <= 0xffff)      data = abi.encodePacked(hex"d894", deployer, hex"82", uint16(nonce));
        else                           data = abi.encodePacked(hex"d994", deployer, hex"83", uint24(nonce));
        return address(uint160(uint256(keccak256(data))));
    }

    modifier onlyAdmin() {
        require(msg.sender == admin, "not admin");
        _;
    }
}
