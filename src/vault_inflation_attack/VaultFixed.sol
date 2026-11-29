// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../common/IERC20.sol";

/// @title VaultFixed —— 修复「首次存款人通胀攻击」的份额金库
/// @notice 与 Vault.sol 保持完全相同的 deposit / withdraw 语义，但份额换算引入
///         「虚拟份额 + 虚拟资产」偏移（virtual shares / virtual assets），
///         使攻击者无法通过捐赠抬高单价、把后来者的份额向下取整成 0。
/// @dev 漏洞回顾：Vault 用 s = a * T / B 计算份额。攻击者在 T 极小时（T = 1 wei）
///      直接向金库转账注水，把 B 拉大，随后任何人的 a * T / B 都会被取整为 0；
///      攻击者凭 1 wei 份额即可取走全部资产。
///
///      修复原理：让除法的分子分母都不再可能为「极小值」。
///      分母使用 B + 1（保证不为 0），分子使用 T + VIRTUAL_SHARES，
///      相当于初始时就存在 VIRTUAL_SHARES 份「幽灵份额」与 1 wei「幽灵资产」，
///      捐赠被稀释到无法把真实份额压成 0，攻击者的收益也远小于捐赠成本。
contract VaultFixed {
    /// @notice 虚拟份额偏移量：初始即存在这么多「幽灵份额」，稀释捐赠的影响
    uint256 public constant VIRTUAL_SHARES = 1e3;

    IERC20 public immutable token;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;

    constructor(address _token) {
        token = IERC20(_token);
    }

    function _mint(address _to, uint256 _shares) private {
        totalSupply += _shares;
        balanceOf[_to] += _shares;
    }

    function _burn(address _from, uint256 _shares) private {
        totalSupply -= _shares;
        balanceOf[_from] -= _shares;
    }

    /// @notice 存入 `_amount` 个代币，换取份额
    /// @dev 首笔存款仍按 1:1 铸造（保证可用性）；
    ///      之后 shares = amount * (T + VIRTUAL_SHARES) / (B + 1)，
    ///      并强制 shares > 0，避免「存了钱却拿到 0 份额」的资产被吞情况。
    function deposit(uint256 _amount) external {
        uint256 shares;
        if (totalSupply == 0) {
            shares = _amount;
        } else {
            shares =
                (_amount * (totalSupply + VIRTUAL_SHARES)) /
                (token.balanceOf(address(this)) + 1);
        }

        // 修复点 1：份额为 0 直接回滚，用户不会白送资产
        require(shares > 0, "shares=0");

        _mint(msg.sender, shares);
        token.transferFrom(msg.sender, address(this), _amount);
    }

    /// @notice 销毁 `_shares` 份份额，取回对应资产
    /// @dev amount = shares * (B + 1) / (T + VIRTUAL_SHARES)
    ///      与 deposit 使用同一套虚拟偏移，保证两者互为逆运算。
    function withdraw(uint256 _shares) external {
        // 修复点 2：份额必须为正且不超过调用者余额
        require(_shares > 0 && _shares <= balanceOf[msg.sender], "bad shares");

        uint256 amount =
            (_shares * (token.balanceOf(address(this)) + 1)) /
            (totalSupply + VIRTUAL_SHARES);

        _burn(msg.sender, _shares);
        token.transfer(msg.sender, amount);
    }
}
