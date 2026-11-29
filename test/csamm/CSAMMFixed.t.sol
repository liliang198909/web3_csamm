// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import "forge-std/console.sol";

// 使用命名导入，避免 CSAMMFixed 内联的 IERC20 与 common/IERC20 同名冲突
import {ERC20} from "../../src/common/ERC20.sol";
import {CSAMMFixed} from "../../src/csamm/CSAMMFixed.sol";

/// @title CSAMMFixedTest —— 验证恒定积定价修复了「储备可被抽干」的问题
/// @notice 1) 重放同样的 1000e18 大额兑换，价格冲击使输出降到约 499e18；
///         2) 小额兑换仍可正常工作，证明修复没有破坏可用性。
contract CSAMMFixedTest is Test {
    ERC20 token0;
    ERC20 token1;
    CSAMMFixed amm;

    address lp;
    address attacker;

    function setUp() public {
        token0 = new ERC20("Token0", "TKN0", 18);
        token1 = new ERC20("Token1", "TKN1", 18);
        amm = new CSAMMFixed(address(token0), address(token1));

        lp = address(1);
        attacker = address(2);

        // LP 注入 1000e18 : 1000e18 的初始流动性
        token0.mint(lp, 1000 ether);
        token1.mint(lp, 1000 ether);
        vm.startPrank(lp);
        token0.approve(address(amm), type(uint256).max);
        token1.approve(address(amm), type(uint256).max);
        amm.addLiquidity(1000 ether, 1000 ether);
        vm.stopPrank();

        // 攻击者持有 1000e18 token0 并授权
        token0.mint(attacker, 1000 ether);
        vm.prank(attacker);
        token0.approve(address(amm), type(uint256).max);
    }

    /// @notice 重放攻击：恒定积公式让大额兑换付出巨大价格冲击，储备无法被抽干
    function testAttackFailsWithCPMMPricing() public {
        console.log("=== before swap ===");
        console.log("reserve0:", amm.reserve0());
        console.log("reserve1:", amm.reserve1());

        vm.prank(attacker);
        uint256 amountOut = amm.swap(address(token0), 1000 ether);

        console.log("=== after swap ===");
        console.log("amountOut (token1 received):", amountOut);
        console.log("reserve0:", amm.reserve0());
        console.log("reserve1:", amm.reserve1());

        // 恒定积下输入量翻倍于储备，只能换出约 1/3 的储备（≈499e18）
        assertLt(amountOut, 600 ether, "price impact limits output");
        // 对手方储备仍保留过半（约 500e18），不会被抽干
        assertGt(amm.reserve1(), 400 ether, "token1 reserve not drained");
        assertEq(token1.balanceOf(attacker), amountOut);
    }

    /// @notice 小额兑换应正常工作，输出为正且小于输入（手续费 + 滑点）
    function testSmallSwapStillWorks() public {
        uint256 res1Before = amm.reserve1();

        vm.prank(attacker);
        uint256 amountOut = amm.swap(address(token0), 1 ether);

        console.log("small swap input: 1e18 token0");
        console.log("small swap output:", amountOut);
        console.log("reserve1 after:", amm.reserve1());

        assertGt(amountOut, 0, "small swap yields tokens");
        assertLt(amountOut, 1 ether, "output < input due to fee");
        // 小额兑换对价格的冲击极小，储备只减少 amountOut
        assertEq(amm.reserve1(), res1Before - amountOut);
    }
}
