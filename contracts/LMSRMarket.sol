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

// ── LMSR CORE LIBRARY ────────────────────────────────────────────────
library LMSRMath {
    int256 internal constant IWAD = 1e18;

    function logSumExp(int256 a, int256 b) internal pure returns (int256) {
        int256 m  = a > b ? a : b;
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
        uint256 WAD = 1e18;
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
    uint256 public constant WAD = 1e18;

    address public immutable admin;
    IERC20  public immutable token;
    uint256 public immutable b;
    uint256 public immutable feeRate;
    uint256 public immutable adminDeposit;
    string  public question;

    enum Status { ACTIVE, RESOLVED_YES, RESOLVED_NO }
    Status  public status;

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

    event MarketDeployed(uint256 b, uint256 feeRate, uint256 adminDeposit);
    event Trade(address indexed trader, bool isYes, bool isBuy,
                uint256 shares, uint256 cost, uint256 fee, string question);
    event MarketResolved(Status outcome, int256 adminNetPnL);
    event Payout(address indexed user, uint256 amount);

    /**
     * @param _token        ERC-20 collateral
     * @param _liabilityWAD Max admin risk (WAD)
     * @param _feeRateWAD   Protocol fee (WAD)
     * @param _question     Market question
     * @param _admin        Address that can resolve / withdraw
     *                      (pass msg.sender when deploying standalone,
     *                       or factory passes the real admin address)
     *
     * Caller (or factory) must have approved _liabilityWAD tokens to THIS
     * contract address before calling the constructor.
     */
    constructor(
        address _token,
        uint256 _liabilityWAD,
        uint256 _feeRateWAD,
        string memory _question,
        address _admin
    ) {
        require(_liabilityWAD > 0, "liability=0");
        require(_feeRateWAD < WAD,  "fee>=100%");
        require(_admin != address(0), "admin=0");

        admin        = _admin;
        token        = IERC20(_token);
        feeRate      = _feeRateWAD;
        question     = _question;
        adminDeposit = _liabilityWAD;
        status       = Status.ACTIVE;

        uint256 ln2 = FixedPointMath.LN2;
        b       = _liabilityWAD * WAD / ln2;
        poolTVL = _liabilityWAD;

        // msg.sender is either the EOA admin (standalone) or the factory
        require(
            token.transferFrom(msg.sender, address(this), _liabilityWAD),
            "deposit failed"
        );

        emit MarketDeployed(b, _feeRateWAD, _liabilityWAD);
    }

    // ── Views ─────────────────────────────────────────────────────────

    function priceYes() public view returns (uint256) {
        return LMSRMath.getPrice(qYes, qNo, b, true);
    }

    function priceNo() public view returns (uint256) {
        return LMSRMath.getPrice(qYes, qNo, b, false);
    }

    function previewTrade(bool isYes, bool isBuy, uint256 shares)
        public view
        returns (uint256 cost, uint256 fee, uint256 avgPrice)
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

    // ── Trade ──────────────────────────────────────────────────────────

    function buy(bool isYes, uint256 shares, uint256 maxCost)
        external activeOnly
    {
        (uint256 cost, uint256 fee,) = previewTrade(isYes, true, shares);
        require(cost <= maxCost, "slippage: cost > maxCost");
        require(token.transferFrom(msg.sender, address(this), cost), "payment failed");

        uint256 raw = cost - fee;
        poolTVL        += raw;
        adminVaultFees += fee;
        totalVolume    += raw;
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
        emit Trade(msg.sender, isYes, true, shares, cost, fee, question);
    }

    function sell(bool isYes, uint256 shares, uint256 minPayout)
        external activeOnly
    {
        Position storage pos = positions[msg.sender];
        require((isYes ? pos.yesShares : pos.noShares) >= shares, "insufficient shares");

        (uint256 payout, uint256 fee,) = previewTrade(isYes, false, shares);
        require(payout >= minPayout, "slippage: payout < minPayout");

        uint256 raw = payout + fee;
        poolTVL        -= raw;
        adminVaultFees += fee;
        totalVolume    += raw;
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
        emit Trade(msg.sender, isYes, false, shares, payout, fee, question);
    }

    // ── Resolution ────────────────────────────────────────────────────

    function resolveMarket(bool resolveYes) external onlyAdmin activeOnly {
        status = resolveYes ? Status.RESOLVED_YES : Status.RESOLVED_NO;
        uint256 winning = resolveYes ? qYes : qNo;
        int256 net = int256(poolTVL) - int256(winning)
                   - int256(adminDeposit) + int256(adminVaultFees);
        emit MarketResolved(status, net);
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

    function adminWithdraw() external onlyAdmin resolvedOnly {
        uint256 bal = token.balanceOf(address(this));
        require(bal > 0, "nothing to withdraw");
        require(token.transfer(admin, bal), "withdraw failed");
    }

    modifier activeOnly()   { require(status == Status.ACTIVE,  "market not active");  _; }
    modifier resolvedOnly() { require(status != Status.ACTIVE,  "market still active"); _; }
    modifier onlyAdmin()    { require(msg.sender == admin,       "not admin");           _; }
}

// ══════════════════════════════════════════════════════════════════════
//  MOCK TOKEN
// ══════════════════════════════════════════════════════════════════════
contract MockToken {
    string  public name        = "Mock USDC";
    string  public symbol      = "mUSDC";
    uint8   public decimals    = 18;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    /// @notice Anyone can mint to themselves (test helper)
    function mint(uint256 amount) external {
        balanceOf[msg.sender] += amount;
        totalSupply           += amount;
        emit Transfer(address(0), msg.sender, amount);
    }

    /// @notice Privileged mint to any address (called by factory)
    function mintTo(address to, uint256 amount) external {
        balanceOf[to]   += amount;
        totalSupply     += amount;
        emit Transfer(address(0), to, amount);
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
