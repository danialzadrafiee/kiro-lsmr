// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title LMSRMarket — Logarithmic Market Scoring Rule AMM
 * @notice Prediction market identical to the JS/React prototype.
 *         All amounts in WAD (1e18 = 1 token unit).
 *
 * ── MATH ──────────────────────────────────────────────────────────────
 *  b        = initialLiability / ln(2)
 *  C(q)     = b · ln( e^(qY/b) + e^(qN/b) )       [cost function]
 *  P_yes    = e^(qY/b) / (e^(qY/b) + e^(qN/b))    [softmax price]
 *  MaxLoss  = b · ln(2) = initialLiability
 * ──────────────────────────────────────────────────────────────────────
 *
 * Deploy on Remix with any ERC-20 token (or use the built-in mock).
 */

// ── FIXED-POINT MATH (WAD = 1e18) ────────────────────────────────────
library FixedPointMath {
    uint256 internal constant WAD = 1e18;
    int256  internal constant IWAD = 1e18;

    // ln(2) * WAD
    uint256 internal constant LN2 = 693147180559945309;

    /**
     * @dev Natural log of x (WAD-scaled).
     *      Uses the identity: ln(x) = log2(x) * ln(2)
     *      Implementation: iterative halving + Taylor series.
     *      Accurate to ~18 significant digits.
     *      x must be > 0.
     */
    function ln(uint256 x) internal pure returns (int256 r) {
        require(x > 0, "ln(0)");
        // Reduce x into [1, 2) by factoring out powers of 2
        int256 k = 0;
        uint256 y = x;
        while (y >= 2 * WAD) { y >>= 1; k++; }
        while (y < WAD)       { y <<= 1; k--; }
        // y is now in [WAD, 2*WAD)
        // ln(y/WAD) via Padé / Horner for t = (y - WAD)/(y + WAD)
        // ln(x) = 2 * atanh(t) where t = (x-1)/(x+1)
        int256 iy = int256(y);
        int256 t = (iy - IWAD) * IWAD / (iy + IWAD);
        int256 t2 = t * t / IWAD;
        // 2*(t + t^3/3 + t^5/5 + t^7/7 + t^9/9 + t^11/11 + t^13/13)
        int256 series = t;
        int256 tp = t;
        for (uint256 i = 3; i <= 29; i += 2) {
            tp = tp * t2 / IWAD;
            series += tp / int256(i);
        }
        r = 2 * series + k * int256(LN2);
    }

    /**
     * @dev e^x for x in WAD. Handles negative exponents.
     *      Uses: e^x = 2^(x/ln2), computed via bit-shift + Taylor.
     *      Saturates at type(int256).max for very large x.
     */
    function exp(int256 x) internal pure returns (uint256) {
        // Guard against overflow: e^135 > 2^128 which fits uint256,
        // but e^136 overflows. Keep x < 133 WAD.
        if (x >= 133 * IWAD) return type(uint256).max / 1e10; // saturate
        if (x <= -64 * IWAD)  return 0;                       // underflow → 0

        // Decompose: x = k*ln2 + r,  |r| <= ln2/2
        int256 lnTwo = int256(LN2);
        int256 k = x / lnTwo;
        int256 rem = x - k * lnTwo;          // rem in (-ln2/2, ln2/2)

        // e^rem via Taylor: 1 + r + r²/2! + r³/3! … (11 terms, enough for WAD)
        int256 result = IWAD;
        int256 term   = IWAD;
        for (uint256 i = 1; i <= 14; i++) {
            term = term * rem / IWAD / int256(i);
            result += term;
        }

        // Multiply by 2^k
        if (k >= 0) {
            return uint256(result) << uint256(k);
        } else {
            return uint256(result) >> uint256(-k);
        }
    }
}


