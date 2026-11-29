// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @dev 内联最小 IERC20 接口，仅保留 AMM 需要的四个方法
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);

    function balanceOf(address account) external view returns (uint256);

    function transferFrom(address from, address to, uint256 amount)
        external
        returns (bool);

    function approve(address spender, uint256 amount) external returns (bool);
}

/// @title CSAMMFixed —— 用恒定积（CPMM, Uniswap v2 公式）修复的 AMM
/// @notice 定价改为 `amountOut = amountIn*997*resOut / (resIn*1000 + amountIn*997)`，
///         大额兑换会产生显著价格冲击，无法再以 1:1 抽干单侧储备。
/// @dev 修复点：
///      1. 恒定积曲线 x*y = k 取代恒定和，价格随储备比例自动变化（含 0.3% 手续费）；
///      2. `amountIn` 直接使用调用者传入的 `_amountIn`，不再读余额差，杜绝捐赠操纵；
///      3. 增加显式边界检查：amountOut > 0 且 amountOut <= resOut；
///      4. addLiquidity 的 `require(shares > 0)` 保留，防止份额为 0 的存款。
contract CSAMMFixed {
    IERC20 public immutable token0;
    IERC20 public immutable token1;

    uint256 public reserve0;
    uint256 public reserve1;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;

    constructor(address _token0, address _token1) {
        token0 = IERC20(_token0);
        token1 = IERC20(_token1);
    }

    function _mint(address _to, uint256 _shares) private {
        totalSupply += _shares;
        balanceOf[_to] += _shares;
    }

    function _burn(address _from, uint256 _shares) private {
        totalSupply -= _shares;
        balanceOf[_from] -= _shares;
    }

    /// @notice 添加流动性，按两种代币数量之和铸造 LP 份额
    function addLiquidity(uint256 _amount0, uint256 _amount1)
        external
        returns (uint256 shares)
    {
        token0.transferFrom(msg.sender, address(this), _amount0);
        token1.transferFrom(msg.sender, address(this), _amount1);

        if (reserve0 > 0 || reserve1 > 0) {
            require(_amount0 * reserve1 == _amount1 * reserve0, "x/y != dx/dy");
        }

        if (totalSupply == 0) {
            shares = _amount0 + _amount1;
        } else {
            shares =
                ((_amount0 + _amount1) * totalSupply) /
                (reserve0 + reserve1);
        }
        // 保留：份额为 0 时回滚
        require(shares > 0, "shares=0");

        _mint(msg.sender, shares);
        reserve0 = token0.balanceOf(address(this));
        reserve1 = token1.balanceOf(address(this));
    }

    /// @notice 按 LP 份额比例取回两种代币
    function removeLiquidity(uint256 _shares)
        external
        returns (uint256 amount0, uint256 amount1)
    {
        amount0 = (_shares * reserve0) / totalSupply;
        amount1 = (_shares * reserve1) / totalSupply;

        _burn(msg.sender, _shares);
        token0.transfer(msg.sender, amount0);
        token1.transfer(msg.sender, amount1);

        reserve0 = token0.balanceOf(address(this));
        reserve1 = token1.balanceOf(address(this));
    }

    /// @notice 用 `_tokenIn` 兑换另一种代币（恒定积定价）
    /// @dev 修复核心：输出量同时取决于输入量与两侧储备，输入越大边际价格越差，
    ///      因此「用 1000e18 换走约 997e18」这类无滑点套利不再成立。
    function swap(address _tokenIn, uint256 _amountIn)
        external
        returns (uint256 amountOut)
    {
        require(
            _tokenIn == address(token0) || _tokenIn == address(token1),
            "invalid token"
        );
        require(_amountIn > 0, "amountIn=0");

        bool isToken0 = _tokenIn == address(token0);
        IERC20 tokenIn = isToken0 ? token0 : token1;
        IERC20 tokenOut = isToken0 ? token1 : token0;
        uint256 resIn = isToken0 ? reserve0 : reserve1;
        uint256 resOut = isToken0 ? reserve1 : reserve0;

        // 修复点：直接采用入参作为输入量，不再用余额差（防止捐赠操纵）
        uint256 amountInWithFee = _amountIn * 997;
        // Uniswap v2 恒定积公式，内含 0.3% 手续费
        amountOut =
            (amountInWithFee * resOut) /
            (resIn * 1000 + amountInWithFee);

        // 修复点：显式边界，禁止 0 输出与超额输出
        require(amountOut > 0, "amountOut=0");
        require(amountOut <= resOut, "not enough liquidity");

        tokenOut.transfer(msg.sender, amountOut);
        tokenIn.transferFrom(msg.sender, address(this), _amountIn);

        reserve0 = token0.balanceOf(address(this));
        reserve1 = token1.balanceOf(address(this));
    }
}
