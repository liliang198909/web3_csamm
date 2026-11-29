// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import "forge-std/console.sol";

import "../../src/common/ERC20.sol";
import "../../src/vault_inflation_attack/VaultFixed.sol";

/// @title VaultFixedTest —— 验证 VaultFixed 已修复首次存款人通胀攻击
/// @notice 1) 重放与 VaultAttack.t.sol 完全相同的攻击，断言攻击失败；
///         2) 补充「正常存款公平性」测试，确认修复没有破坏正常使用。
contract VaultFixedTest is Test {
    ERC20 token;
    VaultFixed vault;

    address user0;
    address user1;

    function setUp() public {
        token = new ERC20("MyToken", "MK", 18);
        vault = new VaultFixed(address(token));

        user0 = address(1);
        user1 = address(2);

        token.mint(user0, 200 ether);
        token.mint(user1, 200 ether);

        vm.prank(user0);
        token.approve(address(vault), type(uint256).max);
        vm.prank(user1);
        token.approve(address(vault), type(uint256).max);
    }

    /// @notice 重放「首存 1 wei + 捐赠注水 + 受害者存款」攻击
    /// @dev 修复后份额公式为 shares = amount * (T + VIRTUAL_SHARES) / (B + 1)：
    ///      T = 1、B = 100e18+1 时，受害者份额约等于 1000 而不是 0，
    ///      捐赠无法再把份额压到 0；攻击者取出时也拿不回捐赠的 100e18。
    function testAttackFailsOnFixedVault() public {
        // ---------- 步骤 1：攻击者存入 1 wei ----------
        vm.prank(user0);
        vault.deposit(1);
        console.log("[1] user0 deposit 1 wei");
        console.log("    totalSupply:", vault.totalSupply());

        // ---------- 步骤 2：攻击者捐赠 100e18 注水 ----------
        vm.prank(user0);
        token.transfer(address(vault), 100 ether);
        console.log("[2] user0 donates 100e18");
        console.log("    vault token balance:", token.balanceOf(address(vault)));

        // ---------- 步骤 3：受害者存入 100e18 ----------
        vm.prank(user1);
        vault.deposit(100 ether);
        console.log("[3] user1 deposits 100e18");
        console.log("    user1 shares:", vault.balanceOf(user1));
        console.log("    totalSupply:", vault.totalSupply());

        // 修复生效：受害者拿到了正数份额，攻击失败
        assertGt(vault.balanceOf(user1), 0, "victim must receive shares");
        assertEq(
            vault.totalSupply(),
            1 + vault.balanceOf(user1),
            "totalSupply = attacker + victim shares"
        );

        // ---------- 步骤 4：攻击者赎回 1 wei 份额 ----------
        uint256 balanceBefore = token.balanceOf(user0);
        vm.prank(user0);
        vault.withdraw(1);
        uint256 received = token.balanceOf(user0) - balanceBefore;
        console.log("[4] user0 withdraw 1 wei share, received:", received);
        console.log("    user0 token balance:", token.balanceOf(user0));

        // 攻击者不仅没赚到钱，反而因为捐赠而亏损
        assertLt(received, 100 ether, "attacker cannot recover donation");
        assertLt(token.balanceOf(user0), 200 ether, "attacker loses money");

        // 受害者随时可以取回接近本金的资产（这里只是确认资金仍被锁定在其份额里）
        assertGe(
            vault.balanceOf(user1) *
                (token.balanceOf(address(vault)) + 1) /
                (vault.totalSupply() + vault.VIRTUAL_SHARES()),
            99 ether,
            "victim's redeemable value ~= 100e18"
        );
    }

    /// @notice 正常存款公平性：无攻击时，两人各存 100e18 应当得到几乎相同的份额，
    ///         并且各自赎回时都能拿回约 100e18（虚拟偏移只带来 wei 级取整误差）。
    function testFairDepositWithoutAttack() public {
        // 两人各存 100e18
        vm.prank(user0);
        vault.deposit(100 ether);
        vm.prank(user1);
        vault.deposit(100 ether);

        uint256 shares0 = vault.balanceOf(user0);
        uint256 shares1 = vault.balanceOf(user1);
        console.log("user0 shares:", shares0);
        console.log("user1 shares:", shares1);

        // 份额相等（允许 virtual offset 带来的 <= 1e4 wei 取整差）
        assertApproxEqAbs(shares0, shares1, 1e4, "fair shares");

        // user0 全部赎回，应拿回约 100e18
        uint256 before0 = token.balanceOf(user0);
        vm.prank(user0);
        vault.withdraw(shares0);
        uint256 received0 = token.balanceOf(user0) - before0;
        console.log("user0 received:", received0);
        assertApproxEqAbs(received0, 100 ether, 1e6, "user0 gets ~100e18");

        // user1 全部赎回，也应拿回约 100e18（金库此时已无其他人的份额）
        uint256 before1 = token.balanceOf(user1);
        vm.prank(user1);
        vault.withdraw(shares1);
        uint256 received1 = token.balanceOf(user1) - before1;
        console.log("user1 received:", received1);
        assertApproxEqAbs(received1, 100 ether, 1e6, "user1 gets ~100e18");

        // 金库被清空，没有资金被卡住
        assertEq(vault.totalSupply(), 0, "no shares left");
    }
}