// ── LMSR CORE LIBRARY ────────────────────────────────────────────────
library LMSRMath {
    using FixedPointMath for uint256;
    using FixedPointMath for int256;

    uint256 internal constant WAD = 1e18;
    int256  internal constant IWAD = 1e18;

    /**
     * @dev logSumExp(a, b) = m + ln(e^(a-m) + e^(b-m))  where m=max(a,b)
     *      Prevents overflow by normalising.
     */
    function logSumExp(int256 a, int256 b) internal pure returns (int256) {
        int256 m = a > b ? a : b;
        uint256 ea = FixedPointMath.exp(a - m);
        uint256 eb = FixedPointMath.exp(b - m);
        return m + FixedPointMath.ln(ea + eb);
    }

    /**
     * @dev C(qYes, qNo, b) = b * logSumExp(qYes/b, qNo/b)
     *      All inputs WAD-scaled.
     */
    function getCost(uint256 qYes, uint256 qNo, uint256 b)
        internal pure returns (uint256)
    {
        int256 ayb = int256(qYes) * IWAD / int256(b);   // qYes/b in WAD
        int256 anb = int256(qNo)  * IWAD / int256(b);   // qNo/b  in WAD
        int256 lse = logSumExp(ayb, anb);
        return uint256(int256(b) * lse / IWAD);
    }

    /**
     * @dev P_yes = e^(qYes/b) / (e^(qYes/b) + e^(qNo/b))
     *      Returns WAD-scaled probability.
     */
    function getPrice(uint256 qYes, uint256 qNo, uint256 b, bool isYes)
        internal pure returns (uint256)
    {
        int256 m = int256(qYes) > int256(qNo) ? int256(qYes) * IWAD / int256(b)
                                               : int256(qNo)  * IWAD / int256(b);
        uint256 eY = FixedPointMath.exp(int256(qYes) * IWAD / int256(b) - m);
        uint256 eN = FixedPointMath.exp(int256(qNo)  * IWAD / int256(b) - m);
        uint256 sum = eY + eN;
        return isYes ? eY * WAD / sum : eN * WAD / sum;
    }
}


// ── MINIMAL ERC-20 INTERFACE ──────────────────────────────────────────
interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

