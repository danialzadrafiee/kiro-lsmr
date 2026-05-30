// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title MockToken
 * @notice A full-featured ERC-20 token with configurable name/symbol/decimals.
 *         Includes mint (open, for testnet) and owner-only controls.
 *
 * Standard ERC-20 features:
 *   - transfer, transferFrom, approve, allowance, balanceOf, totalSupply
 *   - increaseAllowance / decreaseAllowance (safe approval helpers)
 *   - Unlimited approval support (type(uint256).max)
 *
 * Extra features:
 *   - mint()       — anyone can mint to themselves (testnet helper)
 *   - mintTo()     — mint to any address (called by factory)
 *   - burn()       — burn your own tokens
 *   - owner        — set at deploy, can transfer ownership
 *   - setMintOpen  — owner can lock public minting
 */
contract MockToken {

    // ── Metadata ──────────────────────────────────────────────────────
    string  public name;
    string  public symbol;
    uint8   public decimals;
    uint256 public totalSupply;

    // ── State ─────────────────────────────────────────────────────────
    address public owner;
    bool    public mintOpen = true; // owner can close public minting

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    // ── Events ────────────────────────────────────────────────────────
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event MintOpenChanged(bool open);

    // ── Constructor ───────────────────────────────────────────────────
    /**
     * @param _name     Token name  (e.g. "TUSDCE")
     * @param _symbol   Token symbol (e.g. "TUSDCE")
     * @param _decimals Decimal places (18 for WAD-compatible math)
     * @param _owner    Address that gets owner privileges
     */
    constructor(
        string memory _name,
        string memory _symbol,
        uint8  _decimals,
        address _owner
    ) {
        require(_owner != address(0), "owner=0");
        require(bytes(_name).length > 0,   "empty name");
        require(bytes(_symbol).length > 0, "empty symbol");
        name     = _name;
        symbol   = _symbol;
        decimals = _decimals;
        owner    = _owner;
    }

    // ── Owner Controls ────────────────────────────────────────────────

    /// @notice Transfer ownership to a new address
    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "owner=0");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    /// @notice Open or close public minting
    function setMintOpen(bool open) external onlyOwner {
        mintOpen = open;
        emit MintOpenChanged(open);
    }

    // ── Mint / Burn ───────────────────────────────────────────────────

    /// @notice Mint tokens to yourself. Open when mintOpen=true.
    function mint(uint256 amount) external {
        require(mintOpen, "minting closed");
        _mint(msg.sender, amount);
    }

    /// @notice Mint tokens to any address. Always callable by owner.
    function mintTo(address to, uint256 amount) external {
        require(mintOpen || msg.sender == owner, "minting closed");
        _mint(to, amount);
    }

    /// @notice Burn tokens from your own balance
    function burn(uint256 amount) external {
        require(balanceOf[msg.sender] >= amount, "insufficient balance");
        balanceOf[msg.sender] -= amount;
        totalSupply            -= amount;
        emit Transfer(msg.sender, address(0), amount);
    }

    // ── ERC-20 Core ───────────────────────────────────────────────────

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        _spendAllowance(from, msg.sender, amount);
        _transfer(from, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _approve(msg.sender, spender, amount);
        return true;
    }

    /// @notice Safely increase allowance (avoids race condition)
    function increaseAllowance(address spender, uint256 addedValue) external returns (bool) {
        _approve(msg.sender, spender, allowance[msg.sender][spender] + addedValue);
        return true;
    }

    /// @notice Safely decrease allowance
    function decreaseAllowance(address spender, uint256 subtractedValue) external returns (bool) {
        uint256 current = allowance[msg.sender][spender];
        require(current >= subtractedValue, "allowance below zero");
        _approve(msg.sender, spender, current - subtractedValue);
        return true;
    }

    // ── Internal ──────────────────────────────────────────────────────

    function _mint(address to, uint256 amount) internal {
        require(to != address(0), "mint to zero");
        balanceOf[to] += amount;
        totalSupply   += amount;
        emit Transfer(address(0), to, amount);
    }

    function _transfer(address from, address to, uint256 amount) internal {
        require(to != address(0),               "transfer to zero");
        require(balanceOf[from] >= amount,      "insufficient balance");
        balanceOf[from] -= amount;
        balanceOf[to]   += amount;
        emit Transfer(from, to, amount);
    }

    function _approve(address _owner, address spender, uint256 amount) internal {
        require(spender != address(0), "approve to zero");
        allowance[_owner][spender] = amount;
        emit Approval(_owner, spender, amount);
    }

    function _spendAllowance(address _owner, address spender, uint256 amount) internal {
        uint256 current = allowance[_owner][spender];
        if (current != type(uint256).max) {
            require(current >= amount, "insufficient allowance");
            allowance[_owner][spender] = current - amount;
        }
        // unlimited approval (type(uint256).max) is never decremented
    }

    modifier onlyOwner() {
        require(msg.sender == owner, "not owner");
        _;
    }
}
