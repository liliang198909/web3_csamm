# Solidity Security Lab —— 智能合约安全案例集

这是一个可直接 `forge test` 运行的安全研究作品集，收录 2 个真实的智能合约漏洞案例。
每个案例都包含 **漏洞合约 → 攻击 PoC 测试 → 修复合约 → 修复验证测试** 的完整闭环，
所有结论都由可执行测试证明，而不是纸面分析。

## 目录结构

```
solidity-security-lab/
├── src/
│   ├── common/
│   │   ├── IERC20.sol                     # 通用 ERC20 接口
│   │   └── ERC20.sol                      # 测试用 ERC20（public mint）
│   ├── vault_inflation_attack/
│   │   ├── Vault.sol                      # 案例 A：存在通胀攻击的份额金库
│   │   └── VaultFixed.sol                 # 案例 A：虚拟份额/资产偏移修复版
│   └── csamm/
│       ├── CSAMM.sol                      # 案例 B：恒定和 AMM（储备可被抽干）
│       └── CSAMMFixed.sol                 # 案例 B：恒定积 CPMM 修复版
└── test/
    ├── vault_inflation_attack/
    │   ├── vault_test.sol                 # 原有基础测试（保留）
    │   ├── VaultAttack.t.sol              # 案例 A：攻击 PoC
    │   └── VaultFixed.t.sol               # 案例 A：修复验证 + 公平性测试
    └── csamm/
        ├── CSAMMAttack.t.sol              # 案例 B：攻击 PoC
        └── CSAMMFixed.t.sol               # 案例 B：修复验证 + 小额兑换测试
```

## 运行方式

项目已内置 `lib/forge-std`，**无需联网执行 `forge install`**：

```bash
cd solidity-security-lab
forge test -vv
```

如需查看攻击过程的完整状态日志，可指定单个测试：

```bash
forge test --match-test testInflationAttack -vv
forge test --match-path "test/csamm/*" -vv
```

---

## 案例 A：Vault 首次存款人通胀攻击（ERC4626 donation / inflation attack）

### 漏洞点

`Vault.deposit` 用 `shares = amount * totalSupply / token.balanceOf(vault)` 计算份额，
`withdraw` 用 `amount = shares * token.balanceOf(vault) / totalSupply` 赎回。

份额单价由「金库代币余额 / 总份额」决定。攻击者可以：

1. 只存 1 wei，成为首个存款人（拿到 1 份份额）；
2. 直接 `transfer` 100e18 给金库「注水」——这笔钱不产生任何份额，却把单价抬高；
3. 受害者存入 100e18 时，`shares = 100e18 * 1 / (100e18 + 1)` 向下取整为 **0**，
   资产被金库吞掉；
4. 攻击者凭 1 份份额取走金库全部 200e18+1，净赚受害者的 100e18。

### 修复点（`VaultFixed.sol`）

引入虚拟份额 / 虚拟资产偏移（`VIRTUAL_SHARES = 1e3`）：

- `deposit`：`shares = totalSupply == 0 ? amount : amount * (totalSupply + VIRTUAL_SHARES) / (balanceOf(vault) + 1)`，并 `require(shares > 0)`；
- `withdraw`：`amount = shares * (balanceOf(vault) + 1) / (totalSupply + VIRTUAL_SHARES)`，并校验份额非零且不超过调用者余额。

相当于链上初始就存在 `VIRTUAL_SHARES` 份「幽灵份额」和 1 wei「幽灵资产」，
捐赠被稀释后无法再把真实用户份额压到 0，攻击者也无法凭 1 份份额抽走全部资产。

### 测试证明

- `VaultAttack.t.sol::testInflationAttack`：复现攻击后断言受害者份额为 `0`、总份额仍为 `1`，
  攻击者最终余额 `300e18`（净赚 100e18），金库余额归零。
- `VaultFixed.t.sol::testAttackFailsOnFixedVault`：同样流程下受害者份额 `> 0`，
  攻击者赎回后拿不回捐赠的 100e18（反而亏损），攻击失效。
- `VaultFixed.t.sol::testFairDepositWithoutAttack`：两人各存 100e18 时份额近似相等，
  各自全额赎回到手约 100e18（误差在 wei 级），确认修复不影响正常使用。

---

## 案例 B：CSAMM 恒定和 AMM 储备可被抽干

### 漏洞点

`CSAMM.swap` 的定价为 `amountOut = amountIn * 997 / 1000`：

1. 输出量只与输入量有关，**与两侧储备完全无关**，没有任何价格冲击（恒定和曲线 `x + y = k`）；
2. `amountIn` 通过 `tokenIn.balanceOf(this) - resIn` 反推，直接转账进池子的代币会被当作兑换输入，可被捐赠操纵；
3. 只有 `amountOut <= resOut` 的下界检查。

结果：池子有 1000e18 / 1000e18 时，攻击者投入 1000e18 token0 可换走约 997e18 token1，
把对手方储备几乎抽干。若 token0 具有真实价值（如 WETH），这就是无风险套利直至掏空池子的路径。

### 修复点（`CSAMMFixed.sol`）

- 定价改为恒定积（Uniswap v2 公式，含 0.3% 手续费）：
  `amountOut = amountIn * 997 * resOut / (resIn * 1000 + amountIn * 997)`，大额兑换产生显著价格冲击；
- `amountIn` 直接使用传入的 `_amountIn`，不再读取余额差，杜绝捐赠操纵；
- 增加显式边界 `require(amountOut > 0)` 与 `require(amountOut <= resOut)`；
- `addLiquidity` 保留 `require(shares > 0)`。

### 测试证明

- `CSAMMAttack.t.sol::testDrainReserveWithConstantSumSwap`：1000e18 输入换出 `> 950e18`，
  `reserve1() < 10e18`，证明无滑点、储备被抽干。
- `CSAMMFixed.t.sol::testAttackFailsWithCPMMPricing`：同样输入只能换出约 `499e18`（`< 600e18`），
  `reserve1()` 仍 `> 400e18`（约剩 500e18），价格冲击阻止抽干。
- `CSAMMFixed.t.sol::testSmallSwapStillWorks`：1e18 小额兑换输出为正且小于输入，功能正常。

---

## 测试覆盖点汇总

| 用例 | 验证内容 |
| --- | --- |
| `testInflationAttack` | 通胀攻击可成功，受害者 0 份额、攻击者净赚 100e18 |
| `testAttackFailsOnFixedVault` | 修复后受害者拿到份额，攻击者亏损，无法取回捐赠 |
| `testFairDepositWithoutAttack` | 修复后正常存款份额公平、赎回金额正确 |
| `testDrainReserveWithConstantSumSwap` | 恒定和定价可 1:1 抽干单侧储备 |
| `testAttackFailsWithCPMMPricing` | 恒定积定价产生价格冲击，储备无法被抽干 |
| `testSmallSwapStillWorks` | 修复后小额兑换仍可用 |

## 说明

- 合约与测试均使用 `pragma solidity ^0.8.26`，在 Foundry 下开箱即用。
- 测试代币来自 `src/common/ERC20.sol`，带有公开 `mint`，便于构造余额。
- 本仓库仅用于安全学习与研究，请勿将漏洞合约用于生产环境。