// ── MAIN CONTRACT ─────────────────────────────────────────────────────
contract LMSRMarket {
    using LMSRMath for uint256;

    // ── Constants ────────────────────────────────────────────────────
    uint256 public constant WAD = 1e18;

    // ── Market Config (set at deploy) ────────────────────────────────
    address public immutable admin;
    IERC20  public immutable token;       // collateral token (e.g. USDC mock)
    uint256 public immutable b;           // liquidity param = initialLiability / ln(2)
    uint256 public immutable feeRate;     // WAD-scaled  e.g. 0.02e18 = 2%
    uint256 public immutable adminDeposit;// = initialLiability (WAD)
    string  public question;

    // ── Market State ─────────────────────────────────────────────────
    enum Status { ACTIVE, RESOLVED_YES, RESOLVED_NO }
    Status  public status;

    uint256 public qYes;           // outstanding YES shares (WAD)
    uint256 public qNo;            // outstanding NO  shares (WAD)
    uint256 public poolTVL;        // tokens currently in pool (WAD)
    uint256 public adminVaultFees; // fees collected (WAD)
    uint256 public totalVolume;    // cumulative trade volume (WAD)
    uint256 public txCount;

    // ── Per-User Positions ───────────────────────────────────────────
    struct Position {
        uint256 yesShares;
        uint256 noShares;
        uint256 totalSpentYes;  // cost-basis for YES (WAD)
        uint256 totalSpentNo;   // cost-basis for NO  (WAD)
    }
    mapping(address => Position) public positions;

    // ── Events ───────────────────────────────────────────────────────
    event MarketDeployed(uint256 b, uint256 feeRate, uint256 adminDeposit);
    event Trade(address indexed trader, bool isYes, bool isBuy,
                uint256 shares, uint256 cost, uint256 fee, string question);
    event MarketResolved(Status outcome, int256 adminNetPnL);
    event Payout(address indexed user, uint256 amount);

    // ── Constructor ──────────────────────────────────────────────────
    /**
     * @param _token         ERC-20 collateral (use MockToken for Remix testing)
     * @param _liabilityWAD  Max admin risk = initialLiability (WAD). e.g. 500e18
     * @param _feeRateWAD    Protocol fee,  WAD. e.g. 2e16 = 2%
     * @param _question      Market question string
     *
     * Admin must approve (liabilityWAD) tokens to this contract before deploy.
     */
    constructor(
        address _token,
        uint256 _liabilityWAD,
        uint256 _feeRateWAD,
        string memory _question
    ) {
        require(_liabilityWAD > 0,  "liability=0");
        require(_feeRateWAD < WAD,  "fee>=100%");

        admin        = msg.sender;
        token        = IERC20(_token);
        feeRate      = _feeRateWAD;
        question     = _question;
        adminDeposit = _liabilityWAD;
        status       = Status.ACTIVE;

        // b = liability / ln(2)
        uint256 ln2 = FixedPointMath.LN2;                  // 0.693..e18
        b = _liabilityWAD * WAD / ln2;

        poolTVL = _liabilityWAD;

        // Pull the admin's initial deposit
        require(
            token.transferFrom(msg.sender, address(this), _liabilityWAD),
            "deposit failed"
        );

        emit MarketDeployed(b, _feeRateWAD, _liabilityWAD);
    }


    // ── VIEWS ─────────────────────────────────────────────────────────

    /// @notice Current YES price in WAD (0 → 1e18)
    function priceYes() public view returns (uint256) {
        return LMSRMath.getPrice(qYes, qNo, b, true);
    }

    /// @notice Current NO price in WAD
    function priceNo() public view returns (uint256) {
        return LMSRMath.getPrice(qYes, qNo, b, false);
    }

    /**
     * @notice Preview cost/proceeds for a trade BEFORE execution.
     * @param isYes   true = YES side
     * @param isBuy   true = buy, false = sell
     * @param shares  number of shares in WAD
     * @return cost      total tokens user pays (buy) or receives (sell) incl. fee
     * @return fee       protocol fee portion
     * @return avgPrice  average price per share in WAD
     */
    function previewTrade(bool isYes, bool isBuy, uint256 shares)
        public view
        returns (uint256 cost, uint256 fee, uint256 avgPrice)
    {
        require(shares > 0, "shares=0");
        uint256 before = LMSRMath.getCost(qYes, qNo, b);

        uint256 nY = qYes;
        uint256 nN = qNo;
        if (isBuy)  { isYes ? nY += shares : nN += shares; }
        else        { isYes ? nY -= shares : nN -= shares; }

        uint256 after_ = LMSRMath.getCost(nY, nN, b);
        uint256 rawValue = isBuy ? after_ - before : before - after_;

        fee      = rawValue * feeRate / WAD;
        cost     = isBuy ? rawValue + fee : rawValue - fee;
        avgPrice = rawValue * WAD / shares;
    }

    /// @notice Live worst-case admin net PnL (before resolution)
    function liveAdminPnL() external view returns (int256) {
        uint256 worst = qYes > qNo ? qYes : qNo;
        int256 net = int256(poolTVL) - int256(worst)
                   - int256(adminDeposit) + int256(adminVaultFees);
        return net;
    }

    /// @notice Estimated sell proceeds for a position (mark-to-market)
    function estimateSellValue(bool isYes, uint256 shares)
        external view returns (uint256)
    {
        if (shares == 0) return 0;
        uint256 nY = isYes ? qYes - shares : qYes;
        uint256 nN = isYes ? qNo : qNo - shares;
        return LMSRMath.getCost(qYes, qNo, b) - LMSRMath.getCost(nY, nN, b);
    }


    // ── TRADE ─────────────────────────────────────────────────────────

    /**
     * @notice Buy YES or NO shares.
     * @param isYes   true = buy YES, false = buy NO
     * @param shares  amount of shares to buy (WAD)
     * @param maxCost maximum tokens caller is willing to spend (slippage guard)
     */
    function buy(bool isYes, uint256 shares, uint256 maxCost)
        external
        activeOnly
    {
        (uint256 cost, uint256 fee,) = previewTrade(isYes, true, shares);
        require(cost <= maxCost, "slippage: cost > maxCost");

        // Pull payment
        require(token.transferFrom(msg.sender, address(this), cost), "payment failed");

        // Update pool
        uint256 rawValue = cost - fee;
        poolTVL        += rawValue;
        adminVaultFees += fee;
        totalVolume    += rawValue;
        txCount++;

        if (isYes) {
            qYes += shares;
            positions[msg.sender].yesShares    += shares;
            positions[msg.sender].totalSpentYes += cost;
        } else {
            qNo += shares;
            positions[msg.sender].noShares    += shares;
            positions[msg.sender].totalSpentNo += cost;
        }

        emit Trade(msg.sender, isYes, true, shares, cost, fee, question);
    }

    /**
     * @notice Sell YES or NO shares back to the AMM.
     * @param isYes    true = sell YES, false = sell NO
     * @param shares   amount of shares to sell (WAD)
     * @param minPayout minimum tokens caller will accept (slippage guard)
     */
    function sell(bool isYes, uint256 shares, uint256 minPayout)
        external
        activeOnly
    {
        Position storage pos = positions[msg.sender];
        uint256 held = isYes ? pos.yesShares : pos.noShares;
        require(held >= shares, "insufficient shares");

        (uint256 payout, uint256 fee,) = previewTrade(isYes, false, shares);
        require(payout >= minPayout, "slippage: payout < minPayout");

        // Update pool
        uint256 rawValue = payout + fee;   // raw = payout before fee deduction
        poolTVL        -= rawValue;        // raw leaves the pool
        adminVaultFees += fee;             // fee stays
        totalVolume    += rawValue;
        txCount++;

        if (isYes) {
            qYes -= shares;
            // Reduce cost basis proportionally
            uint256 avgCost = pos.totalSpentYes * WAD / pos.yesShares;
            pos.yesShares    -= shares;
            pos.totalSpentYes -= avgCost * shares / WAD;
        } else {
            qNo -= shares;
            uint256 avgCost = pos.totalSpentNo * WAD / pos.noShares;
            pos.noShares    -= shares;
            pos.totalSpentNo -= avgCost * shares / WAD;
        }

        require(token.transfer(msg.sender, payout), "payout failed");
        emit Trade(msg.sender, isYes, false, shares, payout, fee, question);
    }


    // ── RESOLUTION ────────────────────────────────────────────────────

    /**
     * @notice Admin resolves the market.
     *         All winning shares become redeemable 1:1.
     * @param resolveYes  true = YES wins, false = NO wins
     */
    function resolveMarket(bool resolveYes) external onlyAdmin activeOnly {
        status = resolveYes ? Status.RESOLVED_YES : Status.RESOLVED_NO;

        uint256 winningShares = resolveYes ? qYes : qNo;
        int256 netAdmin = int256(poolTVL) - int256(winningShares)
                        - int256(adminDeposit) + int256(adminVaultFees);

        emit MarketResolved(status, netAdmin);
    }

    /**
     * @notice Winners call this to redeem their shares 1:1 for tokens.
     *         1 winning share = 1 WAD token.
     */
    function redeem() external resolvedOnly {
        Position storage pos = positions[msg.sender];

        uint256 winShares;
        if (status == Status.RESOLVED_YES) {
            winShares = pos.yesShares;
            pos.yesShares = 0;
        } else {
            winShares = pos.noShares;
            pos.noShares = 0;
        }

        require(winShares > 0, "no winning shares");
        require(token.transfer(msg.sender, winShares), "redeem failed");
        emit Payout(msg.sender, winShares);
    }

    /**
     * @notice Admin withdraws remaining pool balance + fees after resolution.
     *         Called once all users have redeemed.
     */
    function adminWithdraw() external onlyAdmin resolvedOnly {
        uint256 bal = token.balanceOf(address(this));
        require(bal > 0, "nothing to withdraw");
        require(token.transfer(admin, bal), "withdraw failed");
    }

    // ── MODIFIERS ─────────────────────────────────────────────────────
    modifier activeOnly()   { require(status == Status.ACTIVE, "market not active"); _; }
    modifier resolvedOnly() { require(status != Status.ACTIVE, "market still active"); _; }
    modifier onlyAdmin()    { require(msg.sender == admin, "not admin"); _; }
}



// ══════════════════════════════════════════════════════════════════════
//  MOCK TOKEN — only for Remix testing (not for production)
// ══════════════════════════════════════════════════════════════════════
contract MockToken {
    string  public name     = "Mock USDC";
    string  public symbol   = "mUSDC";
    uint8   public decimals = 18;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    /// @notice Mint tokens to yourself for testing
    function mint(uint256 amount) external {
        balanceOf[msg.sender] += amount;
        totalSupply           += amount;
        emit Transfer(address(0), msg.sender, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to]         += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from]             >= amount, "balance");
        require(allowance[from][msg.sender] >= amount, "allowance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from]             -= amount;
        balanceOf[to]               += amount;
        emit Transfer(from, to, amount);
        return true;
    }
}
