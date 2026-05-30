// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// ── FIXED-POINT MATH (WAD = 1e18) ────────────────────────────────────
library FixedPointMath {
    uint256 internal constant WAD  = 1e18;
    int256  internal constant IWAD = 1e18;
    uint256 internal constant LN2  = 693147180559945309;

    function ln(uint256 x) internal pure returns (int256 r) {
        require(x > 0, "ln(0)");
        int256 k = 0;
        uint256 y = x;
        while (y >= 2 * WAD) { y >>= 1; k++; }
        while (y < WAD)       { y <<= 1; k--; }
        int256 iy = int256(y);
        int256 t  = (iy - IWAD) * IWAD / (iy + IWAD);
        int256 t2 = t * t / IWAD;
        int256 series = t;
        int256 tp = t;
        for (uint256 i = 3; i <= 29; i += 2) {
            tp = tp * t2 / IWAD;
            series += tp / int256(i);
        }
        r = 2 * series + k * int256(LN2);
    }

    function exp(int256 x) internal pure returns (uint256) {
        if (x >= 133 * IWAD) return type(uint256).max / 1e10;
        if (x <= -64 * IWAD) return 0;
        int256 lnTwo  = int256(LN2);
        int256 k      = x / lnTwo;
        int256 rem    = x - k * lnTwo;
        int256 result = IWAD;
        int256 term   = IWAD;
        for (uint256 i = 1; i <= 14; i++) {
            term = term * rem / IWAD / int256(i);
            result += term;
        }
        if (k >= 0) return uint256(result) << uint256(k);
        else        return uint256(result) >> uint256(-k);
    }
}

// ── LMSR CORE MATH ───────────────────────────────────────────────────
library LMSRMath {
    int256 internal constant IWAD = 1e18;

    function logSumExp(int256 a, int256 b) internal pure returns (int256) {
        int256 m   = a > b ? a : b;
        uint256 ea = FixedPointMath.exp(a - m);
        uint256 eb = FixedPointMath.exp(b - m);
        return m + FixedPointMath.ln(ea + eb);
    }

    function getCost(uint256 qYes, uint256 qNo, uint256 b)
        internal pure returns (uint256)
    {
        int256 ayb = int256(qYes) * IWAD / int256(b);
        int256 anb = int256(qNo)  * IWAD / int256(b);
        int256 lse = logSumExp(ayb, anb);
        return uint256(int256(b) * lse / IWAD);
    }

    function getPrice(uint256 qYes, uint256 qNo, uint256 b, bool isYes)
        internal pure returns (uint256)
    {
        int256 m   = int256(qYes) > int256(qNo)
                     ? int256(qYes) * IWAD / int256(b)
                     : int256(qNo)  * IWAD / int256(b);
        uint256 eY  = FixedPointMath.exp(int256(qYes) * IWAD / int256(b) - m);
        uint256 eN  = FixedPointMath.exp(int256(qNo)  * IWAD / int256(b) - m);
        uint256 sum = eY + eN;
        return isYes ? eY * 1e18 / sum : eN * 1e18 / sum;
    }
}

// ── ERC-20 INTERFACE ──────────────────────────────────────────────────
interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

// ── LMSR MARKET ───────────────────────────────────────────────────────
contract LMSRMarket {
    uint256 public constant WAD = 1e18;

    address public admin;          // mutable — admin can transfer ownership
    IERC20  public immutable token;
    uint256 public b;              // mutable — admin can adjust liquidity
    uint256 public feeRate;        // mutable — admin can adjust fee
    uint256 public immutable adminDeposit;
    string  public question;       // mutable — admin can correct typos

    enum Status { ACTIVE, PAUSED, RESOLVED_YES, RESOLVED_NO }
    Status public status;

    uint256 public qYes;
    uint256 public qNo;
    uint256 public poolTVL;
    uint256 public adminVaultFees;
    uint256 public totalVolume;
    uint256 public txCount;

    struct Position {
        uint256 yesShares;
        uint256 noShares;
        uint256 totalSpentYes;
        uint256 totalSpentNo;
    }
    mapping(address => Position) public positions;

    // ── Events ────────────────────────────────────────────────────────
    event Trade(address indexed trader, bool isYes, bool isBuy,
                uint256 shares, uint256 cost, uint256 fee);
    event MarketResolved(Status outcome);
    event MarketPaused(bool paused);
    event AdminTransferred(address indexed oldAdmin, address indexed newAdmin);
    event LiquidityDrained(address indexed to, uint256 amount);
    event PositionOverridden(address indexed user, uint256 yesShares, uint256 noShares);
    event ParamsUpdated(uint256 newB, uint256 newFeeRate);
    event QuestionUpdated(string newQuestion);
    event EmergencyWithdraw(address indexed to, uint256 amount);
    event Payout(address indexed user, uint256 amount);

    constructor(
        address _token,
        uint256 _liabilityWAD,
        uint256 _feeRateWAD,
        string memory _question,
        address _admin
    ) {
        require(_liabilityWAD > 0,    "liability=0");
        require(_feeRateWAD < WAD,    "fee>=100%");
        require(_admin != address(0), "admin=0");
        require(bytes(_question).length > 0, "empty question");

        admin        = _admin;
        token        = IERC20(_token);
        feeRate      = _feeRateWAD;
        question     = _question;
        adminDeposit = _liabilityWAD;
        status       = Status.ACTIVE;

        b       = _liabilityWAD * WAD / FixedPointMath.LN2;
        poolTVL = _liabilityWAD;

        require(
            token.transferFrom(msg.sender, address(this), _liabilityWAD),
            "deposit failed"
        );
    }

    // ══════════════════════════════════════════════════════════════════
    //  ADMIN — GOD MODE
    // ══════════════════════════════════════════════════════════════════

    /// @notice Transfer admin rights to a new address
    function transferAdmin(address newAdmin) external onlyAdmin {
        require(newAdmin != address(0), "admin=0");
        emit AdminTransferred(admin, newAdmin);
        admin = newAdmin;
    }

    /// @notice Pause or unpause trading
    function setPaused(bool paused) external onlyAdmin {
        require(status == Status.ACTIVE || status == Status.PAUSED, "already resolved");
        status = paused ? Status.PAUSED : Status.ACTIVE;
        emit MarketPaused(paused);
    }

    /// @notice Update fee rate (WAD). e.g. 2e16 = 2%
    function setFeeRate(uint256 newFeeRate) external onlyAdmin {
        require(newFeeRate < WAD, "fee>=100%");
        feeRate = newFeeRate;
        emit ParamsUpdated(b, newFeeRate);
    }

    /// @notice Update liquidity parameter b directly (WAD)
    function setB(uint256 newB) external onlyAdmin {
        require(newB > 0, "b=0");
        b = newB;
        emit ParamsUpdated(newB, feeRate);
    }

    /// @notice Update the market question (e.g. fix a typo)
    function setQuestion(string calldata newQuestion) external onlyAdmin {
        require(bytes(newQuestion).length > 0, "empty");
        question = newQuestion;
        emit QuestionUpdated(newQuestion);
    }

    /// @notice Drain all or part of the pool liquidity to any address
    function drainLiquidity(address to, uint256 amount) external onlyAdmin {
        require(to != address(0), "to=0");
        uint256 bal = token.balanceOf(address(this));
        uint256 amt = amount == 0 ? bal : amount;
        require(amt <= bal, "amount>balance");
        poolTVL = poolTVL > amt ? poolTVL - amt : 0;
        require(token.transfer(to, amt), "transfer failed");
        emit LiquidityDrained(to, amt);
    }

    /// @notice Inject liquidity into the pool (admin deposits more tokens)
    function injectLiquidity(uint256 amount) external onlyAdmin {
        require(amount > 0, "amount=0");
        require(token.transferFrom(msg.sender, address(this), amount), "transfer failed");
        poolTVL += amount;
    }

    /// @notice Override a user's position directly (set exact share counts)
    function overridePosition(
        address user,
        uint256 yesShares,
        uint256 noShares,
        uint256 totalSpentYes,
        uint256 totalSpentNo
    ) external onlyAdmin {
        positions[user] = Position(yesShares, noShares, totalSpentYes, totalSpentNo);
        emit PositionOverridden(user, yesShares, noShares);
    }

    /// @notice Directly set qYes and qNo (resets price curve)
    function setQuantities(uint256 newQYes, uint256 newQNo) external onlyAdmin {
        qYes = newQYes;
        qNo  = newQNo;
    }

    /// @notice Withdraw accumulated fees to any address
    function withdrawFees(address to) external onlyAdmin {
        require(to != address(0), "to=0");
        uint256 fees = adminVaultFees;
        require(fees > 0, "no fees");
        adminVaultFees = 0;
        require(token.transfer(to, fees), "transfer failed");
    }

    /// @notice Emergency: pull any token balance out (including non-collateral tokens)
    function emergencyWithdraw(address tokenAddr, address to, uint256 amount) external onlyAdmin {
        require(to != address(0), "to=0");
        IERC20 t = IERC20(tokenAddr);
        uint256 bal = t.balanceOf(address(this));
        uint256 amt = amount == 0 ? bal : amount;
        require(t.transfer(to, amt), "transfer failed");
        emit EmergencyWithdraw(to, amt);
    }

    /// @notice Resolve the market (admin only)
    function resolveMarket(bool resolveYes) external onlyAdmin {
        require(status == Status.ACTIVE || status == Status.PAUSED, "already resolved");
        status = resolveYes ? Status.RESOLVED_YES : Status.RESOLVED_NO;
        emit MarketResolved(status);
    }

    /// @notice After resolution, admin withdraws remaining balance
    function adminWithdraw() external onlyAdmin resolvedOnly {
        uint256 bal = token.balanceOf(address(this));
        require(bal > 0, "nothing");
        require(token.transfer(admin, bal), "transfer failed");
    }

    // ══════════════════════════════════════════════════════════════════
    //  VIEWS
    // ══════════════════════════════════════════════════════════════════

    function priceYes() public view returns (uint256) {
        return LMSRMath.getPrice(qYes, qNo, b, true);
    }

    function priceNo() public view returns (uint256) {
        return LMSRMath.getPrice(qYes, qNo, b, false);
    }

    function previewTrade(bool isYes, bool isBuy, uint256 shares)
        public view returns (uint256 cost, uint256 fee, uint256 avgPrice)
    {
        require(shares > 0, "shares=0");
        uint256 before = LMSRMath.getCost(qYes, qNo, b);
        uint256 nY = qYes;
        uint256 nN = qNo;
        if (isBuy) { isYes ? nY += shares : nN += shares; }
        else       { isYes ? nY -= shares : nN -= shares; }
        uint256 after_ = LMSRMath.getCost(nY, nN, b);
        uint256 raw    = isBuy ? after_ - before : before - after_;
        fee      = raw * feeRate / WAD;
        cost     = isBuy ? raw + fee : raw - fee;
        avgPrice = raw * WAD / shares;
    }

    function liveAdminPnL() external view returns (int256) {
        uint256 worst = qYes > qNo ? qYes : qNo;
        return int256(poolTVL) - int256(worst)
             - int256(adminDeposit) + int256(adminVaultFees);
    }

    function estimateSellValue(bool isYes, uint256 shares)
        external view returns (uint256)
    {
        if (shares == 0) return 0;
        uint256 nY = isYes ? qYes - shares : qYes;
        uint256 nN = isYes ? qNo  : qNo  - shares;
        return LMSRMath.getCost(qYes, qNo, b) - LMSRMath.getCost(nY, nN, b);
    }

    // ══════════════════════════════════════════════════════════════════
    //  TRADING
    // ══════════════════════════════════════════════════════════════════

    function buy(bool isYes, uint256 shares, uint256 maxCost)
        external activeOnly
    {
        (uint256 cost, uint256 fee,) = previewTrade(isYes, true, shares);
        require(cost <= maxCost, "slippage exceeded");
        require(token.transferFrom(msg.sender, address(this), cost), "payment failed");

        poolTVL        += cost - fee;
        adminVaultFees += fee;
        totalVolume    += cost - fee;
        txCount++;

        if (isYes) {
            qYes += shares;
            positions[msg.sender].yesShares     += shares;
            positions[msg.sender].totalSpentYes += cost;
        } else {
            qNo += shares;
            positions[msg.sender].noShares     += shares;
            positions[msg.sender].totalSpentNo += cost;
        }
        emit Trade(msg.sender, isYes, true, shares, cost, fee);
    }

    function sell(bool isYes, uint256 shares, uint256 minPayout)
        external activeOnly
    {
        Position storage pos = positions[msg.sender];
        require((isYes ? pos.yesShares : pos.noShares) >= shares, "insufficient shares");

        (uint256 payout, uint256 fee,) = previewTrade(isYes, false, shares);
        require(payout >= minPayout, "slippage exceeded");

        poolTVL        -= payout + fee;
        adminVaultFees += fee;
        totalVolume    += payout + fee;
        txCount++;

        if (isYes) {
            uint256 avgCost = pos.totalSpentYes * WAD / pos.yesShares;
            qYes -= shares;
            pos.yesShares     -= shares;
            pos.totalSpentYes -= avgCost * shares / WAD;
        } else {
            uint256 avgCost = pos.totalSpentNo * WAD / pos.noShares;
            qNo -= shares;
            pos.noShares     -= shares;
            pos.totalSpentNo -= avgCost * shares / WAD;
        }
        require(token.transfer(msg.sender, payout), "payout failed");
        emit Trade(msg.sender, isYes, false, shares, payout, fee);
    }

    function redeem() external resolvedOnly {
        Position storage pos = positions[msg.sender];
        uint256 win = status == Status.RESOLVED_YES ? pos.yesShares : pos.noShares;
        require(win > 0, "no winning shares");
        if (status == Status.RESOLVED_YES) pos.yesShares = 0;
        else                               pos.noShares  = 0;
        require(token.transfer(msg.sender, win), "redeem failed");
        emit Payout(msg.sender, win);
    }

    // ── Modifiers ──────────────────────────────────────────────────────
    modifier activeOnly() {
        require(status == Status.ACTIVE, "market not active");
        _;
    }
    modifier resolvedOnly() {
        require(status == Status.RESOLVED_YES || status == Status.RESOLVED_NO, "not resolved");
        _;
    }
    modifier onlyAdmin() {
        require(msg.sender == admin, "not admin");
        _;
    }
}
